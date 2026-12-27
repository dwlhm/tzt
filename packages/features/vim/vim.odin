package vim

// Vim's grammar on the editor's public API: counts, operators, motions, text
// objects, visual selection, registers and the dot command.

import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

@(private)
Mode :: enum {
	Normal,
	Insert,
	Visual,
	Visual_Line,
	Visual_Block,
}

@(private)
MODE_NAMES := [Mode]string {
	.Normal       = "NORMAL",
	.Insert       = "INSERT",
	.Visual       = "VISUAL",
	.Visual_Line  = "V-LINE",
	.Visual_Block = "V-BLOCK",
}

// END_COLUMN is the wanted column after $: the end of every line.
@(private)
END_COLUMN :: max(int) / 2

// WHEEL_ROWS is how far one notch of the mouse wheel scrolls.
@(private)
WHEEL_ROWS :: 3

// The span layers this feature draws with.
@(private)
BLOCK_LAYER :: "block"
@(private)
BRACKET_LAYER :: "bracket"

@(private)
JUMP_MAX :: 100

@(private)
MACRO_DEPTH_MAX :: 16

@(private)
Position :: struct {
	doc:    ^editor.Document,
	offset: int,
}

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

@(private)
Register :: struct {
	node:     ^rope.Node,
	linewise: bool,
}

Vim :: struct {
	mode:          Mode,
	count:         int, // 0: none typed
	operator:      rune, // d c y > < !, or 0
	op_count:      int, // the count typed before the operator
	waiting:       rune, // the key that needs one more: g f F t T r z i a " m ' ` q @ w, c for gc
	anchor:        int, // where the visual selection began
	block_insert:  Block_Insert,
	last_find:     Find,
	reg_name:      rune, // 0 unnamed, '+' clipboard, 'a'..'z' named, 'A'..'Z' append
	register:      ^rope.Node,
	linewise:      bool, // the register holds whole lines
	registers:     [26]Register,
	pool:          ^rope.Pool,

	recording:     [dynamic]keys.Key, // the command being typed
	repeatable:    [dynamic]keys.Key, // the last one that changed text
	changed:       bool,
	repeating:     bool,

	marks:         [26]Position,
	jumps:         [dynamic]Position,
	jump_index:    int,

	macro_reg:     u8, // 'a'..'z' while recording, or 0
	macro_buf:     [dynamic]keys.Key,
	macros:        [26][dynamic]keys.Key,
	last_macro:    u8, // 'a'..'z' for @@, or 0
	macro_depth:   int,
	macro_aborted: bool,
	filter_start:  int,
	filter_end:    int,
	sel_stack:     [dynamic][2]int,
}

add :: proc(e: ^editor.Editor) -> ^Vim {
	v := new(Vim)
	v.pool = &e.pool
	e.keyboard = {press, _settle, v}
	_set_mode(e, v, .Normal)
	return v
}

remove :: proc(v: ^Vim) {
	rope.release(v.pool, v.register)
	for r in v.registers do rope.release(v.pool, r.node)
	_forget_keys(&v.recording)
	_forget_keys(&v.repeatable)
	_forget_keys(&v.macro_buf)
	delete(v.recording)
	delete(v.repeatable)
	delete(v.macro_buf)
	delete(v.jumps)
	delete(v.sel_stack)
	for &m in v.macros {
		_forget_keys(&m)
		delete(m)
	}
	free(v)
}

@(private)
_forget_keys :: proc(list: ^[dynamic]keys.Key) {
	for key in list do delete(key.text)
	clear(list)
}

@(private)
press :: proc(e: ^editor.Editor, data: rawptr, key: keys.Key) {
	v := (^Vim)(data)
	if key.name == .Char && key.mods == {.Alt} {
		// Escape and the next key arriving together look like Alt.
		press(e, v, {name = .Escape})
		_settle(e, v)
		press(e, v, {char = key.char})
		return
	}
	if _mouse_key(e, v, key) do return
	document, version := e.current, e.current.version
	was_recording := v.macro_reg
	if !v.repeating {
		recorded := key
		recorded.text = strings.clone(key.text)
		append(&v.recording, recorded)
	}

	if _is_escape(key) {
		_escape(e, v)
	} else if v.mode == .Insert {
		_insert_key(e, v, key)
	} else {
		_command_key(e, v, key)
	}

	if was_recording != 0 && v.macro_reg == was_recording && v.macro_depth == 0 {
		m_key := key
		m_key.text = strings.clone(key.text)
		append(&v.macro_buf, m_key)
	}

	if e.current == document && e.current.version != version do v.changed = true
	finished := v.mode == .Normal && v.waiting == 0 && v.operator == 0 && v.count == 0 && v.reg_name == 0
	if finished && !v.repeating {
		if v.changed && len(v.recording) > 0 do v.recording, v.repeatable = v.repeatable, v.recording
		_forget_keys(&v.recording)
	}
	if finished do v.changed = false
}

@(private)
_is_escape :: proc(key: keys.Key) -> bool {
	return key.name == .Escape || key.name == .Char && key.mods == {.Ctrl} && (key.char == 'c' || key.char == '[')
}

@(private)
_escape :: proc(e: ^editor.Editor, v: ^Vim) {
	d := e.current
	idle_normal := v.mode == .Normal && v.waiting == 0 && v.operator == 0 && v.count == 0 && v.reg_name == 0
	if v.mode == .Insert {
		repeated := _repeat_below(e, v) // still part of the insert's undo step
		buffer.group_end(&d.buffer)
		t := text_of(e)
		if !repeated && d.view.cursor > layout.text_start(t.flow, line_of(&t, d.view.cursor)) {
			editor.move(d, glyph.prev(d.text, d.view.cursor))
		}
	}
	_reset(v)
	_set_mode(e, v, .Normal)
	if idle_normal && d.source.dismissable && len(e.documents) > 1 {
		if editor.modified(d) {
			editor.fail(e, "Unsaved changes (:bd! throws them away)")
		} else {
			editor.close_document(e, d)
		}
	}
}

// _mouse_key handles the mouse and reports whether key was one. A place on
// the screen means nothing later, so neither . nor macros record it.
@(private)
_mouse_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) -> bool {
	d := e.current
	#partial switch key.name {
	case .Mouse_Scroll_Up:
		editor.scroll(e, -WHEEL_ROWS)
	case .Mouse_Scroll_Down:
		editor.scroll(e, WHEEL_ROWS)
	case .Mouse_Click:
		// The pane that is left must not keep showing a selection.
		d.view.selection = {}
		if !editor.click_at(e, key.row, key.col) do return true
		if v.mode != .Insert do _set_mode(e, v, .Normal)
	case:
		return false
	}
	_reset(v)
	v.block_insert = {}
	#partial switch v.mode {
	case .Insert: // a move ends the undo step
		buffer.group_end(&d.buffer)
		buffer.group_begin(&e.current.buffer)
	case .Normal: // the command half typed was given up
		_forget_keys(&v.recording)
	}
	return true
}

@(private)
_reset :: proc(v: ^Vim) {
	v.count, v.op_count, v.operator, v.waiting = 0, 0, 0, 0
	v.reg_name = 0
}

