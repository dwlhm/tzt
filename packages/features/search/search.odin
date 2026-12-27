package search

// Search for an expression, or for plain text when the pattern is not a valid
// one. A pattern without capitals also matches capitals (ASCII). Expressions
// match within a line. What is near the cursor is found before the next frame;
// a longer search goes to a thread of its own.

import "base:runtime"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:glyph"
import "tzt:jobs"
import "tzt:layout"
import pat "tzt:pattern"
import "tzt:rope"

// Texts up to this size have all their matches highlighted.
@(private)
WHOLE_MAX :: 128 * 1024

// How many bytes a search may read before the next frame, highlights included.
@(private)
DIRECT_BYTES :: 2 * WHOLE_MAX

// The same for expressions, which take 15 to 110 ns for each byte. A program
// longer than DIRECT_PROGRAM can take longer and gets fewer bytes.
@(private)
DIRECT_EXPRESSION_BYTES :: 24 * 1024

@(private)
DIRECT_PROGRAM :: 32

// What a line and a match cost besides the bytes, in bytes.
@(private)
LINE_COST :: 4

@(private)
MATCH_COST :: 4

@(private)
WINDOW :: 64 * 1024

// The first window of a backward search, which reads all of a window to find
// the last match in it. Each next one is twice as large, up to WINDOW.
@(private)
FIRST_WINDOW_BACK :: 1024

// How far around a match an expression is highlighted before the next frame.
@(private)
DIRECT_HIGHLIGHT :: 6 * 1024

// Highlights are collected again for a match closer than this to their end.
@(private)
HIGHLIGHT_MARGIN :: DIRECT_HIGHLIGHT / 2

// Lines longer than PIECE are matched in pieces, each read PIECE_OVERLAP
// further: a longer match may be cut there.
@(private)
PIECE :: 16 * 1024

@(private)
PIECE_OVERLAP :: 4 * 1024

@(private)
MAX_HIGHLIGHTS :: 500

Search :: struct {
	pattern:  string,
	plain:    bool, // the pattern is text, whatever it looks like
	backward: bool,
	asked:    bool, // direction of the prompt that is open
	shown:    Shown,
}

// Shown tells which matches of the pattern are highlighted: those in
// [start, end) of document.
@(private)
Shown :: struct {
	document:   ^editor.Document,
	style:      editor.Style,
	start, end: int,
	margin:     int, // closer to start or end than this, highlights may be missing
}

@(private)
Query :: struct {
	search:     ^Search,
	e:          ^editor.Editor,
	document:   ^editor.Document,
	version:    u64,
	flow:       layout.Flow,
	pattern:    string,
	expression: Maybe(pat.Expression), // nil: pattern is plain text
	any_case:   bool,
	from:       int,
	backward:   bool,
	cancelled:  bool,
	ticket:     u64,
	found:      int, // -1: nothing
	direct:     bool, // before the next frame: reads no more than budget
	budget:     int,
	gave_up:    bool, // the budget was too small, found means nothing
	shown:      Maybe(Shown), // highlights that can stay; nil: spans replace them
	spans:      [dynamic]editor.Span,
	collected:  Shown, // what spans cover
}

add :: proc(e: ^editor.Editor) -> ^Search {
	s := new(Search)
	editor.add_command(e, "search", {ask_forward, s})
	editor.add_command(e, "search-back", {ask_backward, s})
	editor.add_command(e, "search-next", {next, s})
	editor.add_command(e, "search-previous", {previous, s})
	editor.add_command(e, "search-word", {word, s})
	nohl_cmd := editor.Command{run = nohl}
	editor.add_command(e, "nohl", nohl_cmd)
	editor.add_command(e, "noh", nohl_cmd)
	return s
}

@(private)
nohl :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	for d in e.documents do editor.clear_spans(d, "search")
}

// remove must not run while a search is running.
remove :: proc(s: ^Search) {
	delete(s.pattern)
	free(s)
}

@(private)
ask_forward :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	(^Search)(data).asked = false
	editor.ask(e, "/", data, submit)
}

@(private)
ask_backward :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	(^Search)(data).asked = true
	editor.ask(e, "?", data, submit)
}

@(private)
submit :: proc(e: ^editor.Editor, data: rawptr, text: string) {
	s := (^Search)(data)
	s.backward = s.asked
	if text != "" do _set_pattern(s, text, false)
	_go(e, s, s.backward)
}

