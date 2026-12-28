package markup

// A drawing made of characters: lines that join where they meet, and texts on
// top of them.

import "core:slice"
import "core:strings"
import "tzt:editor"

@(private)
Side :: enum u8 {
	Up,
	Down,
	Left,
	Right,
}

@(private)
Sides :: bit_set[Side;u8]

@(private)
Weight :: enum u8 {
	Normal,
	Dotted,
	Thick,
}

// Point is one cell with lines: the sides of it that they reach.
@(private)
Point :: struct {
	sides:  Sides,
	weight: Weight,
	owner:  int, // lines of the same owner are one line
}

@(private)
Label :: struct {
	row, column, cells: int,
	text:               string,
	style:              editor.Style,
}

@(private)
Canvas :: struct {
	rows, columns: int,
	points:        []Point,
	labels:        [dynamic]Label,
	line:          editor.Style,
}

@(private)
_canvas :: proc(rows, columns: int, line: editor.Style) -> Canvas {
	return {rows, columns, make([]Point, rows * columns, context.temp_allocator), make([dynamic]Label, context.temp_allocator), line}
}

@(private)
_write :: proc(c: ^Canvas, row, column: int, text: string, style: editor.Style) {
	assert(row >= 0 && row < c.rows && column >= 0, "markup: a text is off the canvas")
	append(&c.labels, Label{row, column, editor.cells_of(text), text, style})
}

// _stroke makes a line reach sides of a cell. Where lines of two owners cross,
// they do not join: the one that goes across is behind the other.
@(private)
_stroke :: proc(c: ^Canvas, row, column: int, sides: Sides, weight: Weight, owner: int) {
	UPRIGHT :: Sides{.Up, .Down}
	ACROSS :: Sides{.Left, .Right}
	point := &c.points[row * c.columns + column]
	if point.sides != {} && point.owner != owner {
		if sides <= ACROSS && point.sides == UPRIGHT do return
		if sides == UPRIGHT && point.sides == ACROSS do point.sides = {}
	}
	point.sides += sides
	point.weight, point.owner = weight, owner
}

// What a cell looks like, by the bits of its sides.
@(private)
LINES := [Weight][16]string {
	.Normal = {" ", "│", "│", "│", "─", "┘", "┐", "┤", "─", "└", "┌", "├", "─", "┴", "┬", "┼"},
	.Dotted = {" ", "┆", "┆", "┆", "┄", "┘", "┐", "┤", "┄", "└", "┌", "├", "┄", "┴", "┬", "┼"},
	.Thick  = {" ", "┃", "┃", "┃", "━", "┛", "┓", "┫", "━", "┗", "┏", "┣", "━", "┻", "┳", "╋"},
}

// _runs returns the canvas as runs for the rows from first on, each behind
// before.
@(private)
_runs :: proc(c: ^Canvas, runs: ^[dynamic]editor.Decor_Run, first: int, before: editor.Decor_Run) {
	slice.stable_sort_by(c.labels[:], proc(a, b: Label) -> bool {
		return a.row < b.row || a.row == b.row && a.column < b.column
	})
	next := 0
	for row in 0 ..< c.rows {
		append(runs, editor.Decor_Run{first + row, before.text, before.style})
		b := strings.builder_make(context.temp_allocator)
		flush :: proc(c: ^Canvas, runs: ^[dynamic]editor.Decor_Run, row: int, b: ^strings.Builder) {
			if strings.builder_len(b^) == 0 do return
			append(runs, editor.Decor_Run{row, strings.clone(strings.to_string(b^), context.temp_allocator), c.line})
			strings.builder_reset(b)
		}
		for column := 0; column < c.columns; {
			for next < len(c.labels) && c.labels[next].row == row && c.labels[next].column < column do next += 1 // covered
			if next < len(c.labels) && c.labels[next].row == row && c.labels[next].column == column && c.labels[next].cells > 0 {
				label := c.labels[next]
				flush(c, runs, first + row, &b)
				append(runs, editor.Decor_Run{first + row, label.text, label.style})
				column += label.cells
				next += 1
				continue
			}
			point := c.points[row * c.columns + column]
			strings.write_string(&b, LINES[point.weight][transmute(u8)point.sides])
			column += 1
		}
		for next < len(c.labels) && c.labels[next].row == row do next += 1
		if strings.trim_space(strings.to_string(b)) != "" do flush(c, runs, first + row, &b)
	}
}

// _wrapped breaks text into lines of at most width columns, between words
// where it can, and says how wide they are.
@(private)
_wrapped :: proc(text: string, width: int) -> (lines: []string, widest: int) {
	found := make([dynamic]string, context.temp_allocator)
	rest := text
	for written in strings.split_lines_iterator(&rest) {
		start, end := 0, 0 // of the line so far
		part := strings.trim_space(written)
		for at := 0; at < len(part); {
			stop := strings.index_byte(part[at:], ' ')
			stop = len(part) if stop < 0 else at + stop
			if end > start && editor.cells_of(part[start:stop]) > width {
				append(&found, part[start:end])
				start = at
			}
			end = stop
			at = stop + 1
		}
		append(&found, part[start:])
	}
	if len(found) == 0 do append(&found, "")
	for line in found do widest = max(widest, editor.cells_of(line))
	return found[:], widest
}