@(private)
_set_mode :: proc(e: ^editor.Editor, v: ^Vim, mode: Mode) {
	if mode != .Insert {
		editor.cancel_timer(e)
		if e.popup.active do editor.popup_close(e)
	}
	if mode == .Normal || mode == .Insert do clear(&v.sel_stack)
	v.mode = mode
	e.mode = MODE_NAMES[mode]
	e.shape = .Bar if mode == .Insert else .Block
	if mode == .Insert do buffer.group_begin(&e.current.buffer)
}

// _select starts a visual mode, changes to it from another one, or ends it.
@(private)
_select :: proc(e: ^editor.Editor, v: ^Vim, mode: Mode) {
	if v.mode == .Normal do v.anchor = e.current.view.cursor
	_set_mode(e, v, .Normal if v.mode == mode else mode)
}

// _settle keeps the cursor on a character outside insert mode and shows the
// selection and the bracket that belongs to the one under the cursor.
@(private)
_settle :: proc(e: ^editor.Editor, data: rawptr) {
	v := (^Vim)(data)
	d := e.current
	t := text_of(e)
	line := line_of(&t, d.view.cursor)
	start, end := layout.text_start(t.flow, line), line_end(&t, line)
	if v.mode != .Insert && end > start do end = glyph.prev(d.text, end)
	if at := clamp(d.view.cursor, start, end); at != d.view.cursor do d.view.cursor = at

	d.view.selection = {}
	if v.mode == .Visual || v.mode == .Visual_Line {
		start, end, _ = _selected(e, v, &t)
		d.view.selection = {start, end}
	}
	_show_block(e, v, &t)
	_show_brackets(e, d)
	if e.previous != nil && e.previous != d {
		_show(e.previous, BLOCK_LAYER, nil)
		_show(e.previous, BRACKET_LAYER, nil)
	}
}

// _show replaces the spans of layer. A layer left empty keeps its memory, so
// a cursor that crosses brackets does not allocate each time.
@(private)
_show :: proc(d: ^editor.Document, layer: string, spans: []editor.Span) {
	if len(spans) > 0 {
		editor.set_spans(d, layer, d.version, spans)
		return
	}
	for &existing in d.layers do if existing.name == layer do clear(&existing.spans)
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
	row, rows := layout.row_start(t.flow, d.view.cursor), editor.text_rows(e)
	first := max(block.first, line_of(t, layout.rows_from(t.flow, row, -rows)))
	last := min(block.last, line_of(t, layout.rows_from(t.flow, row, rows)))
	spans := make([dynamic]editor.Span, context.temp_allocator)
	for line in first ..= last {
		start, end := _block_range(t, block, line)
		if end > start do append(&spans, editor.Span{start, end, e.theme.selection})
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

@(private)
_command_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	if v.waiting != 0 {
		_waited(e, v, key)
		return
	}
	if key.name == .Char && key.mods == {} {
		c := key.char
		if c >= '1' && c <= '9' || c == '0' && v.count > 0 {
			v.count = min(v.count * 10 + int(c - '0'), 1_000_000)
			return
		}
		switch c {
		case 'g', 'f', 'F', 't', 'T', 'r', 'z', '"', '\'', '`', '[', ']':
			v.waiting = c
			return
		case 'm', '@':
			if v.operator == 0 {
				v.waiting = c
				return
			}
		case 'q':
			if v.mode == .Normal && v.operator == 0 {
				if v.macro_reg != 0 {
					idx := v.macro_reg - 'a'
					_forget_keys(&v.macros[idx])
					v.macros[idx], v.macro_buf = v.macro_buf, v.macros[idx]
					v.macro_reg = 0
					_reset(v)
					return
				}
				v.waiting = c
				return
			}
		case 'i', 'a':
			if v.operator != 0 || v.mode != .Normal {
				v.waiting = c
				return
			}
		}
		if v.operator != 0 && c == v.operator { // dd, cc, …
			t := text_of(e)
			line := line_of(&t, e.current.view.cursor)
			last := min(line + _count(v) - 1, layout.last_line(t.flow.text))
			_operate(e, v, &t, layout.text_start(t.flow, line), layout.text_start(t.flow, last), .Linewise)
			return
		}
	}
	t := text_of(e)
	if m, ok, is_motion := _motion(e, v, &t, key); is_motion {
		_move(e, v, &t, m, ok, key)
		return
	}
	if v.operator != 0 { // not a motion: the operator is given up
		_reset(v)
		return
	}
	if v.mode == .Normal {
		_action(e, v, &t, key)
	} else {
		_visual_action(e, v, &t, key)
	}
}

// _count multiplies the counts before and after the operator.
@(private)
_count :: proc(v: ^Vim) -> int {
	return min(max(v.count, 1) * max(v.op_count, 1), 1_000_000)
}

@(private)
_motion :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, key: keys.Key) -> (m: Motion, ok, is_motion: bool) {
	cursor := e.current.view.cursor
	line := line_of(t, cursor)
	count := _count(v)
	is_motion = true
	c := key.char if key.name == .Char && key.mods == {} else 0
	repeat :: proc(t: ^Text, from, count: int, big: bool, step: proc(t: ^Text, from: int, big: bool) -> (int, bool)) -> (at: int, ok: bool) {
		at = from
		for _ in 0 ..< count {
			next := step(t, at, big) or_break
			if next == at do break
			at, ok = next, true
		}
		return
	}
	switch {
	case c == 'h' || key.name == .Left || key.name == .Backspace:
		m.at = cursor
		first := layout.text_start(t.flow, line)
		for _ in 0 ..< count do if m.at > first do m.at = glyph.prev(t.flow.text, m.at)
		ok = m.at < cursor
	case c == 'l' || c == ' ' || key.name == .Right:
		m.at = cursor
		end := line_end(t, line)
		for _ in 0 ..< count do if m.at < end do m.at = after(t, m.at)
		ok = m.at > cursor
	case c == 'j' || key.name == .Down:
		m, ok = lines(e, t, count)
	case c == 'k' || key.name == .Up:
		m, ok = lines(e, t, -count)
	case c == '0' || key.name == .Home:
		m.at, ok = layout.text_start(t.flow, line), true
	case c == '^':
		m.at, ok = first_nonblank(t, line), true
	case c == '$' || key.name == .End:
		target := min(line + count - 1, layout.last_line(t.flow.text))
		m = {at = line_end(t, target), kind = .Exclusive, keeps_column = true, wanted_column = END_COLUMN}
		ok = true
	case c == 'G':
		last := layout.last_line(t.flow.text)
		target := min(count - 1, last) if v.count > 0 || v.op_count > 0 else last
		m, ok = to_line(e, t, target), true
		m.jump = true
	case c == 'w' || c == 'W':
		big := c == 'W'
		if v.operator == 'c' && class_at(t, cursor, false) != .Blank && class_at(t, cursor, false) != .Newline {
			// cw changes the word and leaves the space after it.
			m.kind = .Inclusive
			m.at, ok = word_end(t, cursor, big, here = true)
			for _ in 1 ..< count do m.at = word_end(t, m.at, big, here = false) or_break
			break
		}
		m.at, ok = repeat(t, cursor, count, big, word_forward)
		if v.operator != 0 && ok {
			// The last word of a line does not take the line break along.
			if to := line_of(t, m.at); to > line && m.at <= first_nonblank(t, to) do m.at = max(line_end(t, to - 1), cursor)
			m.at = min(m.at, line_end(t, line_of(t, m.at)))
		}
	case c == 'e' || c == 'E':
		m.kind = .Inclusive
		m.at, ok = repeat(t, cursor, count, c == 'E', proc(t: ^Text, from: int, big: bool) -> (int, bool) {
			return word_end(t, from, big, here = false)
		})
	case c == 'b' || c == 'B':
		m.at, ok = repeat(t, cursor, count, c == 'B', word_back)
	case c == '{':
		m.at, ok = repeat(t, cursor, count, false, proc(t: ^Text, from: int, _: bool) -> (int, bool) {return paragraph(t, from, -1)})
	case c == '}':
		m.at, ok = repeat(t, cursor, count, false, proc(t: ^Text, from: int, _: bool) -> (int, bool) {return paragraph(t, from, 1)})
	case c == '%':
		m.kind = .Inclusive
		m.at, ok = matching(t, cursor)
	case c == ';' || c == ',':
		f := v.last_find
		if c == ',' do f.backward = !f.backward
		m, ok = _find(t, cursor, f, count)
	case key.name == .Enter:
		if v.operator == 0 {
			prev_doc, prev_cursor := e.current, cursor
			if editor.follow(e) {
				_record_jump(v, prev_doc, prev_cursor)
				_reset(v)
				return m, true, true
			}
		}
		m, ok = lines(e, t, count)
		if ok do m = {at = first_nonblank(t, line_of(t, m.at)), kind = .Linewise}
	case:
		return {}, false, false
	}
	return
}

