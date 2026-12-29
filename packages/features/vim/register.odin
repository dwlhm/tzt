package vim

// Registers: what was copied or deleted last, those with a name, and the
// clipboard of the system.

import "core:strings"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

@(private)
Register :: struct {
	node:     ^rope.Node,
	linewise: bool,
}

// CLIPBOARD_MAX is what one key press may send to the terminal.
@(private)
CLIPBOARD_MAX :: 1 << 20

@(private)
_yank :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, start, end: int, linewise: bool, copied := false) {
	_keep(e, v, rope.slice(v.pool, text, start, end), linewise, copied)
}

// _keep puts text, which it takes ownership of, in the register. Unless that
// has a name, what was copied, not deleted, goes to the system as well.
@(private)
_keep :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, linewise: bool, copied := false) {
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
	if v.reg_name != '+' && !copied do return
	size := rope.length(v.register)
	if size > CLIPBOARD_MAX {
		editor.fail(e, "Too much for the system clipboard (%d bytes)", size)
		return
	}
	resize(&e.clipboard, size)
	rope.read(v.register, 0, e.clipboard[:])
	// The end of a line is what tells others that these are whole lines.
	if linewise && size > 0 && e.clipboard[size - 1] != '\n' do append(&e.clipboard, '\n')
}

// Asked_Paste is a paste that waits for the clipboard of the system.
@(private)
Asked_Paste :: struct {
	act:      Act,
	count:    int,
	document: u64,
	mode:     Mode,
	came:     bool, // it waits no more: v.system has it
	only_now: bool, // what Vim.only_now was
}

// _waits_for_clipboard tells whether act has to wait for the clipboard of the
// system, and asks for that. _clipboard_came then does it.
@(private)
_waits_for_clipboard :: proc(e: ^editor.Editor, v: ^Vim, act: Act) -> bool {
	if v.reg_name != '+' || v.asked.came do return false
	v.asked = {act = act, count = v.count, document = e.current.id, mode = v.mode, only_now = v.only_now}
	asked := editor.read_clipboard(e, _clipboard_came, v)
	// The dot asks again. A selection is still there and may be used for
	// something else, if the paste does not happen.
	if _is_visual(v) do v.only_now = true
	else if asked do v.changed = true
	return true
}

@(private)
_clipboard_came :: proc(e: ^editor.Editor, data: rawptr, text: string) {
	v := (^Vim)(data)
	_look_again(e, v)
	defer _see(e, v)
	asked := v.asked
	if e.current.id != asked.document || v.mode != asked.mode {
		editor.fail(e, "The clipboard came too late")
		return
	}
	if text == "" {
		editor.fail(e, "The clipboard has no text, or the terminal keeps it to itself")
		return
	}
	lines, _ := strings.replace_all(text, "\r\n", "\n", context.temp_allocator)
	rope.release(v.pool, v.system.node)
	v.system = {rope.from_bytes(v.pool, transmute([]u8)lines), strings.has_suffix(lines, "\n")}

	before := e.current.version
	v.count, v.reg_name, v.asked.came = asked.count, '+', true
	t := text_of(e)
	if _is_visual(v) do _visual_action(e, v, &t, asked.act, 0)
	else do _action(e, v, &t, asked.act)
	v.asked.came = false
	v.changed, v.only_now = e.current.version != before, asked.only_now
	_finish(v)
}

@(private)
_append_text :: proc(v: ^Vim, to: ^^rope.Node, more: ^rope.Node) {
	size := rope.length(to^)
	longer := rope.splice(v.pool, to^, size, size, more)
	rope.release(v.pool, to^)
	to^ = longer
}