@(private)
next :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	s := (^Search)(data)
	_go(e, s, s.backward)
}

@(private)
previous :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	s := (^Search)(data)
	_go(e, s, !s.backward)
}

// word searches for the word under the cursor.
@(private)
word :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	s := (^Search)(data)
	d := e.current
	r := glyph.Reader{text = d.text}
	start, end := d.view.cursor, d.view.cursor
	for {
		cluster := glyph.at(&r, end)
		if len(cluster) == 0 || glyph.class(cluster) != .Word || end - start > glyph.MAX_BYTES do break
		end += len(cluster)
	}
	for start > 0 && end - start <= glyph.MAX_BYTES {
		before := glyph.prev(d.text, start)
		if glyph.class(glyph.at(&r, before)) != .Word do break
		start = before
	}
	buf: [2 * glyph.MAX_BYTES]u8
	if start == end || end - start > len(buf) {
		editor.fail(e, "No word under the cursor")
		return
	}
	_set_pattern(s, string(rope.read(d.text, start, buf[:end - start])), true)
	s.backward = false
	_go(e, s, false)
}

@(private)
_set_pattern :: proc(s: ^Search, pattern: string, plain: bool) {
	delete(s.pattern)
	s.pattern, s.plain = strings.clone(pattern), plain
	s.shown = {}
}

// _still_shown returns the highlights in d, unless they were cleared or are
// not those of its text and theme as they are now.
@(private)
_still_shown :: proc(e: ^editor.Editor, s: ^Search, d: ^editor.Document) -> Maybe(Shown) {
	if s.shown.document != d || s.shown.style != e.theme.match do return nil
	for layer in d.layers {
		if layer.name == "search" && layer.version == d.version do return s.shown
	}
	return nil
}

// _has_capital does not count the letter of an escape such as \S.
@(private)
_has_capital :: proc(pattern: string, expression: bool) -> bool {
	for i := 0; i < len(pattern); i += 1 {
		if expression && pattern[i] == '\\' {
			i += 1
		} else if pattern[i] >= 'A' && pattern[i] <= 'Z' {
			return true
		}
	}
	return false
}

// _read_pattern falls back to plain text when the pattern is not a valid
// expression, so that "[foo" finds itself.
@(private)
_read_pattern :: proc(q: ^Query, plain: bool) {
	if !plain && pat.is_expression(q.pattern) {
		q.any_case = !_has_capital(q.pattern, true)
		expression, problem := pat.compile_expression(q.pattern, q.any_case)
		if problem == "" {
			q.expression = expression
			return
		}
	}
	q.any_case = !_has_capital(q.pattern, false)
}

@(private)
_free_results :: proc(q: ^Query) {
	if expression, ok := q.expression.?; ok do pat.free_expression(expression)
	delete(q.spans)
}

@(private)
_go :: proc(e: ^editor.Editor, s: ^Search, backward: bool) {
	if s.pattern == "" {
		editor.fail(e, "Nothing to search for yet")
		return
	}
	d := e.current
	q := Query {
		search   = s,
		e        = e,
		document = d,
		version  = d.version,
		flow     = editor.flow(e, d),
		pattern  = s.pattern,
		from     = d.view.cursor,
		backward = backward,
		direct   = true,
		budget   = DIRECT_BYTES,
		shown    = _still_shown(e, s, d),
	}
	_read_pattern(&q, s.plain)
	if expression, ok := q.expression.?; ok {
		q.budget = DIRECT_EXPRESSION_BYTES * DIRECT_PROGRAM / max(len(expression.program), DIRECT_PROGRAM)
	}
	_find(&q)
	if !q.gave_up {
		_arrive(&q)
		_free_results(&q)
		return
	}
	q.direct, q.gave_up = false, false
	job := new_clone(q)
	job.pattern = strings.clone(s.pattern)
	rope.retain(job.flow.text)
	job.ticket = editor.hold(e, &job.cancelled)
	editor.say(e, "Searching %s (Esc cancels)", s.pattern)
	jobs.start(&e.jobs, job, proc(data: rawptr) {_find((^Query)(data))}, _found)
}

@(private)
_found :: proc(data: rawptr) {
	q := (^Query)(data)
	if editor.unhold(q.e, q.ticket) do _arrive(q)
	rope.release(&q.e.pool, q.flow.text)
	delete(q.pattern)
	_free_results(q)
	free(q)
}