@(private)
_find :: proc(t: ^Text, cursor: int, f: Find, count: int) -> (m: Motion, ok: bool) {
	if f.char == 0 do return
	m.kind = .Exclusive if f.backward else .Inclusive
	m.at, ok = find_char(t, cursor, f, count)
	return
}

// _move ends a motion: it moves the cursor or gives the operator its range.
@(private)
_move :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, m: Motion, ok: bool, key: keys.Key) {
	d := e.current
	if d.text != t.flow.text || e.hold.active do return // the key opened something else
	if !ok {
		_reset(v)
		return
	}
	if v.operator == 0 {
		if m.jump && m.at != d.view.cursor do _record_jump(v, d, d.view.cursor)
		editor.move(d, m.at)
		if m.keeps_column do d.view.wanted_column, d.view.column_known = m.wanted_column, true
		v.count = 0
		return
	}
	start, end := min(d.view.cursor, m.at), max(d.view.cursor, m.at)
	kind := Kind.Linewise if m.kind == .Linewise else .Exclusive
	if m.kind == .Inclusive do end = after(t, end)
	// Vim: an exclusive motion that ends at the start of a line stops at the
	// end of the line before, and takes whole lines when it began at a start.
	if first, last := line_of(t, start), line_of(t, end); m.kind == .Exclusive && last > first && end == layout.text_start(t.flow, last) {
		end = line_end(t, last - 1)
		if start <= first_nonblank(t, first) do kind = .Linewise
	}
	_operate(e, v, t, start, end, kind)
}

@(private)
_waited :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	waiting := v.waiting
	v.waiting = 0
	if waiting == 'w' {
		_window_key(e, key, v.count)
		_reset(v)
		return
	}
	c := key.char
	if key.name == .Enter do c = '\n'
	if key.name == .Tab do c = '\t'
	if c == 0 || key.mods != {} {
		_reset(v)
		return
	}
	d := e.current
	t := text_of(e)
	switch waiting {
	case 'g':
		if c == 'g' {
			target := min(_count(v) - 1, layout.last_line(d.text))
			m := to_line(e, &t, target)
			m.jump = true
			_move(e, v, &t, m, true, key)
			return
		}
		if c == 'd' {
			_record_jump(v, e.current, e.current.view.cursor)
			editor.run(e, "lsp-def")
			_reset(v)
			return
		}
		if c == 'a' {
			editor.run(e, "lsp-fix")
			_reset(v)
			return
		}
		if c == 's' {
			_record_jump(v, e.current, e.current.view.cursor)
			editor.run(e, "git")
			_reset(v)
			return
		}
		if c == 'h' {
			_record_jump(v, e.current, e.current.view.cursor)
			editor.run(e, "Glog")
			_reset(v)
			return
		}
		if c == 'c' && v.operator == 0 {
			if v.mode == .Normal {
				v.waiting = 'c'
				return
			}
			start, end, _ := _selected(e, v, &t)
			_set_mode(e, v, .Normal)
			_toggle_comment(e, &t, line_of(&t, start), line_of(&t, max(end - 1, start)), start)
		}
	case 'c':
		if c == 'c' {
			line := line_of(&t, d.view.cursor)
			_toggle_comment(e, &t, line, min(line + _count(v) - 1, layout.last_line(d.text)), d.view.cursor)
		}
	case 'm':
		if c < 'a' || c > 'z' {
			editor.fail(e, "Marks are a-z")
		} else {
			v.marks[c - 'a'] = {d, d.view.cursor}
		}
	case '\'', '`':
		_mark_jump(e, v, &t, key, c, waiting == '`')
		return
	case 'q':
		if c < 'a' || c > 'z' {
			editor.fail(e, "Macros use registers a-z")
		} else {
			_forget_keys(&v.macros[c - 'a'])
			_forget_keys(&v.macro_buf)
			v.macro_reg = u8(c)
		}
	case '@':
		count := _count(v)
		_reset(v)
		reg: u8
		if c == '@' {
			if v.last_macro == 0 {
				editor.fail(e, "No previous macro")
				return
			}
			reg = v.last_macro
		} else if c >= 'a' && c <= 'z' {
			reg = u8(c)
			v.last_macro = reg
		} else {
			editor.fail(e, "Macros use registers a-z")
			return
		}
		_play_macro(e, v, reg, count)
		return
	case 'f', 'F', 't', 'T':
		v.last_find = {c, waiting == 'F' || waiting == 'T', waiting == 't' || waiting == 'T'}
		m, ok := _find(&t, d.view.cursor, v.last_find, _count(v))
		_move(e, v, &t, m, ok, key)
		return
	case 'r':
		_replace_characters(e, v, &t, c)
	case 'z':
		rows := editor.text_rows(e)
		switch c {
		case 'z':
			editor.place(e, rows / 2)
		case 't':
			editor.place(e, 0)
		case 'b':
			editor.place(e, rows - 1)
		}
	case '"':
		if c == '+' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
			v.reg_name = c
			return
		}
		editor.fail(e, "Unknown register")
	case '[', ']':
		if c == 'f' || c == 'c' {
			target := Scope_Target.Function if c == 'f' else Scope_Target.Type_Decl
			m := scope_jump(&t, d.path, d.view.cursor, target, waiting == ']', _count(v))
			_move(e, v, &t, m, true, key)
			return
		}
	case 'i', 'a':
		start, end, kind, ok := object(&t, d.path, d.view.cursor, c, waiting == 'a')
		if ok && v.operator != 0 {
			_operate(e, v, &t, start, end, kind)
			return
		}
		if ok && end > start {
			v.anchor = start
			if kind == .Linewise do _set_mode(e, v, .Visual_Line)
			editor.move(d, glyph.prev(d.text, end))
		}
	}
	_reset(v)
}