// _to_paste returns the text of the register that was named, as often as the
// count says. The caller releases it; nil, which is said, when there is none.
// With lines it is whole lines in any case.
@(private)
_to_paste :: proc(e: ^editor.Editor, v: ^Vim, lines := false) -> (pasted: ^rope.Node, linewise: bool) {
	src := v.register
	linewise = v.linewise
	if v.reg_name >= 'a' && v.reg_name <= 'z' {
		r := v.registers[v.reg_name - 'a']
		src, linewise = r.node, r.linewise
	} else if v.reg_name >= 'A' && v.reg_name <= 'Z' {
		r := v.registers[v.reg_name - 'A']
		src, linewise = r.node, r.linewise
	} else if v.reg_name == '+' {
		src, linewise = v.system.node, v.system.linewise
	}
	if src == nil {
		editor.fail(e, "Nothing to paste")
		return
	}
	linewise ||= lines
	newline := rope.from_bytes(v.pool, {'\n'})
	defer rope.release(v.pool, newline)
	ends_line := rope.line_of(src, rope.length(src) - 1) < rope.line_of(src, rope.length(src))
	for _ in 0 ..< min(_count(v), 1000) {
		_append_text(v, &pasted, src)
		if linewise && !ends_line do _append_text(v, &pasted, newline)
	}
	return
}

// _paste_over puts the register in the place of what is selected, which is not
// kept. It is one edit: with the selection gone first, the text around it would
// decide where the register goes.
@(private)
_paste_over :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, start, end: int, kind: Kind) {
	d := e.current
	text := d.text
	_set_mode(e, v, .Normal)
	pasted, linewise := _to_paste(e, v, lines = kind == .Linewise)
	if pasted == nil do return
	defer rope.release(v.pool, pasted)
	from, to := start, end
	if kind == .Linewise {
		first, last := line_of(t, start), _fold_end(e, t, line_of(t, end))
		from, to = rope.line_start(text, first), rope.line_start(text, last + 1)
		// A last line without a break stays one.
		if to == rope.length(text) && rope.line_end(text, last) == to do _cut_end(v, &pasted)
	} else if linewise {
		// Lines get lines of their own, also in the middle of one.
		with_break := rope.from_bytes(v.pool, {'\n'})
		_append_text(v, &with_break, pasted)
		rope.release(v.pool, pasted)
		pasted = with_break
	}
	single := rope.line_count(pasted) == 1
	if !editor.change(e, from, to, pasted, from) do return
	if linewise {
		now := text_of(e)
		line := line_of(&now, from) + (0 if kind == .Linewise else 1)
		editor.move(d, first_nonblank(&now, min(line, layout.last_line(d.text))))
	} else if single {
		editor.move(d, glyph.prev(d.text, from + rope.length(pasted)))
	}
}

// _cut_end takes the line break off the end of text.
@(private)
_cut_end :: proc(v: ^Vim, text: ^^rope.Node) {
	shorter := rope.slice(v.pool, text^, 0, rope.length(text^) - 1)
	rope.release(v.pool, text^)
	text^ = shorter
}

@(private)
_paste :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, below: bool) {
	pasted, linewise := _to_paste(e, v)
	if pasted == nil do return
	defer rope.release(v.pool, pasted)
	d := e.current
	text := d.text
	if !linewise {
		line := line_of(t, d.view.cursor)
		at := d.view.cursor
		if below && at < line_end(t, line) do at = after(t, at)
		if !editor.change(e, at, at, pasted, at) do return
		if rope.line_count(pasted) == 1 do editor.move(d, glyph.prev(d.text, at + rope.length(pasted)))
		return
	}
	line := line_of(t, d.view.cursor)
	if below do line = _fold_end(e, t, line) + 1
	at := rope.line_start(text, line)
	if below && at == rope.length(text) && at > 0 && rope.line_end(text, line - 1) == at || rope.length(text) == 0 && below {
		// After a last line without a break: the break moves to the front.
		with_break := rope.from_bytes(v.pool, {'\n'})
		_append_text(v, &with_break, pasted)
		_cut_end(v, &with_break)
		rope.release(v.pool, pasted)
		pasted = with_break
	}
	if !editor.change(e, at, at, pasted, at) do return
	now := text_of(e)
	editor.move(d, first_nonblank(&now, min(line, layout.last_line(d.text))))
}
