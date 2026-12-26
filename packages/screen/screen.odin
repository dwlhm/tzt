package screen

// A grid of cells and the bytes that turn what the terminal shows into it.
// Only cells that differ are written.

import "core:fmt"
import "core:mem"
import "core:unicode/utf8"

Attribute :: enum u8 {
	Bold,
	Dim,
	Italic,
	Underline,
	Reverse,
}

// Color is a terminal palette index plus one; 0 is the terminal's default.
Color :: distinct u16

Style :: struct {
	fg, bg: Color,
	attrs:  bit_set[Attribute; u8],
}

CELL_BYTES :: 30

Cell :: struct {
	text:  [CELL_BYTES]u8,
	size:  u8,
	cells: u8, // 0: covered by the wide cell to its left
	style: Style,
}

Cursor_Shape :: enum u8 {
	Block = 2,
	Bar   = 6,
}

Cursor :: struct {
	row, column: int,
	shape:       Cursor_Shape,
}

Screen :: struct {
	rows, columns: int,
	cursor:        Cursor,
	shown_cursor:  Cursor,
	next, shown:   []Cell,
	unknown:       bool, // what the terminal shows is not known
	out:           [dynamic]u8,
}

destroy :: proc(s: ^Screen) {
	delete(s.next)
	delete(s.shown)
	delete(s.out)
}

resize :: proc(s: ^Screen, rows, columns: int) {
	delete(s.next)
	delete(s.shown)
	s.rows, s.columns = rows, columns
	s.next = make([]Cell, rows * columns)
	s.shown = make([]Cell, rows * columns)
	s.unknown = true
}

clear_next :: proc(s: ^Screen) {
	for row in 0 ..< s.rows do fill(s, row, 0, {})
}

// fill blanks row from column to its end.
fill :: proc(s: ^Screen, row, column: int, style: Style) {
	blank := Cell{size = 1, cells = 1, style = style}
	blank.text[0] = ' '
	for &cell in s.next[row * s.columns + column:(row + 1) * s.columns] do cell = blank
}

// put draws one cluster; what does not fit the row is left out.
put :: proc(s: ^Screen, row, column: int, text: string, cells: int, style: Style) {
	if row < 0 || row >= s.rows || column < 0 || column + cells > s.columns do return
	size := len(text)
	if size > CELL_BYTES {
		size = CELL_BYTES
		for !utf8.rune_start(text[size]) do size -= 1
	}
	at := row * s.columns + column
	cell := Cell{size = u8(size), cells = u8(cells), style = style}
	copy(cell.text[:], text[:size])
	s.next[at] = cell
	for i in 1 ..< cells do s.next[at + i] = {style = style}
}

// present returns the bytes to write. They stay valid until the next call.
present :: proc(s: ^Screen) -> []u8 {
	clear(&s.out)
	same := !s.unknown && s.cursor == s.shown_cursor
	if same && mem.compare(mem.slice_to_bytes(s.next), mem.slice_to_bytes(s.shown)) == 0 do return nil

	append(&s.out, "\x1b[?2026h\x1b[?25l\x1b[0m")
	if s.unknown do append(&s.out, "\x1b[2J")
	style: Style
	for row in 0 ..< s.rows {
		// Where the terminal's cursor is; -1 when that is not certain.
		pen := -1
		for column in 0 ..< s.columns {
			at := row * s.columns + column
			cell := &s.next[at]
			if !s.unknown && cell^ == s.shown[at] || cell.cells == 0 do continue
			if pen != column && !_write_over(s, row, pen, column, style) do _move(s, row, column)
			if cell.style != style {
				style = cell.style
				_style(s, style)
			}
			append(&s.out, ..cell.text[:cell.size])
			// Terminals disagree on the width of anything but ASCII.
			pen = column + 1 if cell.size == 1 else -1
		}
	}
	_move(s, s.cursor.row, s.cursor.column)
	_write(s, "\x1b[%d q\x1b[?25h\x1b[?2026l", int(s.cursor.shape))
	copy(s.shown, s.next)
	s.shown_cursor = s.cursor
	s.unknown = false
	return s.out[:]
}

// A cursor move takes at least this many bytes.
@(private)
MOVE_BYTES :: 6

// _write_over gets from pen to column by writing the few unchanged cells
// between them again, when that is shorter than moving.
@(private)
_write_over :: proc(s: ^Screen, row, pen, column: int, style: Style) -> bool {
	if pen < 0 || column - pen > MOVE_BYTES do return false
	between := s.next[row * s.columns + pen:row * s.columns + column]
	for cell in between do if cell.size != 1 || cell.cells != 1 || cell.style != style do return false
	for cell in between do append(&s.out, cell.text[0])
	return true
}

@(private)
_move :: proc(s: ^Screen, row, column: int) {
	_write(s, "\x1b[%d;%dH", row + 1, column + 1)
}

@(private)
_style :: proc(s: ^Screen, style: Style) {
	append(&s.out, "\x1b[0")
	if .Bold in style.attrs do append(&s.out, ";1")
	if .Dim in style.attrs do append(&s.out, ";2")
	if .Italic in style.attrs do append(&s.out, ";3")
	if .Underline in style.attrs do append(&s.out, ";4")
	if .Reverse in style.attrs do append(&s.out, ";7")
	if style.fg != 0 do _write(s, ";38;5;%d", int(style.fg) - 1)
	if style.bg != 0 do _write(s, ";48;5;%d", int(style.bg) - 1)
	append(&s.out, "m")
}

@(private)
_write :: proc(s: ^Screen, format: string, args: ..any) {
	buf: [64]u8
	append(&s.out, fmt.bprintf(buf[:], format, ..args))
}
