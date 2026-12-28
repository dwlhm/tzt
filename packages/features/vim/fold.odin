package vim

// Folds: blocks of which only the first line is shown. What a block is comes
// from the scope finder, which lines are hidden is the kernel's to keep.

import "core:hash"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

@(private)
FOLD :: editor.FOLD

// FOLD_WINDOW bounds how much of a fold that opens is searched for the folds
// in it, in one key press.
@(private)
FOLD_WINDOW :: 256 * 1024

// FOLD_TEXT_MAX is the longest text zM folds: it reads it as a whole.
@(private)
FOLD_TEXT_MAX :: 256 << 20

@(private)
FOLD_LEVELS :: 10

// Fold_Memory is how a closed fold looks inside. It is found again by its
// text, since lines move.
@(private)
Fold_Memory :: struct {
	document: u64,
	lines:    int,
	hash:     u64,
	inner:    []editor.Line_Range, // counted from the fold's first line; owned
}

@(private)
FOLD_MEMORIES :: 100

@(private)
Folds :: struct {
	memories: [dynamic]Fold_Memory,
	deep:     [dynamic]u64, // documents where all was closed: folds in folds are, too
	job:      ^Fold_Job,
}

@(private)
Fold_Job :: struct {
	e:         ^editor.Editor,
	folds:     ^Folds, // nil once vim is gone
	text:      ^rope.Node, // retained
	path:      string, // owned
	document:  u64,
	version:   u64,
	ticket:    u64,
	cancelled: bool,
	ranges:    [dynamic]editor.Line_Range,
}

@(private)
_folds_destroy :: proc(f: ^Folds) {
	if f.job != nil {
		sync.atomic_store(&f.job.cancelled, true)
		f.job.folds = nil
	}
	for memory in f.memories do delete(memory.inner)
	delete(f.memories)
	delete(f.deep)
}

// _fold_end returns the last line of the closed fold that line is the first
// of, or line.
@(private)
_fold_end :: proc(e: ^editor.Editor, t: ^Text, line: int) -> int {
	if editor.hidden_owner(e.current.view) != FOLD do return line
	index := layout.hidden_find(t.flow.hidden, line + 1) or_else -1
	if index < 0 do return line
	return layout.hidden_range(t.flow.hidden, index).last
}

@(private)
_fold_key :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act, count: int) {
	d := e.current
	if owner := editor.hidden_owner(d.view); owner != "" && owner != FOLD {
		editor.fail(e, "No folds while other lines are hidden %s", editor.hidden_note(d.view))
		return
	}
	line := line_of(t, d.view.cursor)
	closed := _fold_end(e, t, line) > line
	#partial switch act {
	case .Fold_Toggle:
		if closed do _fold_open(e, &v.folds, t, line)
		else do _fold_close(e, &v.folds, 1)
	case .Fold_Open:
		if closed do _fold_open(e, &v.folds, t, line)
		else do editor.fail(e, "No closed fold on this line")
	case .Fold_Close:
		_fold_close(e, &v.folds, min(count, FOLD_LEVELS))
	case .Fold_Open_All:
		editor.clear_hidden(e, d, FOLD)
		_fold_forget(e, &v.folds, d.id)
	case .Fold_Close_All:
		_fold_all(e, &v.folds)
	}
}

// _fold_forget drops what is known of document, and of those that are closed.
@(private)
_fold_forget :: proc(e: ^editor.Editor, f: ^Folds, document: u64) {
	gone :: proc(e: ^editor.Editor, id, document: u64) -> bool {
		return id == document || editor.document_of_id(e, id) == nil
	}
	#reverse for memory, i in f.memories do if gone(e, memory.document, document) {
		delete(memory.inner)
		ordered_remove(&f.memories, i)
	}
	#reverse for id, i in f.deep do if gone(e, id, document) do unordered_remove(&f.deep, i)
}

