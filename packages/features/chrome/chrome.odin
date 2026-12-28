package chrome

// The status line and the line numbers.

import "core:fmt"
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
status :: proc(e: ^editor.Editor, buf: []u8) -> string {
	d := e.current
	line := rope.line_of(d.text, d.view.cursor)
	note := editor.hidden_note(d.view)
	return fmt.bprintf(
		buf,
		" %s  %s%s%s%s%s%s%s%s  %d:%d  %d lines",
		e.mode,
		// Before the path: a long one would push it off the screen.
		"[" if d.notice != "" else "",
		d.notice,
		"]  " if d.notice != "" else "",
		d.path if d.path != "" else "[new]",
		" [+]" if editor.modified(d) else "",
		" [saving]" if d.saving else "",
		" " if note != "" else "",
		note,
		line + 1,
		layout.column(editor.flow(e, d), d.view.cursor) + 1,
		layout.last_line(d.text) + 1,
	)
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