@(private)
_arrive :: proc(q: ^Query) {
	if q.found < 0 {
		editor.fail(q.e, "Not found: %s", q.pattern)
		return
	}
	alive := false
	for doc in q.e.documents do if doc == q.document {
		alive = true
		break
	}
	if !alive do return
	wrapped := q.found >= q.from if q.backward else q.found <= q.from
	editor.move(q.document, q.found)
	if q.shown == nil {
		editor.set_spans(q.document, "search", q.version, q.spans[:])
		q.search.shown = q.collected
	}
	editor.say(q.e, "%s%s", q.pattern, "  (wrapped)" if wrapped else "")
}

// _find looks from the cursor to the end and then around.
@(private)
_find :: proc(q: ^Query) {
	size := rope.length(q.flow.text)
	if q.backward {
		q.found = _last(q, 0, q.from)
		if q.found < 0 do q.found = _last(q, q.from, size)
	} else {
		q.found = _first(q, min(q.from + 1, size), size)
		if q.found < 0 do q.found = _first(q, 0, min(q.from + 1, size))
	}
	if q.found < 0 || _stopped(q) do return
	if shown, ok := q.shown.?; ok && _well_inside(shown, q.found, size) do return
	q.shown = nil
	_collect_highlights(q, size)
}

@(private)
_stopped :: proc(q: ^Query) -> bool {
	return q.gave_up || sync.atomic_load(&q.cancelled)
}

// _spend takes cost bytes from the budget of a direct search, and reports
// whether there were that many.
@(private)
_spend :: proc(q: ^Query, cost: int) -> bool {
	if !q.direct do return true
	q.budget -= cost
	q.gave_up = q.budget < 0
	return !q.gave_up
}

// _well_inside tells whether there are highlights on both sides of offset, as
// far as the text goes.
@(private)
_well_inside :: proc(shown: Shown, offset, size: int) -> bool {
	return(
		(shown.start == 0 || offset - shown.margin >= shown.start) &&
		(shown.end == size || offset + shown.margin <= shown.end) \
	)
}

// _first returns the first match that starts in [start, stop), or -1.
// Uses geometric window growth (1 KB -> 4 KB -> 16 KB -> 64 KB) so nearby
// matches avoid copying and lowercasing a full 64 KB window.
@(private)
_first :: proc(q: ^Query, start, stop: int) -> int {
	window := 1024
	for at := start; at < stop; {
		to := min(at + window, stop)
		if found := _in_window(q, at, to, false); found >= 0 do return found
		at = to
		window = min(window * 4, WINDOW)
	}
	return -1
}

// _last returns the last match that starts in [start, stop), or -1.
@(private)
_last :: proc(q: ^Query, start, stop: int) -> int {
	window := FIRST_WINDOW_BACK
	for end := stop; end > start; {
		from := max(end - window, start)
		if found := _in_window(q, from, end, true); found >= 0 do return found
		end = from
		window = min(2 * window, WINDOW)
	}
	return -1
}

@(private)
_collect_highlights :: proc(q: ^Query, size: int) {
	near := q.direct && q.expression != nil
	reach := DIRECT_HIGHLIGHT if near else size if size <= WHOLE_MAX else WINDOW
	win_start, win_end := max(0, q.found - reach), min(size, q.found + reach)

	after := make([dynamic]editor.Span)
	defer delete(after)
	for at := q.found; at < win_end && len(after) < MAX_HIGHLIGHTS; at += WINDOW {
		_in_window(q, at, min(at + WINDOW, win_end), false, &after, MAX_HIGHLIGHTS, win_end)
	}

	before := make([dynamic]editor.Span)
	defer delete(before)
	for at := win_start; at < q.found; at += WINDOW {
		_in_window(q, at, min(at + WINDOW, q.found), false, &before, 0, q.found)
	}
	if _stopped(q) do return

	keep_before := min(len(before), MAX_HIGHLIGHTS / 2)
	keep_after := min(len(after), MAX_HIGHLIGHTS - keep_before)
	if keep_before + keep_after < MAX_HIGHLIGHTS && len(before) > keep_before {
		keep_before = min(len(before), MAX_HIGHLIGHTS - keep_after)
	}
	append(&q.spans, ..before[len(before) - keep_before:])
	append(&q.spans, ..after[:keep_after])

	// Matches that were left out end what is covered.
	if len(before) > keep_before do win_start = before[len(before) - keep_before].start
	if keep_after < len(after) || keep_after == MAX_HIGHLIGHTS do win_end = after[keep_after - 1].end
	margin := HIGHLIGHT_MARGIN
	// Where matches are dense, MAX_HIGHLIGHTS of them may cover little.
	if len(q.spans) == MAX_HIGHLIGHTS do margin = min(margin, (win_end - win_start) / 4)
	q.collected = {q.document, q.e.theme.match, win_start, win_end, margin}
}

