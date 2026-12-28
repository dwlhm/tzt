package vim

// Registers: what was copied or deleted last, those with a name, and the
// clipboard of the system.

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
	line := line_of(t, d.view.cursor)
	if below do line = _fold_end(e, t, line) + 1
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