// _operate runs the operator on [start, end). Linewise takes every line that
// start and end lie on.
@(private)
_operate :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, start, end: int, kind: Kind) {
	operator := v.operator
	d := e.current
	first, last := line_of(t, start), line_of(t, end)
	text := t.flow.text
	kind := kind
	// Vim: d over several lines takes them whole when nothing else is on them.
	if operator == 'd' && v.mode == .Normal && first < last && start <= first_nonblank(t, first) {
		rest := end
		for rest < line_end(t, last) && class_at(t, rest, false) == .Blank do rest = after(t, rest)
		if rest == line_end(t, last) do kind = .Linewise
	}
	defer {
		_reset(v)
		if operator != 'c' do _set_mode(e, v, .Normal)
	}
	if kind != .Linewise {
		if operator == '!' {
			_start_filter(e, v, text, first, last)
			return
		}
		if operator == '>' || operator == '<' {
			_shift(e, t, first, last, operator == '>')
			return
		}
		_yank(e, v, text, start, end, false)
		switch operator {
		case 'y':
			editor.move(d, start)
		case 'd':
			editor.change(e, start, end, nil, start)
		case 'c':
			_set_mode(e, v, .Insert)
			editor.change(e, start, end, nil, start)
		}
		return
	}
	whole, after_whole := rope.line_start(text, first), rope.line_start(text, last + 1)
	switch operator {
	case '!':
		_start_filter(e, v, text, first, last)
	case '>', '<':
		_shift(e, t, first, last, operator == '>')
	case 'y':
		_yank(e, v, text, whole, after_whole, true)
		if start < d.view.cursor do editor.move(d, layout.at_column(t.flow, first, layout.column(t.flow, d.view.cursor)))
	case 'd':
		_yank(e, v, text, whole, after_whole, true)
		// The last line has no break of its own: take the one before it.
		if after_whole == rope.length(text) && whole > 0 && rope.line_end(text, last) == after_whole do whole -= 1
		column := layout.column(t.flow, d.view.cursor)
		editor.change(e, whole, after_whole, nil, whole)
		editor.move(d, layout.at_column(editor.flow(e, d), min(first, layout.last_line(d.text)), column))
	case 'c':
		_yank(e, v, text, whole, after_whole, true)
		_set_mode(e, v, .Insert)
		from := first_nonblank(t, first)
		editor.change(e, from, max(line_end(t, last), from), nil, from)
	}
}

@(private)
_start_filter :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, first, last: int) {
	v.filter_start = rope.line_start(text, first)
	v.filter_end = rope.line_start(text, last + 1)
	editor.ask(e, "!", v, _submit_filter)
}

@(private)
_submit_filter :: proc(e: ^editor.Editor, data: rawptr, text: string) {
	v := (^Vim)(data)
	cmd := strings.trim_space(text)
	if cmd == "" do return
	buf: [64]u8
	prefix := fmt.bprintf(buf[:], "%d %d ", v.filter_start, v.filter_end)
	editor.run(e, "shell-filter", strings.concatenate({prefix, cmd}, context.temp_allocator))
}

@(private)
_yank :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, start, end: int, linewise: bool) {
	_keep(e, v, rope.slice(v.pool, text, start, end), linewise)
}

// _keep puts text, which it takes ownership of, in the register.
@(private)
_keep :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, linewise: bool) {
	rope.release(v.pool, v.register)
	v.register = text
	v.linewise = linewise
	if v.reg_name >= 'a' && v.reg_name <= 'z' {
		slot := &v.registers[v.reg_name - 'a']
		rope.release(v.pool, slot.node)
		slot.node = rope.retain(text)
		slot.linewise = linewise
		return
	}
	if v.reg_name >= 'A' && v.reg_name <= 'Z' {
		slot := &v.registers[v.reg_name - 'A']
		_append_text(v, &slot.node, text)
		slot.linewise = slot.linewise || linewise
		return
	}
	if v.reg_name != '+' do return
	size := rope.length(v.register)
	if size > CLIPBOARD_MAX {
		editor.fail(e, "Too much for the system clipboard (%d bytes)", size)
		return
	}
	resize(&e.clipboard, size)
	rope.read(v.register, 0, e.clipboard[:])
}

// CLIPBOARD_MAX is what one key press may send to the terminal.
@(private)
CLIPBOARD_MAX :: 1 << 20

@(private)
_append_text :: proc(v: ^Vim, to: ^^rope.Node, more: ^rope.Node) {
	size := rope.length(to^)
	longer := rope.splice(v.pool, to^, size, size, more)
	rope.release(v.pool, to^)
	to^ = longer
}

@(private)
_paste :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, below: bool) {
	src := v.register
	linewise := v.linewise
	if v.reg_name >= 'a' && v.reg_name <= 'z' {
		r := v.registers[v.reg_name - 'a']
		src, linewise = r.node, r.linewise
	} else if v.reg_name >= 'A' && v.reg_name <= 'Z' {
		r := v.registers[v.reg_name - 'A']
		src, linewise = r.node, r.linewise
	}
	if src == nil {
		editor.fail(e, "Nothing to paste")
		return
	}
	d := e.current
	text := d.text
	pasted: ^rope.Node
	defer rope.release(v.pool, pasted)
	newline := rope.from_bytes(v.pool, {'\n'})
	defer rope.release(v.pool, newline)
	ends_line := rope.line_of(src, rope.length(src) - 1) < rope.line_of(src, rope.length(src))
	for _ in 0 ..< min(_count(v), 1000) {
		_append_text(v, &pasted, src)
		if linewise && !ends_line do _append_text(v, &pasted, newline)
	}
	if !linewise {
		line := line_of(t, d.view.cursor)
		at := d.view.cursor
		if below && at < line_end(t, line) do at = after(t, at)
		editor.change(e, at, at, pasted, at)
		if rope.line_count(pasted) == 1 do editor.move(d, glyph.prev(d.text, at + rope.length(pasted)))
		return
	}
	line := line_of(t, d.view.cursor) + int(below)
	at := rope.line_start(text, line)
	if below && at == rope.length(text) && at > 0 && rope.line_end(text, line - 1) == at || rope.length(text) == 0 && below {
		// After a last line without a break: the break moves to the front.
		with_break := rope.retain(newline)
		_append_text(v, &with_break, pasted)
		trimmed := rope.slice(v.pool, with_break, 0, rope.length(with_break) - 1)
		rope.release(v.pool, with_break)
		rope.release(v.pool, pasted)
		pasted = trimmed
	}
	editor.change(e, at, at, pasted, at)
	now := text_of(e)
	editor.move(d, first_nonblank(&now, min(line, layout.last_line(d.text))))
}

