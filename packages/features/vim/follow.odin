package vim

// Places kept from one key to the next. In between, the text can change without
// vim: a file is loaded again, a server or a job edits it, or brings another
// document into view. A bare offset is then somewhere else, or nowhere. What
// keeps a place does it with one of these:
//
//   Position  a line and a column. It always leads somewhere: when its line
//             changes it stays on it, and other lines take it along.
//   Range     the bytes a command is about. It goes along with the text, and
//             is no longer good once that text itself has changed.

import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

@(private)
CHANGED :: "The text changed meanwhile: choose it again"

// Position names its document by id: another one can get the address of a
// document that was closed.
@(private)
Position :: struct {
	document:     u64, // 0: none
	version:      u64, // of the text that line and column are in
	line, column: int, // column: bytes
}

@(private)
Range :: struct {
	document:   u64, // 0: none
	version:    u64,
	start, end: int,
}

@(private)
_position_of :: proc(d: ^editor.Document, offset: int) -> Position {
	line := rope.line_of(d.text, offset)
	return {d.id, d.version, line, offset - rope.line_start(d.text, line)}
}

@(private)
_is_at :: proc(p, other: Position) -> bool {
	return p.document == other.document && p.line == other.line && p.column == other.column
}

// _catch_up takes p along with what changed in d, its document.
@(private)
_catch_up :: proc(d: ^editor.Document, p: ^Position) {
	changed, _, ok := buffer.changes_since(&d.buffer, p.version)
	p.version = d.version
	switch {
	case !ok || p.line < changed.first:
	case p.line >= changed.old_end:
		p.line += changed.new_end - changed.old_end
	case:
		p.line = max(min(p.line, changed.new_end - 1), changed.first)
	}
}

// _offset_of returns where p is in d, its document: the start of a character.
@(private)
_offset_of :: proc(d: ^editor.Document, p: Position) -> int {
	now := p
	_catch_up(d, &now)
	line := min(now.line, layout.last_line(d.text))
	return glyph.floor(d.text, min(rope.line_start(d.text, line) + now.column, rope.line_end(d.text, line)))
}

@(private)
_range_of :: proc(d: ^editor.Document, start, end: int) -> Range {
	return {d.id, d.version, start, end}
}

// _range_now returns where r is in the document in view. It is not ok, and the
// person is told, when what is in it changed or that document is another one.
// still: also when it only moved.
@(private)
_range_now :: proc(e: ^editor.Editor, r: Range, still := false) -> (start, end: int, ok: bool) {
	d := e.current
	if r.document == d.id {
		_, changed, any := buffer.changes_since(&d.buffer, r.version)
		switch {
		case !any:
			return r.start, r.end, true
		case still:
		case changed.old_end <= r.start:
			grown := changed.new_end - changed.old_end
			return r.start + grown, r.end + grown, true
		case changed.first >= r.end:
			return r.start, r.end, true
		}
	}
	editor.fail(e, CHANGED)
	return
}

// _text_changed takes the marks and jumps in d along.
@(private)
_text_changed :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	v := (^Vim)(data)
	for &mark in v.marks do if mark.document == d.id do _catch_up(d, &mark)
	for &jump in v.jumps do if jump.document == d.id do _catch_up(d, &jump)
}

// Seen is the text as vim left it after the last key. Anything else after that
// came from outside.
@(private)
Seen :: struct {
	using range:    Range, // what is selected, or only the cursor
	cursor, anchor: int,
	lines:          [2]Position, // the same two, when something is selected
	to_end:         bool, // the last line is one of the selected
}

@(private)
_see :: proc(e: ^editor.Editor, v: ^Vim) {
	d := e.current
	cursor := d.view.cursor
	v.seen = {range = _range_of(d, cursor, cursor), cursor = cursor, anchor = cursor}
	if !_is_visual(v) do return
	v.anchor = min(v.anchor, rope.length(d.text))
	start, end := min(cursor, v.anchor), max(cursor, v.anchor)
	if v.mode == .Visual {
		end = glyph.next(d.text, end)
	} else {
		start, end = rope.line_start(d.text, rope.line_of(d.text, start)), rope.line_end(d.text, rope.line_of(d.text, end))
	}
	lines := [2]Position{_position_of(d, cursor), _position_of(d, v.anchor)}
	v.seen = {_range_of(d, start, end), cursor, v.anchor, lines, max(lines[0].line, lines[1].line) >= layout.last_line(d.text)}
}

// _follow_lines takes a selection of whole lines along. Unlike other ranges it
// stays when lines in it changed. It fails when lines beside it changed with
// them, as nobody knows then which ones are still those, or when it is gone.
@(private)
_follow_lines :: proc(d: ^editor.Document, v: ^Vim) -> bool {
	lines := v.seen.lines
	upper, lower := &lines[1], &lines[0]
	if upper.line > lower.line do upper, lower = lower, upper
	if changed, _, any := buffer.changes_since(&d.buffer, v.seen.version); any {
		grown := changed.new_end - changed.old_end
		switch {
		case changed.old_end <= upper.line:
			upper.line += grown
			lower.line += grown
		case changed.first > lower.line:
		case changed.first < upper.line:
			return false
		case v.seen.to_end:
			lower.line = layout.last_line(d.text)
		case changed.old_end <= lower.line + 1:
			lower.line += grown
		case:
			return false
		}
		if lower.line < upper.line do return false
	}
	for &p in lines do p.version = d.version
	v.anchor = _offset_of(d, lines[1])
	editor.move(d, _offset_of(d, lines[0]))
	return true
}

// _look_again takes what is half done along when the text is not the one that
// was seen last, or gives it up.
@(private)
_look_again :: proc(e: ^editor.Editor, v: ^Vim) {
	d := e.current
	// The key itself may have brought d into view, with a selection in another.
	left := _is_visual(v) && v.selecting != d.id
	if !left && v.seen.document == d.id && v.seen.version == d.version do return
	v.block_insert = {}
	clear(&v.sel_stack)
	if !_is_visual(v) do return
	if v.selecting == d.id {
		if v.mode == .Visual_Line {
			if _follow_lines(d, v) do return
			editor.fail(e, CHANGED)
		} else if start, _, ok := _range_now(e, v.seen); ok {
			// Loading a file again leaves the cursor on the line with its old number.
			grown := start - v.seen.start
			v.anchor = v.seen.anchor + grown
			editor.move(d, v.seen.cursor + grown)
			return
		}
	}
	_reset(v)
	// Who dragged while typing does not expect that keys are commands now.
	_set_mode(e, v, .Insert if !left && v.drag.selecting && v.drag.typing else .Normal)
	v.drag, v.only_now = {}, false
	if !v.repeating do _forget_keys(&v.recording)
}