// _fold_close closes the block around the cursor, and with levels more than 1
// also those around it.
@(private)
_fold_close :: proc(e: ^editor.Editor, f: ^Folds, levels: int) {
	d := e.current
	for level in 0 ..< levels {
		t := text_of(e)
		line := line_of(&t, d.view.cursor)
		range: editor.Line_Range
		ok: bool
		if d.source.block != nil do range, ok = d.source.block(d.source_state, d.text, line)
		else do range, ok = _block_around(&t, d.path, line, _fold_end(e, &t, line) > line)
		if !ok {
			if level == 0 do editor.fail(e, "No block to fold here")
			return
		}
		ranges := make([dynamic]editor.Line_Range, context.temp_allocator)
		inner := make([dynamic]editor.Line_Range, context.temp_allocator)
		placed := false
		for old in editor.hidden_ranges(d) {
			switch {
			case old.last < range.first:
				append(&ranges, old)
			case old.first > range.last:
				if !placed do append(&ranges, range)
				placed = true
				append(&ranges, old)
			case old.first >= range.first && old.last <= range.last:
				append(&inner, editor.Line_Range{old.first - range.first, old.last - range.first})
			case:
				// They cross only after an edit changed what the blocks are.
				range.first, range.last = min(range.first, old.first), max(range.last, old.last)
			}
		}
		if !placed do append(&ranges, range)
		_fold_remember(e, f, range, inner[:])
		editor.set_hidden(e, d, FOLD, d.version, ranges[:], counted = true)
	}
}

@(private)
_fold_hash :: proc(text: ^rope.Node, range: editor.Line_Range) -> u64 {
	start, end := rope.line_start(text, range.first), rope.line_end(text, range.last)
	return hash.fnv64a(rope.read(text, start, make([]u8, end - start, context.temp_allocator)))
}

@(private)
_fold_remember :: proc(e: ^editor.Editor, f: ^Folds, range: editor.Line_Range, inner: []editor.Line_Range) {
	if len(inner) == 0 do return
	if len(f.memories) >= FOLD_MEMORIES {
		delete(f.memories[0].inner)
		ordered_remove(&f.memories, 0)
	}
	copy_of := make([]editor.Line_Range, len(inner))
	copy(copy_of, inner)
	d := e.current
	append(&f.memories, Fold_Memory{d.id, range.last - range.first + 1, _fold_hash(d.text, range), copy_of})
}

// _fold_open shows the fold below line, but not what is folded inside it.
@(private)
_fold_open :: proc(e: ^editor.Editor, f: ^Folds, t: ^Text, line: int) {
	d := e.current
	range := editor.Line_Range{line + 1, _fold_end(e, t, line)}
	inner := make([dynamic]editor.Line_Range, context.temp_allocator)
	#reverse for memory, i in f.memories {
		if memory.document != d.id || memory.lines != range.last - range.first + 1 do continue
		if memory.hash != _fold_hash(d.text, range) do continue
		for r in memory.inner do append(&inner, editor.Line_Range{r.first + range.first, r.last + range.first})
		delete(memory.inner)
		ordered_remove(&f.memories, i)
		break
	}
	if len(inner) == 0 do for id in f.deep do if id == d.id {
		last := min(range.last, rope.line_of(d.text, rope.line_start(d.text, range.first) + FOLD_WINDOW))
		_outer_blocks(d.text, d.path, range.first, last, &inner, nil)
	}
	ranges := make([dynamic]editor.Line_Range, context.temp_allocator)
	for old in editor.hidden_ranges(d) {
		if old.first == range.first do append(&ranges, ..inner[:])
		else do append(&ranges, old)
	}
	editor.set_hidden(e, d, FOLD, d.version, ranges[:], counted = true)
}

// _block_around returns the lines to hide for the block that starts on line,
// or else for the innermost one around it. outer: only one around it will do.
@(private)
_block_around :: proc(t: ^Text, path: string, line: int, outer: bool) -> (range: editor.Line_Range, ok: bool) {
	text := t.flow.text
	last_line := layout.last_line(text)
	scope, hash_comment := _scope_kind(path)
	if scope == .Indent {
		indent, blank := _line_indent(t, line)
		if !blank && !outer {
			if end := _body_end(t, line, indent, last_line, JUMP_SCAN); end > line do return {line + 1, end}, true
		}
		if blank do indent = max(int)
		scanned := 0
		for header := line - 1; header >= 0 && scanned < JUMP_SCAN; header -= 1 {
			scanned += rope.line_end(text, header) - rope.line_start(text, header) + 1
			above, empty := _line_indent(t, header)
			if empty || above >= indent do continue
			end := _body_end(t, header, above, last_line, JUMP_SCAN)
			if end >= line do return {header + 1, end}, true
			indent = above // line is blank and behind that block
		}
		return
	}
	from := rope.line_start(text, line)
	start, buf := _read_line_window(text, from - JUMP_SCAN, from + JUMP_SCAN)
	starts_here := false
	for pair in _scan_brace_pairs(buf, hash_comment) {
		header, last := rope.line_of(text, start + pair.open), rope.line_of(text, start + pair.close)
		if _goes_on(buf, pair.close + 1) do last -= 1
		if last <= header || header > line || last < line do continue
		if header == line {
			if outer || starts_here && last <= range.last do continue
			starts_here = true
		} else if starts_here || ok && (header + 1 < range.first || header + 1 == range.first && last >= range.last) {
			continue
		}
		range, ok = {header + 1, last}, true
	}
	return
}

