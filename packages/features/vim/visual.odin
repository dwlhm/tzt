package vim

// Selections: characters, lines and blocks.

import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

// Block is the rectangle of a block selection: whole lines first to last,
// and in each the characters that touch the columns left to right.
@(private)
Block :: struct {
	first, last: int,
	left, right: int,
}

// Block_Insert remembers an insert that Escape repeats on the lines below.
@(private)
Block_Insert :: struct {
	active: bool,
	at:     int, // where it began
	column: int, // of at
	below:  int, // how many lines follow
	size:   int, // of the document when it began
}

// _select starts a visual mode, changes to it from another one, or ends it.
@(private)
_select :: proc(e: ^editor.Editor, v: ^Vim, mode: Mode) {
	if v.mode == .Normal do v.anchor = e.current.view.cursor
	_set_mode(e, v, .Normal if v.mode == mode else mode)
}

@(private)
_is_visual :: proc(v: ^Vim) -> bool {
	return v.mode == .Visual || v.mode == .Visual_Line || v.mode == .Visual_Block
}

// _show_block shows the block selection on the lines that can be on screen.
@(private)
_show_block :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) {
	d := e.current
	if v.mode != .Visual_Block {
		_show(d, BLOCK_LAYER, nil)
		return
	}
	block := _block(e, v, t)
	// Wherever drawing scrolls to, the cursor's row is in view.
	row, rows := layout.cursor_row(t.flow, d.view.cursor), editor.text_rows(e)
	first := max(block.first, line_of(t, layout.rows_from(t.flow, row, -rows)))
	last := min(block.last, line_of(t, layout.rows_from(t.flow, row, rows)))
	spans := make([dynamic]editor.Span, context.temp_allocator)
	for line := first; line <= last; {
		start, end := _block_range(t, block, line)
		if end > start do append(&spans, editor.Span{start, end, e.theme.selection})
		below := layout.lines_from(t.flow, line, 1)
		if below <= line do break
		line = below
	}
	_show(d, BLOCK_LAYER, spans[:])
}

@(private)
_block :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) -> (block: Block) {
	cells :: proc(t: ^Text, at: int) -> (left, right: int) {
		left = layout.column(t.flow, at)
		right = left
		if at < line_end(t, line_of(t, at)) do right = max(layout.column(t.flow, after(t, at)) - 1, left)
		return
	}
	view := &e.current.view
	v.anchor = min(v.anchor, rope.length(t.flow.text))
	from, to := line_of(t, v.anchor), line_of(t, view.cursor)
	block.first, block.last = min(from, to), max(from, to)
	left, right := cells(t, v.anchor)
	block.left, block.right = cells(t, view.cursor)
	block.left, block.right = min(block.left, left), max(block.right, right)
	if view.column_known && view.wanted_column >= END_COLUMN do block.right = END_COLUMN
	return
}

// _block_range returns the bytes of line inside block, none if it is too
// short. A character that is partly inside counts as inside.
@(private)
_block_range :: proc(t: ^Text, block: Block, line: int) -> (start, end: int) {
	stop := line_end(t, line)
	start = layout.at_column(t.flow, line, block.left)
	if start >= stop do return stop, stop
	end = layout.at_column(t.flow, line, block.right)
	if end < stop do end = after(t, end)
	return
}

@(private)
_selected :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) -> (start, end: int, kind: Kind) {
	cursor := e.current.view.cursor
	v.anchor = min(v.anchor, rope.length(t.flow.text))
	start, end = min(v.anchor, cursor), max(v.anchor, cursor)
	if v.mode == .Visual_Line {
		first, last := line_of(t, start), line_of(t, end)
		return layout.text_start(t.flow, first), rope.line_start(t.flow.text, last + 1), .Linewise
	}
	return start, after(t, end), .Exclusive
}