@(private)
_replace_characters :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, char: rune) {
	d := e.current
	start, end := d.view.cursor, d.view.cursor
	stop := line_end(t, line_of(t, start))
	count := _count(v)
	if v.mode != .Normal {
		start, end, _ = _selected(e, v, t)
		if v.mode == .Visual_Line || line_of(t, start) != line_of(t, max(end - 1, start)) || end - start > REPLACE_MAX {
			editor.fail(e, "r works on one line at a time")
			return
		}
		count = 0
		for at := start; at < end; at = after(t, at) do count += 1
	} else {
		if count > REPLACE_MAX do return
		for _ in 0 ..< count {
			if end >= stop do return
			end = after(t, end)
		}
	}
	bytes, size := utf8.encode_rune(char)
	replacement := strings.repeat(string(bytes[:size]), 1 if char == '\n' else count, context.temp_allocator)
	editor.insert(e, start, end, replacement)
	editor.move(d, start if v.mode != .Normal else glyph.prev(d.text, d.view.cursor))
	_set_mode(e, v, .Normal)
}

@(private)
REPLACE_MAX :: 10_000

@(private)
_toggle_case :: proc(e: ^editor.Editor, t: ^Text, start, end: int) {
	size := min(end - start, REPLACE_MAX)
	bytes := make([]u8, size, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for rest := string(rope.read(t.flow.text, start, bytes)); len(rest) > 0; {
		r, n := utf8.decode_rune(rest)
		switch {
		case r == utf8.RUNE_ERROR:
			strings.write_string(&b, rest[:n])
		case unicode.is_upper(r):
			strings.write_rune(&b, unicode.to_lower(r))
		case:
			strings.write_rune(&b, unicode.to_upper(r))
		}
		rest = rest[n:]
	}
	editor.insert(e, start, start + size, strings.to_string(b))
}

// SHIFT_LINES bounds how many lines >, J, gc and a block touch in one key press.
@(private)
SHIFT_LINES :: 2000

@(private)
_few_lines :: proc(e: ^editor.Editor, first, last: int) -> bool {
	if last - first < SHIFT_LINES do return true
	editor.fail(e, "Too many lines at once (at most %d)", SHIFT_LINES)
	return false
}

@(private)
_comment_token :: proc(path: string) -> string {
	switch filepath.ext(path) {
	case ".py", ".sh", ".bash", ".zsh", ".nix", ".toml", ".yaml", ".yml":
		return "#"
	case ".lua", ".sql", ".hs":
		return "--"
	}
	return "//"
}

// COMMENT_SCAN_MAX bounds the indentation gc reads in one key press.
@(private)
COMMENT_SCAN_MAX :: 1 << 18

// _toggle_comment uncomments the lines if all of them are comments, and else
// comments them where the least indented one starts. Blank lines do not count
// and stay as they are.
@(private)
_toggle_comment :: proc(e: ^editor.Editor, t: ^Text, first, last, cursor: int) {
	if !_few_lines(e, first, last) do return
	starts_with :: proc(b: ^Bytes, at: int, token: string) -> bool {
		for i in 0 ..< len(token) do if byte_at(b, at + i) != token[i] do return false
		return true
	}
	Line :: struct {
		start, text: int, // text: after the indentation
	}
	token := _comment_token(e.current.path)
	b := Bytes{text = t.flow.text}
	filled := make([dynamic]Line, context.temp_allocator)
	indent, commented, left := max(int), true, COMMENT_SCAN_MAX
	for line in first ..= last {
		start, end := layout.text_start(t.flow, line), line_end(t, line)
		at := start
		blanks: for ; at < end; at += 1 {
			switch byte_at(&b, at) {
			case ' ', '\t', '\r':
			case:
				break blanks
			}
			if left == 0 {
				editor.fail(e, "Too much indentation to look through")
				return
			}
			left -= 1
		}
		if at == end do continue
		append(&filled, Line{start, at})
		indent = min(indent, at - start)
		commented &&= starts_with(&b, at, token)
	}
	if len(filled) == 0 {
		editor.move(e.current, cursor)
		return
	}

	node := rope.from_bytes(&e.pool, transmute([]u8)strings.concatenate({token, " "}, context.temp_allocator))
	defer rope.release(&e.pool, node)
	edits := make([]buffer.Edit, len(filled), context.temp_allocator)
	for line, i in filled {
		if commented {
			end := line.text + len(token)
			edits[i] = {line.text, end + int(byte_at(&b, end) == ' '), nil}
		} else {
			edits[i] = {line.start + indent, line.start + indent, node}
		}
	}
	editor.change_all(e, edits, min(cursor, filled[0].text))
}

@(private)
_shift :: proc(e: ^editor.Editor, t: ^Text, first, last: int, right: bool) {
	if !_few_lines(e, first, last) do return
	unit := _indent_unit(e, t, first)
	node := rope.from_bytes(&e.pool, transmute([]u8)unit)
	defer rope.release(&e.pool, node)
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	for line in first ..= last {
		start := layout.text_start(t.flow, line)
		text_from := first_nonblank(t, line)
		if right {
			if line_end(t, line) > start do append(&edits, buffer.Edit{start, start, node})
			continue
		}
		b := Bytes{text = t.flow.text}
		end := start
		for end < text_from && end - start < len(unit) && byte_at(&b, end) == ' ' do end += 1
		if end == start && end < text_from do end += 1 // a tab
		if end > start do append(&edits, buffer.Edit{start, end, nil})
	}
	if len(edits) > 0 do editor.change_all(e, edits[:], e.current.view.cursor)
	now := text_of(e)
	editor.move(e.current, first_nonblank(&now, first))
}

@(private)
SPACES :: "                "

// _indent_unit is one step of indentation as configured or as nearby lines have it.
@(private)
_indent_unit :: proc(e: ^editor.Editor, t: ^Text, line: int) -> string {
	spaces := SPACES
	if e.options.expand_tab {
		w := clamp(e.options.tab_width, 1, len(SPACES))
		return spaces[:w]
	}
	NEAR :: 100
	b := Bytes{text = t.flow.text}
	smallest := len(SPACES) + 1
	for near in max(line - NEAR, 0) ..= min(line + NEAR, layout.last_line(t.flow.text)) {
		start := layout.text_start(t.flow, near)
		if start >= rope.length(t.flow.text) do break
		if byte_at(&b, start) == '\t' do return "\t"
		width := 0
		for width < smallest && start + width < line_end(t, near) && byte_at(&b, start + width) == ' ' do width += 1
		if width >= 2 do smallest = min(smallest, width)
	}
	return spaces[:smallest] if smallest <= len(SPACES) else "\t"
}

@(private)
_join :: proc(e: ^editor.Editor, t: ^Text, first, last: int) {
	if last - first > SHIFT_LINES {
		editor.fail(e, "Too many lines at once (at most %d)", SHIFT_LINES)
		return
	}
	space := rope.from_bytes(&e.pool, {' '})
	defer rope.release(&e.pool, space)
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	b := Bytes{text = t.flow.text}
	cursor := e.current.view.cursor
	removed := 0
	for line in first ..< last {
		start, end := line_end(t, line), first_nonblank(t, line + 1)
		bare := end == line_end(t, line + 1) || byte_at(&b, end) == ')' || start == layout.text_start(t.flow, line)
		cursor = start - removed
		removed += end - start - int(!bare)
		append(&edits, buffer.Edit{start, end, nil if bare else space})
	}
	if len(edits) > 0 do editor.change_all(e, edits[:], cursor)
}

@(private)
_action :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, key: keys.Key) {
	d := e.current
	cursor := d.view.cursor
	line := line_of(t, cursor)
	count := _count(v)
	// D, C, x, … are an operator with a motion built in.
	with :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, operator: rune, start, end: int, kind := Kind.Exclusive) {
		v.operator = operator
		_operate(e, v, t, start, end, kind)
	}
	if key.name == .Char && key.mods == {.Ctrl} && key.char == 'w' {
		v.waiting = 'w'
		return
	}
	if key.name == .Page_Down || key.name == .Page_Up || key.name == .Tab && key.mods == {} || key.mods == {.Ctrl} {
		_control_action(e, v, key, count)
		_reset(v)
		return
	}
	c := key.char if key.name == .Char && key.mods == {} else 0
	if key.name == .Delete do c = 'x'
	switch c {
	case 'd', 'c', 'y', '>', '<', '!':
		v.operator, v.op_count, v.count = c, v.count, 0
		return
	case 'x', 's':
		end := cursor
		for _ in 0 ..< count do if end < line_end(t, line) do end = after(t, end)
		if end > cursor || c == 's' do with(e, v, t, 'd' if c == 'x' else 'c', cursor, end)
	case 'X':
		start := cursor
		for _ in 0 ..< count do if start > layout.text_start(t.flow, line) do start = glyph.prev(d.text, start)
		if start < cursor do with(e, v, t, 'd', start, cursor)
	case 'K':
		editor.run(e, "lsp-hover")
	case 'D':
		with(e, v, t, 'd', cursor, line_end(t, line))
	case 'C':
		with(e, v, t, 'c', cursor, line_end(t, line))
	case 'S', 'Y':
		last := min(line + count - 1, layout.last_line(d.text))
		with(e, v, t, 'c' if c == 'S' else 'y', layout.text_start(t.flow, line), layout.text_start(t.flow, last), .Linewise)
	case 'i':
		_set_mode(e, v, .Insert)
	case 'a':
		if cursor < line_end(t, line) do editor.move(d, after(t, cursor))
		_set_mode(e, v, .Insert)
	case 'I':
		editor.move(d, first_nonblank(t, line))
		_set_mode(e, v, .Insert)
	case 'A':
		editor.move(d, line_end(t, line))
		_set_mode(e, v, .Insert)
	case 'o':
		editor.move(d, line_end(t, line))
		_set_mode(e, v, .Insert)
		_new_line(e, t, first_nonblank(t, line))
	case 'O':
		_set_mode(e, v, .Insert)
		start := rope.line_start(d.text, line)
		indent := _indent(t, line, first_nonblank(t, line))
		editor.insert(e, start, start, "\n")
		editor.insert(e, start, start, indent)
	case 'v', 'V':
		_select(e, v, .Visual if c == 'v' else .Visual_Line)
	case 'p', 'P':
		_paste(e, v, t, c == 'p')
	case 'J':
		_join(e, t, line, min(line + max(count - 1, 1), layout.last_line(d.text)))
	case '~':
		end := cursor
		for _ in 0 ..< min(count, REPLACE_MAX) do if end < line_end(t, line) do end = after(t, end)
		if end > cursor do _toggle_case(e, t, cursor, end)
	case 'u':
		_history(e, v, count, buffer.undo, "Nothing to undo")
	case '.':
		_repeat(e, v)
	case '-':
		_record_jump(v, d, cursor)
		editor.open_parent(e)
	case ':':
		editor.run(e, "command-line")
	case '/', '?':
		_record_jump(v, d, cursor)
		editor.run(e, "search" if c == '/' else "search-back")
	case 'n', 'N', '*':
		_search_jump(e, v, "search-next" if c == 'n' else "search-previous" if c == 'N' else "search-word")
	}
	_reset(v)
}