// _goes_on tells whether the rest of the line at at has more than brackets
// that close and punctuation, like the else of } else {.
@(private)
_goes_on :: proc(buf: []u8, at: int) -> bool {
	for c in buf[at:] {
		switch c {
		case '\n':
			return false
		case ' ', '\t', '\r', ')', ']', '}', ',', ';':
		case:
			return true
		}
	}
	return false
}

// _outer_blocks appends to ranges what to hide for every block in the lines
// first to last that is in no other one of them.
@(private)
_outer_blocks :: proc(text: ^rope.Node, path: string, first, last: int, ranges: ^[dynamic]editor.Line_Range, cancelled: ^bool) {
	scope, hash_comment := _scope_kind(path)
	if scope == .Indent {
		t := Text{flow = {text = text}, reader = {text = text}}
		for line := first; line <= last; line += 1 {
			if cancelled != nil && sync.atomic_load(cancelled) do return
			indent, blank := _line_indent(&t, line)
			if blank do continue
			if end := _body_end(&t, line, indent, last, max(int)); end > line {
				append(ranges, editor.Line_Range{line + 1, end})
				line = end
			}
		}
		return
	}
	start := rope.line_start(text, first)
	buf := make([]u8, rope.line_end(text, last) - start)
	defer delete(buf)
	rope.read(text, start, buf)
	opened: [dynamic]int // the lines of { that wait for their }
	defer delete(opened)
	line := first
	for i := 0; i < len(buf); i += 1 {
		if next, skipped := _skip_trivia(buf, i, hash_comment); skipped {
			line += strings.count(string(buf[i:next]), "\n")
			i = next - 1
			continue
		}
		switch buf[i] {
		case '\n':
			if cancelled != nil && sync.atomic_load(cancelled) do return
			line += 1
		case '{':
			append(&opened, line)
		case '}':
			if len(opened) == 0 do continue
			header := pop(&opened)
			end := line - int(_goes_on(buf, i + 1))
			if end <= header do continue
			for len(ranges) > 0 && ranges[len(ranges) - 1].first > header do pop(ranges)
			append(ranges, editor.Line_Range{header + 1, end})
		}
	}
}

// _fold_all closes every block, on a thread of its own because the text may be
// long. Keys wait until it is done.
@(private)
_fold_all :: proc(e: ^editor.Editor, f: ^Folds) {
	d := e.current
	if f.job != nil || e.hold.active do return
	if rope.length(d.text) > FOLD_TEXT_MAX {
		editor.fail(e, "Too long to fold as a whole (at most %d MiB); zc folds one block", FOLD_TEXT_MAX >> 20)
		return
	}
	job := new(Fold_Job)
	job.e, job.folds, job.text, job.path = e, f, rope.retain(d.text), strings.clone(d.path)
	job.document, job.version = d.id, d.version
	job.ticket = editor.hold(e, &job.cancelled)
	f.job = job
	jobs.start(&e.jobs, job, proc(data: rawptr) {
		job := (^Fold_Job)(data)
		_outer_blocks(job.text, job.path, 0, layout.last_line(job.text), &job.ranges, &job.cancelled)
	}, proc(data: rawptr) {
		job := (^Fold_Job)(data)
		_folded_all(job)
		rope.release(&job.e.pool, job.text)
		delete(job.path)
		delete(job.ranges)
		free(job)
	})
}

@(private)
_folded_all :: proc(job: ^Fold_Job) {
	e := job.e
	wanted := editor.unhold(e, job.ticket)
	f := job.folds
	if f == nil do return
	f.job = nil
	if !wanted do return
	d := e.current
	if d.id != job.document || d.version != job.version {
		editor.fail(e, "The text changed while it was folded")
		return
	}
	if len(job.ranges) == 0 {
		editor.fail(e, "No block to fold")
		return
	}
	_fold_forget(e, f, d.id)
	append(&f.deep, d.id)
	editor.set_hidden(e, d, FOLD, job.version, job.ranges[:], counted = true)
}