// _line_end is rope.line_end for the line that offset is in. That one counts
// lines from the start of a chunk, which takes longer than matching a short one.
@(private)
_line_end :: proc(text: ^rope.Node, offset: int) -> int {
	for at := offset; at < rope.length(text); {
		chunk, start := rope.chunk_at(text, at)
		rest := string(chunk[at - start:])
		if newline := strings.index_byte(rest, '\n'); newline >= 0 do return at + newline
		at += len(rest)
	}
	return rope.length(text)
}

// _in_lines is _in_window for an expression. Every line, or piece of a long
// one, is matched from its own start, so the matches are the same wherever the
// window begins.
@(private)
_in_lines :: proc(
	q: ^Query,
	expression: pat.Expression,
	start, stop: int,
	last: bool,
	out: ^[dynamic]editor.Span,
	limit, max_end: int,
) -> int {
	text := q.flow.text
	found := -1
	line := rope.line_of(text, start)
	line_start, line_end := layout.text_start(q.flow, line), rope.line_end(text, line)
	for at := start; at < stop && !_stopped(q); {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		if at > line_end {
			line += 1
			// The margin of a line is not text the person sees.
			line_start = at if q.flow.margin == nil else layout.text_start(q.flow, line)
			line_end = _line_end(text, at)
		}
		piece := line_start + max(at - line_start, 0) / PIECE * PIECE
		piece_end := min(piece + PIECE, line_end)
		at = piece_end if piece_end < line_end else line_end + 1

		// One byte more on the left tells ^ and \b what is there.
		base := max(piece - 1, line_start)
		read_end := min(piece_end + PIECE_OVERLAP, line_end)
		if !_spend(q, read_end - base + LINE_COST) do break
		bytes := rope.read(text, base, make([]u8, read_end - base, context.temp_allocator))
		walk := pat.matches(expression, string(bytes), piece - base)
		for match in pat.next_match(&walk) {
			if !_spend(q, MATCH_COST) do break
			from, to := base + match[0], base + match[1]
			if from >= piece_end && piece_end < line_end do break
			// The cursor rests on the last character, not after it.
			if from == line_end && from > line_start do from = glyph.prev(text, from)
			if from >= stop do break
			if from < start do continue
			if out == nil {
				found = from
				if !last do return found
				continue
			}
			if max_end > 0 && to > max_end do break
			if match[0] == match[1] do continue
			append(out, editor.Span{from, to, q.e.theme.match})
			if limit > 0 && len(out^) >= limit do return found
		}
	}
	return found
}

@(private)
_in_window :: proc(
	q: ^Query,
	start, stop: int,
	last: bool,
	out: ^[dynamic]editor.Span = nil,
	limit := 0,
	max_end := 0,
) -> int {
	if _stopped(q) do return -1
	if expression, ok := q.expression.?; ok {
		return _in_lines(q, expression, start, stop, last, out, limit, max_end)
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = context.temp_allocator
	read_stop := min(stop + len(q.pattern) - 1, rope.length(q.flow.text))
	if out != nil && max_end > 0 do read_stop = min(read_stop, max_end)
	if read_stop <= start || !_spend(q, stop - start) do return -1
	bytes := rope.read(q.flow.text, start, make([]u8, read_stop - start))

	if q.any_case do for &b in bytes do if b >= 'A' && b <= 'Z' do b += 'a' - 'A'

	found := -1
	for at := 0; at < stop - start; {
		step := strings.index(string(bytes[at:]), q.pattern)
		if step < 0 do break
		at += step
		if at >= stop - start do break
		offset := start + at
		// The margin of a line is not text the person sees.
		if q.flow.margin == nil || offset >= layout.text_start(q.flow, rope.line_of(q.flow.text, offset)) {
			if out != nil {
				if max_end > 0 && offset + len(q.pattern) > max_end do break
				append(out, editor.Span{offset, offset + len(q.pattern), q.e.theme.match})
				if limit > 0 && len(out^) >= limit do break
				at += len(q.pattern)
				continue
			}
			found = offset
			if !last do break
		}
		at += 1
	}
	return found
}