@(private)
_has_document :: proc(e: ^editor.Editor, d: ^editor.Document) -> bool {
	if d == nil do return false
	for doc in e.documents do if doc == d do return true
	return false
}

@(private)
_prune_jumps :: proc(e: ^editor.Editor, v: ^Vim) {
	write := 0
	new_index := v.jump_index
	for pos, read in v.jumps {
		if _has_document(e, pos.doc) {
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
	if len(v.jumps) > 0 {
		last := v.jumps[len(v.jumps) - 1]
		if last.doc == doc && last.offset == offset {
			v.jump_index = len(v.jumps)
			return
		}
	}
	_push_jump(v, {doc, offset})
	v.jump_index = len(v.jumps)
}

@(private)
_jump :: proc(e: ^editor.Editor, v: ^Vim, delta: int) {
	_prune_jumps(e, v)
	if len(v.jumps) == 0 do return
	if delta < 0 && v.jump_index == len(v.jumps) {
		cur := Position{e.current, e.current.view.cursor}
		if v.jumps[len(v.jumps) - 1] != cur {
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
	if pos.doc != e.current {
		if v.mode != .Normal do _set_mode(e, v, .Normal)
		editor.show(e, pos.doc)
	}
	editor.move(pos.doc, clamp(pos.offset, 0, rope.length(pos.doc.text)))
}

@(private)
_mark_jump :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, key: keys.Key, c: rune, exact: bool) {
	if c < 'a' || c > 'z' {
		editor.fail(e, "Marks are a-z")
		_reset(v)
		return
	}
	mark := v.marks[c - 'a']
	if mark.doc == nil {
		editor.fail(e, "Mark '%c' not set", c)
		_reset(v)
		return
	}
	if !_has_document(e, mark.doc) {
		editor.fail(e, "Mark '%c': document was closed", c)
		_reset(v)
		return
	}
	doc_text := Text{flow = editor.flow(e, mark.doc), reader = {text = mark.doc.text}}
	target := clamp(mark.offset, 0, rope.length(mark.doc.text))
	if !exact {
		target = first_nonblank(&doc_text, line_of(&doc_text, target))
	}
	if mark.doc != e.current {
		if v.operator != 0 || v.mode != .Normal {
			editor.fail(e, "Mark '%c' is in another document", c)
			_reset(v)
			return
		}
		_record_jump(v, e.current, e.current.view.cursor)
		editor.show(e, mark.doc)
		editor.move(mark.doc, target)
		_reset(v)
		return
	}
	m := Motion {
		at   = target,
		kind = .Exclusive if exact else .Linewise,
		jump = true,
	}
	_move(e, v, t, m, true, key)
}

@(private)
_search_jump :: proc(e: ^editor.Editor, v: ^Vim, command: string) {
	doc, at := e.current, e.current.view.cursor
	editor.run(e, command)
	if e.hold.active || e.current != doc || e.current.view.cursor != at {
		_record_jump(v, doc, at)
	}
}

@(private)
_play_macro :: proc(e: ^editor.Editor, v: ^Vim, reg: u8, count: int) {
	if v.macro_depth >= MACRO_DEPTH_MAX {
		editor.fail(e, "Macro recursion depth exceeded (%d)", MACRO_DEPTH_MAX)
		v.macro_aborted = true
		return
	}
	idx := reg - 'a'
	if len(v.macros[idx]) == 0 do return

	snap := make([]keys.Key, len(v.macros[idx]))
	for k, i in v.macros[idx] {
		snap[i] = k
		snap[i].text = strings.clone(k.text)
	}
	defer {
		for k in snap do delete(k.text)
		delete(snap)
	}

	if v.macro_depth == 0 do v.macro_aborted = false
	v.macro_depth += 1
	defer {
		v.macro_depth -= 1
		if v.macro_depth == 0 do v.macro_aborted = false
	}

	_forget_keys(&v.recording)
	v.changed = false
	for _ in 0 ..< min(count, 10_000) {
		for k in snap {
			editor.press(e, k)
			if v.macro_aborted || e.quit do return
		}
	}
}

@(private)
_history :: proc(e: ^editor.Editor, v: ^Vim, count: int, step: proc(b: ^buffer.Buffer) -> (int, bool), nothing: string) {
	for i in 0 ..< count {
		at, ok := step(&e.current.buffer)
		if !ok {
			if i == 0 do editor.fail(e, "%s", nothing)
			break
		}
		editor.move(e.current, at)
	}
	// Going through the history is not a change to repeat.
	_forget_keys(&v.recording)
	v.changed = false
}

@(private)
_control_action :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key, count: int) {
	rows := editor.text_rows(e)
	switch {
	case key.name == .Page_Down || key.char == 'f':
		editor.scroll(e, max(rows - 2, 1) * min(count, 100))
	case key.name == .Page_Up || key.char == 'b':
		editor.scroll(e, -max(rows - 2, 1) * min(count, 100))
	case key.char == 'd':
		editor.scroll(e, max(rows / 2, 1))
	case key.char == 'u':
		editor.scroll(e, -max(rows / 2, 1))
	case key.char == 'v':
		_select(e, v, .Visual_Block)
	case key.char == 'r':
		_history(e, v, count, buffer.redo, "Nothing to redo")
	case key.char == 'h':
		editor.run(e, "pane-left")
	case key.char == 'j':
		editor.run(e, "pane-down")
	case key.char == 'k':
		editor.run(e, "pane-up")
	case key.char == 'l':
		editor.run(e, "pane-right")
	case key.char == 'o':
		_jump(e, v, -count)
	case key.name == .Tab || key.char == 'i':
		_jump(e, v, count)
	case key.char == '^' || key.char == '6':
		if e.previous != nil {
			_record_jump(v, e.current, e.current.view.cursor)
			editor.show(e, e.previous)
		}
	case key.char == 'p':
		editor.run(e, "pick")
	}
}

@(private)
_window_key :: proc(e: ^editor.Editor, key: keys.Key, count: int) {
	#partial switch key.name {
	case .Left:
		editor.run(e, "pane-left")
		return
	case .Down:
		editor.run(e, "pane-down")
		return
	case .Up:
		editor.run(e, "pane-up")
		return
	case .Right:
		editor.run(e, "pane-right")
		return
	}
	if key.name != .Char || (key.mods != {} && key.mods != {.Ctrl}) do return
	buf: [16]u8
	arg := strconv.write_int(buf[:], i64(count), 10) if count > 0 else ""
	switch key.char {
	case 'v':
		editor.run(e, "vsplit")
	case 's':
		editor.run(e, "split")
	case 'h':
		editor.run(e, "pane-left")
	case 'j':
		editor.run(e, "pane-down")
	case 'k':
		editor.run(e, "pane-up")
	case 'l':
		editor.run(e, "pane-right")
	case 'q', 'c':
		editor.run(e, "pane-close")
	case 'o':
		editor.run(e, "only")
	case '>':
		editor.run(e, "pane-wider", arg)
	case '<':
		editor.run(e, "pane-narrower", arg)
	case '+':
		editor.run(e, "pane-taller", arg)
	case '-':
		editor.run(e, "pane-shorter", arg)
	case '=':
		editor.run(e, "pane-equal")
	}
}

@(private)
_visual_action :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, key: keys.Key) {
	d := e.current
	if key.name == .Page_Down || key.name == .Page_Up || key.mods == {.Ctrl} {
		_control_action(e, v, key, _count(v))
		_reset(v)
		return
	}
	start, end, kind := _selected(e, v, t)
	c := key.char if key.name == .Char && key.mods == {} else 0
	if key.name == .Delete do c = 'x'
	if kind == .Linewise do end = max(end - 1, start)
	if v.mode == .Visual_Block && _block_action(e, v, t, c) {
		_reset(v)
		return
	}
	if key.name == .Enter || c == '+' {
		if ns, ne, ok := expand_selection(t, d.path, start, end); ok && ne > ns {
			append(&v.sel_stack, [2]int{start, end})
			_set_mode(e, v, .Visual)
			v.anchor = ns
			editor.move(d, glyph.prev(d.text, ne))
		}
		_reset(v)
		return
	}
	if key.name == .Backspace || c == '-' {
		if len(v.sel_stack) > 0 {
			prev := pop(&v.sel_stack)
			_set_mode(e, v, .Visual)
			v.anchor = prev[0]
			editor.move(d, glyph.prev(d.text, max(prev[1], prev[0] + 1)))
		}
		_reset(v)
		return
	}
	switch c {
	case 'd', 'x', 'c', 's', 'y', '>', '<', '!':
		v.operator = 'd' if c == 'x' else 'c' if c == 's' else c
		_operate(e, v, t, start, end, kind)
		return
	case 'v', 'V':
		_select(e, v, .Visual if c == 'v' else .Visual_Line)
	case 'o':
		old := d.view.cursor
		editor.move(d, v.anchor)
		v.anchor = old
	case 'J':
		first, last := line_of(t, start), line_of(t, max(end - 1, start))
		_set_mode(e, v, .Normal)
		_join(e, t, first, max(last, min(first + 1, layout.last_line(d.text))))
	case '~':
		_set_mode(e, v, .Normal)
		_toggle_case(e, t, start, end)
		editor.move(d, start)
	case 'p':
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
	case 'n', 'N':
		_search_jump(e, v, "search-next" if c == 'n' else "search-previous")
	case '/':
		_record_jump(v, d, d.view.cursor)
		editor.run(e, "search")
	case ':':
		_set_mode(e, v, .Normal)
		editor.run(e, "command-line")
	}
	_reset(v)
}

