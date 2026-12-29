package vim

// What the keys of Normal mode do that are neither motions nor operators.

import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

// _waited takes the one more character that f, m, r and others need.
@(private)
_waited :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	waiting := v.waiting
	v.waiting = .None
	c := key.char
	if key.name == .Enter do c = '\n'
	if key.name == .Tab do c = '\t'
	if c == 0 || key.mods != {} {
		_reset(v)
		return
	}
	d := e.current
	t := text_of(e)
	#partial switch waiting {
	case .Mark:
		if c < 'a' || c > 'z' {
			editor.fail(e, "Marks are a-z")
		} else {
			v.marks[c - 'a'] = _position_of(d, d.view.cursor)
		}
	case .To_Mark, .To_Mark_Line:
		_many_drop(v)
		_mark_jump(e, v, &t, c, waiting == .To_Mark)
		return
	case .Record:
		if c < 'a' || c > 'z' {
			editor.fail(e, "Macros use registers a-z")
		} else {
			_forget_keys(&v.macros[c - 'a'])
			_forget_keys(&v.macro_buf)
			v.macro_reg = u8(c)
		}
	case .Play:
		if _many_act(e, v, &t, waiting) do return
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
	case .Find, .Find_Back, .Till, .Till_Back:
		v.last_find = {c, waiting == .Find_Back || waiting == .Till_Back, waiting == .Till || waiting == .Till_Back}
		if _many_act(e, v, &t, waiting) do return
		m, ok := _find(&t, d.view.cursor, v.last_find, _count(v))
		_move(e, v, &t, m, ok)
		return
	case .Replace:
		if _many_act(e, v, &t, waiting) do return
		_replace_characters(e, v, &t, c)
	case .Register:
		if c == '+' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
			v.reg_name = c
			return
		}
		editor.fail(e, "Unknown register")
	case .Inside, .Around:
		if _many_act(e, v, &t, waiting, c) do return
		start, end, kind, ok := object(&t, d.path, d.view.cursor, c, waiting == .Around)
		if ok && v.operator != 0 {
			_operate(e, v, &t, start, end, kind)
			return
		}
		if ok && end > start {
			v.anchor = start
			if kind == .Linewise do _set_mode(e, v, .Visual_Line)
			editor.move(d, glyph.prev(d.text, end))
		}
	case .Surround_Delete, .Surround_Change, .Surround_With:
		_surround_waited(e, v, &t, waiting, c)
		return
	}
	_reset(v)
}

