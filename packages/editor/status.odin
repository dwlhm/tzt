package editor

// The status line: parts with a style each, from the left and from the right.

import "core:fmt"
import "tzt:screen"

MAX_STATUS_PARTS :: 16

Status_Side :: enum {
	Left,
	Right,
}

Status_Part :: struct {
	text:   string,
	style:  screen.Style,
	side:   Status_Side,
	shrink: bool,
}

Status :: struct {
	bytes: [2048]u8,
	used:  int,
	parts: [MAX_STATUS_PARTS]Status_Part,
	count: int,
}

// status_add adds a part after the others of its side. One that may shrink
// loses its start where there is too little room, so that the rest is shown.
status_add :: proc(s: ^Status, side: Status_Side, style: screen.Style, format: string, args: ..any, shrink := false) {
	assert(s.count < MAX_STATUS_PARTS, "editor: too many parts in the status line")
	text := fmt.bprintf(s.bytes[s.used:], format, ..args)
	s.used += len(text)
	s.parts[s.count] = {text, style, side, shrink}
	s.count += 1
}

// The right side is left out where it would take more than half of the line.
@(private)
_draw_status :: proc(e: ^Editor, row: int) {
	columns := e.display.columns
	screen.fill(&e.display, row, 0, e.theme.status)
	if e.status == nil do return
	s := Status{}
	e.status(e, &s)

	cells: [MAX_STATUS_PARTS]int
	total: [Status_Side]int
	for part, i in s.parts[:s.count] {
		cells[i], _ = _measure_line(part.text, max(int))
		total[part.side] += cells[i]
	}
	limit := columns
	if total[.Right] * 2 <= columns do limit -= total[.Right]

	column, over := 0, total[.Left] - limit
	for part, i in s.parts[:s.count] do if part.side == .Left {
		text := part.text
		if part.shrink && over > 0 {
			room := max(cells[i] - over - CUT_CELLS, 0)
			text = text[_start_before(text, len(text), room):]
			column = _draw_line(e, row, column, CUT, part.style, limit)
			over = 0
		}
		column = _draw_line(e, row, column, text, part.style, limit)
	}
	if limit == columns do return
	column = limit
	for part in s.parts[:s.count] do if part.side == .Right do column = _draw_line(e, row, column, part.text, part.style, columns)
}