// _block_action does what a key means for a rectangle only, and reports
// whether it was such a key.
@(private)
_block_action :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, c: rune) -> bool {
	switch c {
	case 'd', 'x', 'y', 'I':
	case 'c', 's', '>', '<', '~', 'p':
		editor.fail(e, "%c does not work on a block", c)
		return true
	case:
		return false
	}
	d := e.current
	block := _block(e, v, t)
	if !_few_lines(e, block.first, block.last) do return true
	corner, _ := _block_range(t, block, block.first)
	if c == 'I' {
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
	_keep(e, v, taken, false)
	_set_mode(e, v, .Normal)
	if c == 'y' || len(edits) == 0 {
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

// _repeat presses the keys of the last change again.
@(private)
_repeat :: proc(e: ^editor.Editor, v: ^Vim) {
	_reset(v)
	_forget_keys(&v.recording)
	if v.repeating do return
	v.repeating = true
	for key in v.repeatable {
		press(e, v, key)
		_settle(e, v)
	}
	v.repeating = false
	v.changed = false
}

@(private)
INDENT_MAX :: 256

@(private)
_indent :: proc(t: ^Text, line, text_from: int) -> string {
	start := layout.text_start(t.flow, line)
	bytes := make([]u8, clamp(text_from - start, 0, INDENT_MAX), context.temp_allocator)
	return string(rope.read(t.flow.text, start, bytes))
}

// _new_line breaks the line at the cursor and repeats its indentation,
// adding one indent unit after a block opener ({, (, [, :).
@(private)
_new_line :: proc(e: ^editor.Editor, t: ^Text, indent_to: int) {
	cursor := e.current.view.cursor
	line := line_of(t, cursor)
	indent := _indent(t, line, min(indent_to, cursor))
	extra := ""
	line_start := layout.text_start(t.flow, line)
	if cursor > line_start {
		b := Bytes{text = t.flow.text}
		p := cursor - 1
		for p > line_start && (byte_at(&b, p) == ' ' || byte_at(&b, p) == '\t') do p -= 1
		last_ch := byte_at(&b, p)
		if last_ch == '{' || last_ch == '(' || last_ch == '[' || last_ch == ':' {
			extra = _indent_unit(e, t, line)
		}
	}
	_type(e, strings.concatenate({"\n", indent, extra}, context.temp_allocator))
}

// _type inserts text at the cursor. At the very end of the document a line
// break is added behind it: an empty last line only exists with its break.
@(private)
_type :: proc(e: ^editor.Editor, text: string) {
	at := e.current.view.cursor
	at_end := at == rope.length(e.current.text)
	editor.insert(e, at, at, text)
	if !at_end || !strings.contains_rune(text, '\n') do return
	cursor := e.current.view.cursor
	editor.insert(e, cursor, cursor, "\n")
	editor.move(e.current, cursor)
}

@(private)
_insert_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	d := e.current
	defer if d.view.cursor < v.block_insert.at do v.block_insert = {} // text before it was erased
	t := text_of(e)
	cursor := d.view.cursor
	line := line_of(&t, cursor)
	erase_to :: proc(e: ^editor.Editor, t: ^Text, line, start: int) {
		cursor := e.current.view.cursor
		start := start
		if cursor <= layout.text_start(t.flow, line) {
			if line == 0 do return
			start = rope.line_end(t.flow.text, line - 1) // join with the line above
		}
		editor.change(e, start, cursor, nil, start)
	}
	if e.popup.active {
		#partial switch key.name {
		case .Down:
			editor.run(e, "lsp-complete")
			return
		case .Up:
			editor.run(e, "lsp-complete-prev")
			return
		case .Tab:
			if "lsp-complete-accept" in e.commands do editor.run(e, "lsp-complete-accept")
			else do editor.popup_close(e)
			return
		case .Enter:
			if !e.popup.preview || e.popup.navigated {
				if "lsp-complete-accept" in e.commands do editor.run(e, "lsp-complete-accept")
				else do editor.popup_close(e)
				return
			}
			editor.popup_close(e)
		}
		if key.name != .Char || key.mods != {.Ctrl} || (key.char != 'n' && key.char != 'p' && key.char != ' ') {
			editor.popup_close(e)
		}
	}
	#partial switch key.name {
	case .Paste:
		editor.cancel_timer(e)
		// Terminals send line breaks inside a paste as carriage returns.
		text, _ := strings.replace_all(key.text, "\r\n", "\n", context.temp_allocator)
		text, _ = strings.replace_all(text, "\r", "\n", context.temp_allocator)
		_type(e, text)
	case .Enter:
		editor.cancel_timer(e)
		_new_line(e, &t, first_nonblank(&t, line))
	case .Tab:
		editor.cancel_timer(e)
		editor.insert(e, cursor, cursor, _indent_unit(e, &t, line))
	case .Backspace:
		erase_to(e, &t, line, glyph.prev(d.text, cursor))
		if e.options.auto_complete == .Auto && "lsp-complete-auto" in e.commands do editor.run(e, "lsp-complete-auto")
	case .Delete:
		editor.cancel_timer(e)
		if cursor < line_end(&t, line) {
			editor.change(e, cursor, after(&t, cursor), nil, cursor)
		} else if line < layout.last_line(d.text) {
			editor.change(e, cursor, layout.text_start(t.flow, line + 1), nil, cursor)
		}
	case .Char:
		if key.mods == {.Ctrl} {
			if key.char == 'w' {
				editor.cancel_timer(e)
				back, _ := word_back(&t, cursor, false)
				erase_to(e, &t, line, max(back, layout.text_start(t.flow, line)))
			}
			if key.char == 'u' {
				editor.cancel_timer(e)
				erase_to(e, &t, line, layout.text_start(t.flow, line))
			}
			if key.char == 'n' || key.char == ' ' do editor.run(e, "lsp-complete")
			if key.char == 'p' do editor.run(e, "lsp-complete-prev")
			return
		}
		if key.mods != {} do return
		if key.char == '}' {
			editor.cancel_timer(e)
			ls := layout.text_start(t.flow, line)
			if cursor > ls && first_nonblank(&t, line) >= cursor {
				unit := _indent_unit(e, &t, line)
				b := Bytes{text = d.text}
				dedent := 0
				if byte_at(&b, cursor - 1) == '\t' {
					dedent = 1
				} else {
					for dedent < len(unit) && cursor - dedent > ls && byte_at(&b, cursor - dedent - 1) == ' ' do dedent += 1
				}
				if dedent > 0 {
					editor.insert(e, cursor - dedent, cursor, "}")
					return
				}
			}
		}
		bytes, size := utf8.encode_rune(key.char)
		editor.insert(e, cursor, cursor, string(bytes[:size]))
		if e.options.auto_complete == .Auto && "lsp-complete-auto" in e.commands do editor.run(e, "lsp-complete-auto")
	case:
		editor.cancel_timer(e)
		// A move ends the undo step, like leaving insert mode does.
		buffer.group_end(&d.buffer)
		buffer.group_begin(&d.buffer)
		v.block_insert = {}
		if m, ok, _ := _motion(e, v, &t, key); ok {
			editor.move(d, m.at)
			if m.keeps_column do d.view.wanted_column, d.view.column_known = m.wanted_column, true
		}
	}
}
