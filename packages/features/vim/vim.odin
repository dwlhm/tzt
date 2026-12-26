package vim

// Vim's grammar on the editor's public API: counts, operators, motions, text
// objects, visual selection, registers and the dot command.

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
}

@(private)
MODE_NAMES := [Mode]string {
	.Normal      = "NORMAL",
	.Insert      = "INSERT",
	.Visual      = "VISUAL",
	.Visual_Line = "V-LINE",
}

@(private)
JUMP_MAX :: 100

@(private)
MACRO_DEPTH_MAX :: 16

@(private)
Position :: struct {
	doc:    ^editor.Document,
	offset: int,
}

Vim :: struct {
	mode:          Mode,
	count:         int, // 0: none typed
	operator:      rune, // d c y > <, or 0
	op_count:      int, // the count typed before the operator
	waiting:       rune, // the key that needs one more: g f F t T r z i a " m ' ` q @
	anchor:        int, // where the visual selection began
	last_find:     Find,
	clipboard:     bool, // this command names the "+ register
	register:      ^rope.Node,
	linewise:      bool, // the register holds whole lines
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
	_forget_keys(&v.recording)
	_forget_keys(&v.repeatable)
	_forget_keys(&v.macro_buf)
	delete(v.recording)
	delete(v.repeatable)
	delete(v.macro_buf)
	delete(v.jumps)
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
	finished := v.mode == .Normal && v.waiting == 0 && v.operator == 0 && v.count == 0 && !v.clipboard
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
	if v.mode == .Insert {
		buffer.group_end(&d.buffer)
		t := text_of(e)
		if d.view.cursor > layout.text_start(t.flow, line_of(&t, d.view.cursor)) {
			editor.move(d, glyph.prev(d.text, d.view.cursor))
		}
	}
	_reset(v)
	_set_mode(e, v, .Normal)
}

@(private)
_reset :: proc(v: ^Vim) {
	v.count, v.op_count, v.operator, v.waiting = 0, 0, 0, 0
	v.clipboard = false
}

@(private)
_set_mode :: proc(e: ^editor.Editor, v: ^Vim, mode: Mode) {
	v.mode = mode
	e.mode = MODE_NAMES[mode]
	e.shape = .Bar if mode == .Insert else .Block
	if mode == .Insert do buffer.group_begin(&e.current.buffer)
}

