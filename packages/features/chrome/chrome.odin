package chrome

// The status line and the line numbers.

import "core:strconv"
import "core:strings"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

add :: proc(e: ^editor.Editor) {
	e.status = status
	e.gutter = {width, label}
}

@(private)
MIN_DIGITS :: 3

@(private)
status :: proc(e: ^editor.Editor, s: ^editor.Status) {
	d, theme := e.current, &e.theme
	mode := theme.mode_command
	switch e.mode {
	case editor.INSERT:
		mode = theme.mode_insert
	case editor.VISUAL, editor.VISUAL_LINE, editor.VISUAL_BLOCK:
		mode = theme.mode_visual
	}
	editor.status_add(s, .Left, mode, " %s ", e.mode)
	editor.status_add(s, .Left, theme.status_strong, " %s", d.path if d.path != "" else "[new]", shrink = true)
	editor.status_add(s, .Left, theme.status_strong, "%s ", " [+]" if editor.modified(d) else "")
	if d.saving do editor.status_add(s, .Left, theme.status, " [saving]")
	if d.draft == editor.READOUT && d.notice == "" do editor.status_add(s, .Left, theme.status, " [readout]")
	if d.notice != "" do editor.status_add(s, .Left, theme.status_notice, " [%s]", d.notice)
	if d.traits[0] != "" do editor.status_add(s, .Left, theme.status, " %s", d.traits[0])
	if d.traits[1] != "" do editor.status_add(s, .Left, theme.status_notice, " %s", d.traits[1])
	if note := editor.hidden_note(d.view); note != "" do editor.status_add(s, .Left, theme.status, " %s", note)

	if now := e.activity; now.text != "" && now.document != d.id {
		style := theme.status_notice if now.urgent else theme.status
		editor.status_add(s, .Right, style, " %s%s ", now.sign if e.options.emoji else "", now.text)
	}
	if d.place != "" do editor.status_add(s, .Right, theme.status_place, "%s ", d.place)
	line, last := rope.line_of(d.text, d.view.cursor), layout.last_line(d.text)
	editor.status_add(s, .Right, theme.status, " %d %s ", last + 1, "line" if last == 0 else "lines")
	editor.status_add(s, .Right, theme.status_strong, " %d:%d ", line + 1, layout.column(editor.flow(e, d), d.view.cursor) + 1)
}

@(private)
width :: proc(text: ^rope.Node) -> int {
	digits := 1
	for n := layout.last_line(text) + 1; n >= 10; n /= 10 do digits += 1
	return max(digits, MIN_DIGITS) + 1
}

@(private)
label :: proc(e: ^editor.Editor, line, cursor_line: int, buf: []u8) -> string {
	digits: [20]u8
	shown := abs(line - cursor_line) if e.options.relative_number && line != cursor_line else line + 1
	number := strconv.write_int(digits[:], i64(shown), 10)
	b := strings.builder_from_bytes(buf)
	for _ in len(number) ..< MIN_DIGITS do strings.write_byte(&b, ' ')
	strings.write_string(&b, number)
	return strings.to_string(b)
}