// _visual_action: c is the key that was pressed, for messages.
@(private)
_visual_action :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act, c: rune) {
	d := e.current
	start, end, kind := _selected(e, v, t)
	if kind == .Linewise do end = max(end - 1, start)
	if v.mode == .Visual_Block && _block_action(e, v, t, act, c) {
		_reset(v)
		return
	}
	#partial switch act {
	case .Surround, .Toggle_Comment, .Join, .Toggle_Case, .Paste:
		if editor.refuses(e, start) {
			_reset(v)
			return
		}
	}
	#partial switch act {
	case .Surround:
		_reset(v)
		v.waiting = .Surround_With
		return
	case .Expand:
		if ns, ne, ok := expand_selection(t, d.path, start, end); ok && ne > ns {
			append(&v.sel_stack, [2]int{start, end})
			_set_mode(e, v, .Visual)
			v.anchor = ns
			editor.move(d, glyph.prev(d.text, ne))
		}
	case .Shrink:
		if len(v.sel_stack) > 0 {
			prev := pop(&v.sel_stack)
			_set_mode(e, v, .Visual)
			v.anchor = prev[0]
			editor.move(d, glyph.prev(d.text, max(prev[1], prev[0] + 1)))
		}
	case .Delete, .Delete_Character, .Change, .Substitute, .Yank, .Shift_Right, .Shift_Left, .Filter:
		v.operator = _operator_of(act)
		_operate(e, v, t, start, end, kind)
		return
	case .Other_End:
		old := d.view.cursor
		editor.move(d, v.anchor)
		v.anchor = old
	case .Toggle_Comment:
		first, last := line_of(t, start), line_of(t, end if kind == .Linewise else max(end - 1, start))
		_set_mode(e, v, .Normal)
		_toggle_comment(e, t, first, _fold_end(e, t, last), start)
	case .Join:
		first, last := line_of(t, start), line_of(t, max(end - 1, start))
		_set_mode(e, v, .Normal)
		_join(e, t, first, max(last, min(first + 1, layout.last_line(d.text))))
	case .Toggle_Case:
		_set_mode(e, v, .Normal)
		_toggle_case(e, t, start, end)
		editor.move(d, start)
	case .Paste:
		if _waits_for_clipboard(e, v, act) do break
		// The selection is replaced; what it held is not kept.
		reg_name := v.reg_name
		register, linewise := rope.retain(v.register), v.linewise
		buffer.group_begin(&d.buffer)
		v.reg_name = 0
		v.operator = 'd'
		_operate(e, v, t, start, end, kind)
		rope.release(v.pool, v.register)
		v.register, v.linewise, v.reg_name = register, linewise, reg_name
		now := text_of(e)
		_paste(e, v, &now, false)
		buffer.group_end(&d.buffer)
	case:
		_shared_action(e, v, act, _count(v))
	}
	_reset(v)
}

// _block_action does what a key means for a rectangle only, and reports
// whether it was such a key.
@(private)
_block_action :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act, c: rune) -> bool {
	#partial switch act {
	case .Delete, .Delete_Character, .Yank, .Insert_At_Start:
	case .Change, .Substitute, .Shift_Right, .Shift_Left, .Toggle_Case, .Paste:
		editor.fail(e, "%c does not work on a block", c)
		return true
	case:
		return false
	}
	d := e.current
	block := _block(e, v, t)
	if !_few_lines(e, block.first, block.last) do return true
	corner, _ := _block_range(t, block, block.first)
	if act != .Yank && editor.refuses(e, corner) do return true
	if act == .Insert_At_Start {
		editor.move(d, corner)
		_set_mode(e, v, .Insert)
		v.block_insert = {true, corner, block.left, block.last - block.first, rope.length(d.text)}
		return true
	}

	newline := rope.from_bytes(v.pool, {'\n'})
	defer rope.release(v.pool, newline)
	taken: ^rope.Node
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	for line in block.first ..= block.last {
		start, end := _block_range(t, block, line)
		if line > block.first do _append_text(v, &taken, newline)
		if start == end do continue
		piece := rope.slice(v.pool, d.text, start, end)
		_append_text(v, &taken, piece)
		rope.release(v.pool, piece)
		append(&edits, buffer.Edit{start, end, nil})
	}
	_keep(e, v, taken, false, copied = act == .Yank)
	_set_mode(e, v, .Normal)
	if act == .Yank || len(edits) == 0 {
		editor.move(d, corner)
	} else {
		editor.change_all(e, edits[:], corner)
	}
	return true
}

// _repeat_below ends a block insert: what was typed on its first line goes
// into the lines below too, unless they end before its column. Like in Vim,
// nothing is repeated when the insert left its line or its place.
@(private)
_repeat_below :: proc(e: ^editor.Editor, v: ^Vim) -> bool {
	insert := v.block_insert
	v.block_insert = {}
	d := e.current
	end := insert.at + rope.length(d.text) - insert.size
	if !insert.active || end <= insert.at || d.view.cursor != end do return false
	t := text_of(e)
	line := line_of(&t, insert.at)
	if line_of(&t, end) != line do return false
	typed := rope.slice(v.pool, d.text, insert.at, end)
	defer rope.release(v.pool, typed)
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	for below in line + 1 ..= min(line + insert.below, layout.last_line(d.text)) {
		at := layout.at_column(t.flow, below, insert.column)
		if at == line_end(&t, below) && layout.column(t.flow, at) < insert.column do continue
		append(&edits, buffer.Edit{at, at, typed})
	}
	if len(edits) > 0 do editor.change_all(e, edits[:], insert.at)
	editor.move(d, insert.at)
	return true
}