@(private)
_action :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act) {
	d := e.current
	cursor := d.view.cursor
	line := line_of(t, cursor)
	count := _count(v)
	// D, C, x, … are an operator with a motion built in.
	with :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, operator: rune, start, end: int, kind := Kind.Exclusive) {
		v.operator = operator
		_operate(e, v, t, start, end, kind)
	}
	#partial switch act {
	case .Append, .Insert_At_Start, .Append_At_End, .Open_Below, .Open_Above, .Paste, .Paste_Before, .Join, .Toggle_Case, .Toggle_Comment:
		if editor.refuses(e, cursor) {
			_reset(v)
			return
		}
	}
	#partial switch act {
	case .Delete, .Change, .Yank, .Shift_Right, .Shift_Left, .Filter:
		v.operator, v.op_count, v.count = _operator_of(act), v.count, 0
		return
	case .Surround:
		_surround_key(e, v, t)
		return
	case .Delete_Character, .Substitute:
		end := cursor
		for _ in 0 ..< count do if end < line_end(t, line) do end = after(t, end)
		if end > cursor || act == .Substitute do with(e, v, t, 'd' if act == .Delete_Character else 'c', cursor, end)
	case .Delete_Before:
		start := cursor
		for _ in 0 ..< count do if start > layout.text_start(t.flow, line) do start = glyph.prev(d.text, start)
		if start < cursor do with(e, v, t, 'd', start, cursor)
	case .Delete_Rest:
		with(e, v, t, 'd', cursor, line_end(t, line))
	case .Change_Rest:
		with(e, v, t, 'c', cursor, line_end(t, line))
	case .Change_Line, .Yank_Line:
		last := layout.lines_from(t.flow, line, count - 1)
		with(e, v, t, 'c' if act == .Change_Line else 'y', layout.text_start(t.flow, line), layout.text_start(t.flow, last), .Linewise)
	case .Insert:
		at := editor.typing_place(d)
		if editor.refuses(e, at) do break
		if at != cursor do editor.move(d, at)
		_set_mode(e, v, .Insert)
	case .Append:
		if cursor < line_end(t, line) do editor.move(d, after(t, cursor))
		_set_mode(e, v, .Insert)
	case .Insert_At_Start:
		editor.move(d, first_nonblank(t, line))
		_set_mode(e, v, .Insert)
	case .Append_At_End:
		editor.move(d, line_end(t, line))
		_set_mode(e, v, .Insert)
	case .Open_Below:
		last := _fold_end(e, t, line)
		end := line_end(t, last)
		_set_mode(e, v, .Insert)
		if last > line && last < layout.last_line(d.text) {
			// Behind the closed fold, which stays closed.
			at := rope.line_start(d.text, last + 1)
			indent := _indent(t, line, first_nonblank(t, line))
			_apply_typing(e, {{at, at, strings.concatenate({indent, "\n"}, context.temp_allocator), len(indent)}})
			break
		}
		_apply_typing(e, {_typed(t, end, end, _line_break(e, t, end, first_nonblank(t, line)))})
	case .Open_Above:
		_set_mode(e, v, .Insert)
		start := rope.line_start(d.text, line)
		indent := _indent(t, line, first_nonblank(t, line))
		editor.insert(e, start, start, "\n")
		editor.insert(e, start, start, indent)
	case .Paste, .Paste_Before:
		if !_waits_for_clipboard(e, v, act) do _paste(e, v, t, act == .Paste)
	case .Join:
		_join(e, t, line, min(line + max(count - 1, 1), layout.last_line(d.text)))
	case .Toggle_Case:
		end := cursor
		for _ in 0 ..< min(count, REPLACE_MAX) do if end < line_end(t, line) do end = after(t, end)
		if end > cursor do _toggle_case(e, t, cursor, end)
	case .Toggle_Comment:
		_toggle_comment(e, t, line, _fold_end(e, t, layout.lines_from(t.flow, line, count - 1)), cursor)
	case .Fold_Toggle, .Fold_Open, .Fold_Close, .Fold_Open_All, .Fold_Close_All:
		_fold_key(e, v, t, act, count)
	case .Undo:
		_history(e, v, count, buffer.undo, "Nothing to undo")
	case .Repeat:
		_repeat(e, v)
	case .Open_Parent:
		_record_jump(v, d, cursor)
		editor.open_parent(e)
	case:
		_shared_action(e, v, act, count)
	}
	_reset(v)
}

@(private)
_operator_of :: proc(act: Act) -> rune {
	#partial switch act {
	case .Delete, .Delete_Character:
		return 'd'
	case .Change, .Substitute:
		return 'c'
	case .Yank:
		return 'y'
	case .Shift_Right:
		return '>'
	case .Shift_Left:
		return '<'
	case .Filter:
		return '!'
	}
	return 0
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

// _shared_action does what a key means whether something is selected or not.
@(private)
_shared_action :: proc(e: ^editor.Editor, v: ^Vim, act: Act, count: int) {
	rows := editor.text_rows(e)
	#partial switch act {
	case .Page_Down:
		editor.scroll(e, max(rows - 2, 1) * min(count, 100))
	case .Page_Up:
		editor.scroll(e, -max(rows - 2, 1) * min(count, 100))
	case .Half_Page_Down:
		editor.scroll(e, max(rows / 2, 1))
	case .Half_Page_Up:
		editor.scroll(e, -max(rows / 2, 1))
	case .Place_Middle:
		editor.place(e, rows / 2)
	case .Place_Top:
		editor.place(e, 0)
	case .Place_Bottom:
		editor.place(e, rows - 1)
	case .Visual:
		_select(e, v, .Visual)
	case .Visual_Line:
		_select(e, v, .Visual_Line)
	case .Visual_Block:
		_select(e, v, .Visual_Block)
	case .Redo:
		_history(e, v, count, buffer.redo, "Nothing to redo")
	case .Jump_Back:
		_jump(e, v, -count)
	case .Jump_Forward:
		_jump(e, v, count)
	case .Previous_Document:
		if e.previous != nil {
			_record_jump(v, e.current, e.current.view.cursor)
			editor.show(e, e.previous)
		}
	case .Command_Line:
		if v.mode != .Normal do _set_mode(e, v, .Normal)
		editor.run(e, "command-line")
	case .Search, .Search_Back:
		_record_jump(v, e.current, e.current.view.cursor)
		editor.run(e, "search" if act == .Search else "search-back")
	case .Search_Next:
		_search_jump(e, v, "search-next")
	case .Search_Previous:
		_search_jump(e, v, "search-previous")
	case .Search_Word:
		_search_jump(e, v, "search-word")
	}
}
