package editor

// One line of help next to the cursor while something is typed. It keeps off
// the line it is about, and the popup keeps off it.

import "core:strings"
import "core:unicode/utf8"
import "tzt:glyph"

Hint :: struct {
	active: bool,
	text:   string, // owned
	mark:   [2]int, // the bytes of text that matter now, shown standing out
}

// hint_show shows text, a single line, until hint_close. Of a line wider than
// the screen the part around mark is shown.
hint_show :: proc(e: ^Editor, text: string, mark: [2]int) {
	assert(mark[0] >= 0 && mark[0] <= mark[1] && mark[1] <= len(text), "editor: the mark is not in the hint")
	owned := strings.clone(text)
	delete(e.hint.text)
	e.hint = {active = true, text = owned, mark = mark}
}

hint_close :: proc(e: ^Editor) {
	delete(e.hint.text)
	e.hint = {}
}

@(private)
NO_ROW :: -1

// _hint_row returns the row above the line with the cursor, or the one below
// it at the top of the screen. NO_ROW: neither is there, or there is no hint.
@(private)
_hint_row :: proc(e: ^Editor) -> int {
	if !e.hint.active do return NO_ROW
	if e.cursor_rows[0] > 0 do return e.cursor_rows[0] - 1
	below := e.cursor_rows[1] + 1
	return below if below < e.display.rows - FOOTER else NO_ROW
}

@(private)
CUT :: "…"

@(private)
CUT_CELLS :: 1

@(private)
_draw_hint :: proc(e: ^Editor, row: int) {
	s := &e.display
	text, mark := e.hint.text, e.hint.mark
	cells, end := _measure_line(text, s.columns)
	from := 0
	if end < len(text) {
		cells = s.columns
		from = min(_start_before(text, mark[1], s.columns - CUT_CELLS), mark[0])
	}
	column := clamp(s.cursor.column, 0, s.columns - cells)
	style := e.theme.status
	marked := style
	marked.attrs += {.Bold, .Underline}
	if from > 0 do column = _draw_line(e, row, column, CUT, style, s.columns)
	column = _draw_line(e, row, column, text[from:mark[0]], style, s.columns)
	column = _draw_line(e, row, column, text[mark[0]:mark[1]], marked, s.columns)
	_draw_line(e, row, column, text[mark[1]:], style, s.columns)
}

// _measure_line returns how many cells text takes, and where it stops fitting.
@(private)
_measure_line :: proc(text: string, columns: int) -> (cells, end: int) {
	buf: [glyph.SHAPE_BUFFER]u8
	for end < len(text) {
		// Most text is this, and decor is measured with every key.
		if ' ' <= text[end] && text[end] <= '~' && (end + 1 == len(text) || text[end + 1] < utf8.RUNE_SELF) {
			if cells == columns do return
			cells += 1
			end += 1
			continue
		}
		size := glyph.first_size(text[end:])
		shape := glyph.shape(transmute([]u8)text[end:end + size], cells, &buf)
		if cells + shape.cells > columns do return
		cells += shape.cells
		end += size
	}
	return
}

// _start_before returns how far back from end text can begin to take no more
// than columns.
@(private)
_start_before :: proc(text: string, end, columns: int) -> int {
	buf: [glyph.SHAPE_BUFFER]u8
	start, cells := end, 0
	for start > 0 {
		_, size := utf8.decode_last_rune(text[:start])
		cells += glyph.shape(transmute([]u8)text[start - size:start], 0, &buf).cells
		if cells > columns do break
		start -= size
	}
	return start
}
