package search

// Literal search. A pattern without capitals also matches capitals (ASCII).
// Long texts are searched on a thread of their own.

import "base:runtime"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:glyph"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

// Texts up to this size are searched before the next frame.
@(private)
DIRECT_MAX :: 128 * 1024

@(private)
WINDOW :: 64 * 1024

@(private)
MAX_HIGHLIGHTS :: 500

Search :: struct {
	pattern:  string,
	backward: bool,
	asked:    bool, // direction of the prompt that is open
}

@(private)
Query :: struct {
	e:         ^editor.Editor,
	document:  ^editor.Document,
	version:   u64,
	flow:      layout.Flow,
	pattern:   string,
	from:      int,
	backward:  bool,
	cancelled: bool,
	ticket:    u64,
	found:     int, // -1: nothing
	spans:     [dynamic]editor.Span,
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
	if text != "" do _set_pattern(s, text)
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
	_set_pattern(s, string(rope.read(d.text, start, buf[:end - start])))
	s.backward = false
	_go(e, s, false)
}

@(private)
_set_pattern :: proc(s: ^Search, pattern: string) {
	delete(s.pattern)
	s.pattern = strings.clone(pattern)
}

@(private)
_go :: proc(e: ^editor.Editor, s: ^Search, backward: bool) {
	if s.pattern == "" {
		editor.fail(e, "Nothing to search for yet")
		return
	}
	d := e.current
	q := Query {
		e        = e,
		document = d,
		version  = d.version,
		flow     = editor.flow(e, d),
		pattern  = s.pattern,
		from     = d.view.cursor,
		backward = backward,
	}
	if rope.length(d.text) <= DIRECT_MAX {
		defer delete(q.spans)
		_find(&q)
		_arrive(&q)
		return
	}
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
	delete(q.spans)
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
	editor.set_spans(q.document, "search", q.version, q.spans[:])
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
	if q.found >= 0 && !sync.atomic_load(&q.cancelled) {
		_collect_highlights(q, size)
	}
}

// _first returns the first match that starts in [start, stop), or -1.
@(private)
_first :: proc(q: ^Query, start, stop: int) -> int {
	for at := start; at < stop; at += WINDOW {
		if found := _in_window(q, at, min(at + WINDOW, stop), false); found >= 0 do return found
	}
	return -1
}

// _last returns the last match that starts in [start, stop), or -1.
@(private)
_last :: proc(q: ^Query, start, stop: int) -> int {
	for end := stop; end > start; end -= WINDOW {
		if found := _in_window(q, max(end - WINDOW, start), end, true); found >= 0 do return found
	}
	return -1
}

@(private)
_collect_highlights :: proc(q: ^Query, size: int) {
	win_start := 0 if size <= DIRECT_MAX else max(0, q.found - WINDOW)
	win_end := size if size <= DIRECT_MAX else min(size, q.found + WINDOW)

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

	keep_before := min(len(before), MAX_HIGHLIGHTS / 2)
	keep_after := min(len(after), MAX_HIGHLIGHTS - keep_before)
	if keep_before + keep_after < MAX_HIGHLIGHTS && len(before) > keep_before {
		keep_before = min(len(before), MAX_HIGHLIGHTS - keep_after)
	}
	append(&q.spans, ..before[len(before) - keep_before:])
	append(&q.spans, ..after[:keep_after])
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
	if sync.atomic_load(&q.cancelled) do return -1
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = context.temp_allocator
	read_stop := min(stop + len(q.pattern) - 1, rope.length(q.flow.text))
	if out != nil && max_end > 0 do read_stop = min(read_stop, max_end)
	if read_stop <= start do return -1
	bytes := rope.read(q.flow.text, start, make([]u8, read_stop - start))

	any_case := strings.to_lower(q.pattern) == q.pattern
	if any_case do for &b in bytes do if b >= 'A' && b <= 'Z' do b += 'a' - 'A'

	found := -1
	for at := 0; at < stop - start; {
		step := strings.index(string(bytes[at:]), q.pattern)
		if step < 0 do break
		at += step
		if at >= stop - start do break
		offset := start + at
		// The margin of a line is not text the person sees.
		if offset >= layout.text_start(q.flow, rope.line_of(q.flow.text, offset)) {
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
