package vim

// Marks, and the places jumps came from.

import "tzt:editor"
import "tzt:rope"

@(private)
JUMP_MAX :: 100

@(private)
_prune_jumps :: proc(e: ^editor.Editor, v: ^Vim) {
	write := 0
	new_index := v.jump_index
	for &pos, read in v.jumps {
		if d := editor.document_of_id(e, pos.document); d != nil {
			_catch_up(d, &pos)
			v.jumps[write] = pos
			write += 1
		} else if read < v.jump_index {
			new_index -= 1
		}
	}
	resize(&v.jumps, write)
	v.jump_index = clamp(new_index, 0, len(v.jumps))
}

@(private)
_push_jump :: proc(v: ^Vim, pos: Position) {
	if len(v.jumps) >= JUMP_MAX {
		ordered_remove(&v.jumps, 0)
		if v.jump_index > 0 do v.jump_index -= 1
	}
	append(&v.jumps, pos)
}

@(private)
_record_jump :: proc(v: ^Vim, doc: ^editor.Document, offset: int) {
	if v.jump_index < len(v.jumps) do resize(&v.jumps, v.jump_index)
	here := _position_of(doc, offset)
	if len(v.jumps) > 0 && _is_at(v.jumps[len(v.jumps) - 1], here) {
		v.jump_index = len(v.jumps)
		return
	}
	_push_jump(v, here)
	v.jump_index = len(v.jumps)
}

@(private)
_jump :: proc(e: ^editor.Editor, v: ^Vim, delta: int) {
	_prune_jumps(e, v)
	if len(v.jumps) == 0 do return
	if delta < 0 && v.jump_index == len(v.jumps) {
		cur := _position_of(e.current, e.current.view.cursor)
		if !_is_at(v.jumps[len(v.jumps) - 1], cur) {
			_push_jump(v, cur)
		}
		v.jump_index = len(v.jumps) - 1
	}
	if delta > 0 && v.jump_index >= len(v.jumps) - 1 do return
	if delta < 0 && v.jump_index <= 0 do return
	target := clamp(v.jump_index + delta, 0, len(v.jumps) - 1)
	if target == v.jump_index do return
	v.jump_index = target
	pos := v.jumps[target]
	d := editor.document_of_id(e, pos.document) // open: the others were just pruned
	if d != e.current {
		if v.mode != .Normal do _set_mode(e, v, .Normal)
		editor.show(e, d)
	}
	editor.move(d, _offset_of(d, pos))
}

@(private)
_mark_jump :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, c: rune, exact: bool) {
	if c < 'a' || c > 'z' {
		editor.fail(e, "Marks are a-z")
		_reset(v)
		return
	}
	mark := v.marks[c - 'a']
	if mark.document == 0 {
		editor.fail(e, "Mark '%c' not set", c)
		_reset(v)
		return
	}
	d := editor.document_of_id(e, mark.document)
	if d == nil {
		editor.fail(e, "Mark '%c': document was closed", c)
		_reset(v)
		return
	}
	doc_text := Text{flow = editor.flow(e, d), reader = {text = d.text}}
	target := _offset_of(d, mark)
	if !exact {
		target = first_nonblank(&doc_text, line_of(&doc_text, target))
	}
	if d != e.current {
		if v.operator != 0 || v.mode != .Normal {
			editor.fail(e, "Mark '%c' is in another document", c)
			_reset(v)
			return
		}
		_record_jump(v, e.current, e.current.view.cursor)
		editor.show(e, d)
		editor.move(d, target)
		_reset(v)
		return
	}
	m := Motion {
		at   = target,
		kind = .Exclusive if exact else .Linewise,
		jump = true,
	}
	_move(e, v, t, m, true)
}

@(private)
_search_jump :: proc(e: ^editor.Editor, v: ^Vim, command: string) {
	doc, at := e.current, e.current.view.cursor
	editor.run(e, command)
	if e.hold.active || e.current != doc || e.current.view.cursor != at {
		_record_jump(v, doc, at)
	}
}

// MAX_BRACKET_SCAN is how far from the cursor the other bracket is looked for.
@(private)
MAX_BRACKET_SCAN :: 8192

@(private)
_show_brackets :: proc(e: ^editor.Editor, d: ^editor.Document) {
	at := d.view.cursor
	b := Bytes{text = d.text}
	c := byte_at(&b, at)
	for pair in PAIRS[:3] {
		if c != pair[0] && c != pair[1] do continue
		from, to := at, min(at + MAX_BRACKET_SCAN + 1, rope.length(d.text))
		if c == pair[1] do from, to = max(at - MAX_BRACKET_SCAN, 0), at + 1
		near := rope.slice(&e.pool, d.text, from, to)
		defer rope.release(&e.pool, near)
		other, ok := other_end(near, at - from, pair)
		if !ok do break
		other += from
		first, second := min(at, other), max(at, other)
		style := e.theme.match
		_show(d, BRACKET_LAYER, {{first, first + 1, style}, {second, second + 1, style}})
		return
	}
	_show(d, BRACKET_LAYER, nil)
}