// _settle keeps the cursor on a character outside insert mode and shows the
// selection.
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
		case 'g', 'f', 'F', 't', 'T', 'r', 'z', '"', '\'', '`':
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
		m = {at = line_end(t, target), kind = .Exclusive, keeps_column = true, wanted_column = max(int) / 2}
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
		if v.operator == 0 && editor.follow(e) {
			_reset(v)
			return m, true, true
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
		_window_key(e, key)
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
		if c == '+' {
			v.clipboard = true
			return
		}
		editor.fail(e, "Only the \"+ register can be named")
	case 'i', 'a':
		start, end, kind, ok := object(&t, d.view.cursor, c, waiting == 'a')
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
_yank :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, start, end: int, linewise: bool) {
	rope.release(v.pool, v.register)
	v.register = rope.slice(v.pool, text, start, end)
	v.linewise = linewise
	if !v.clipboard do return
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
_paste :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, below: bool) {
	if v.register == nil {
		editor.fail(e, "Nothing to paste")
		return
	}
	d := e.current
	text := d.text
	pasted: ^rope.Node
	defer rope.release(v.pool, pasted)
	append_text :: proc(v: ^Vim, to: ^^rope.Node, more: ^rope.Node) {
		size := rope.length(to^)
		longer := rope.splice(v.pool, to^, size, size, more)
		rope.release(v.pool, to^)
		to^ = longer
	}
	newline := rope.from_bytes(v.pool, {'\n'})
	defer rope.release(v.pool, newline)
	ends_line := rope.line_of(v.register, rope.length(v.register) - 1) < rope.line_of(v.register, rope.length(v.register))
	for _ in 0 ..< min(_count(v), 1000) {
		append_text(v, &pasted, v.register)
		if v.linewise && !ends_line do append_text(v, &pasted, newline)
	}
	if !v.linewise {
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
		append_text(v, &with_break, pasted)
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

// SHIFT_LINES bounds how many lines > and J touch in one key press.
@(private)
SHIFT_LINES :: 2000

@(private)
_shift :: proc(e: ^editor.Editor, t: ^Text, first, last: int, right: bool) {
	if last - first >= SHIFT_LINES {
		editor.fail(e, "Too many lines at once (at most %d)", SHIFT_LINES)
		return
	}
	unit := _indent_unit(t, first)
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
SPACES :: "        "

// _indent_unit is one step of indentation as the lines around line have it.
@(private)
_indent_unit :: proc(t: ^Text, line: int) -> string {
	NEAR :: 100
	spaces := SPACES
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
	case 'd', 'c', 'y', '>', '<':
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
		v.anchor = cursor
		_set_mode(e, v, .Visual if c == 'v' else .Visual_Line)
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
	}
}

@(private)
_window_key :: proc(e: ^editor.Editor, key: keys.Key) {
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
	switch c {
	case 'd', 'x', 'c', 's', 'y', '>', '<':
		v.operator = 'd' if c == 'x' else 'c' if c == 's' else c
		_operate(e, v, t, start, end, kind)
		return
	case 'v', 'V':
		mode := Mode.Visual if c == 'v' else .Visual_Line
		_set_mode(e, v, .Normal if v.mode == mode else mode)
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
		register, linewise := rope.retain(v.register), v.linewise
		buffer.group_begin(&d.buffer)
		v.operator = 'd'
		_operate(e, v, t, start, end, kind)
		rope.release(v.pool, v.register)
		v.register, v.linewise = register, linewise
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

// _new_line breaks the line at the cursor and repeats its indentation.
@(private)
_new_line :: proc(e: ^editor.Editor, t: ^Text, indent_to: int) {
	cursor := e.current.view.cursor
	indent := _indent(t, line_of(t, cursor), min(indent_to, cursor))
	_type(e, strings.concatenate({"\n", indent}, context.temp_allocator))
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
	#partial switch key.name {
	case .Paste:
		// Terminals send line breaks inside a paste as carriage returns.
		text, _ := strings.replace_all(key.text, "\r\n", "\n", context.temp_allocator)
		text, _ = strings.replace_all(text, "\r", "\n", context.temp_allocator)
		_type(e, text)
	case .Enter:
		_new_line(e, &t, first_nonblank(&t, line))
	case .Tab:
		editor.insert(e, cursor, cursor, _indent_unit(&t, line))
	case .Backspace:
		erase_to(e, &t, line, glyph.prev(d.text, cursor))
	case .Delete:
		if cursor < line_end(&t, line) {
			editor.change(e, cursor, after(&t, cursor), nil, cursor)
		} else if line < layout.last_line(d.text) {
			editor.change(e, cursor, layout.text_start(t.flow, line + 1), nil, cursor)
		}
	case .Char:
		if key.mods == {.Ctrl} {
			if key.char == 'w' {
				back, _ := word_back(&t, cursor, false)
				erase_to(e, &t, line, max(back, layout.text_start(t.flow, line)))
			}
			if key.char == 'u' do erase_to(e, &t, line, layout.text_start(t.flow, line))
			if key.char == 'n' || key.char == ' ' do editor.run(e, "lsp-complete")
			return
		}
		if key.mods != {} do return
		bytes, size := utf8.encode_rune(key.char)
		editor.insert(e, cursor, cursor, string(bytes[:size]))
	case:
		// A move ends the undo step, like leaving insert mode does.
		buffer.group_end(&d.buffer)
		buffer.group_begin(&d.buffer)
		if m, ok, _ := _motion(e, v, &t, key); ok {
			editor.move(d, m.at)
			if m.keeps_column do d.view.wanted_column, d.view.column_known = m.wanted_column, true
		}
	}
}
