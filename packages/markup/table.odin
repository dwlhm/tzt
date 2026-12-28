package markup

// Tables: the pipes become lines, and cells are filled up so that columns
// stand below each other. The line under the head becomes its lower edge; the
// top and the bottom go on the empty lines around the table, if there are any.

import "core:strings"
import "tzt:editor"

// Cell is where the text of one is, without the blanks around it.
@(private)
Cell :: struct {
	start, end: int,
	cells:      int, // columns it takes on screen
}

@(private)
Row :: struct {
	line:  int,
	cells: []Cell,
}

@(private)
Align :: enum {
	Left,
	Center,
	Right,
}

// _table shows the table that starts at line first, and returns how many lines
// it took; 0: there is none, or it is wider than a row.
@(private)
_table :: proc(out: ^Out, text: string, lines: []Line, first: int, look: Look) -> int {
	if first + 1 >= len(lines) || strings.index_byte(text[lines[first].start:lines[first].end], '|') < 0 do return 0
	aligns, ok := _table_rule(text[lines[first + 1].start:lines[first + 1].end])
	if !ok do return 0
	next := first + 2
	for next < len(lines) {
		body := text[lines[next].start:lines[next].end]
		if strings.index_byte(body, '|') < 0 do break
		next += 1
	}

	rows := make([dynamic]Row, context.temp_allocator)
	columns := len(aligns)
	for i in first ..< next {
		if !is_short(lines[i]) do return 0
		if i == first + 1 do continue
		cells := _cells(text, lines[i])
		columns = max(columns, len(cells))
		append(&rows, Row{i, cells})
	}
	widths := make([]int, columns, context.temp_allocator)
	for row in rows do for &cell, c in row.cells {
		cell.cells = _shown_cells(text, cell, look)
		widths[c] = max(widths[c], cell.cells)
	}
	total := editor.cells_of(look.indent) + 1
	for width in widths do total += width + 3
	if total > look.width do return 0

	theme := look.theme
	edge :: proc(widths: []int, left, middle, right: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, left)
		for width, i in widths {
			if i > 0 do strings.write_string(&b, middle)
			for _ in 0 ..< width + 2 do strings.write_string(&b, "─")
		}
		strings.write_string(&b, right)
		return strings.to_string(b)
	}
	if first == 0 {
		out.above = {first = look.indent, behind = edge(widths, "┌", "┬", "┐"), behind_style = theme.rule}
	}
	for row, i in rows {
		if i == 1 do _table_edge(out, lines, first + 1, look, edge(widths, "├", "┼", "┤"))
		_table_row(out, text, lines[row.line], row, widths, aligns, look, theme.mine if i == 0 else {})
	}
	if len(rows) == 1 do _table_edge(out, lines, first + 1, look, edge(widths, "├", "┼", "┤"))
	if next < len(lines) && _is_blank(text, lines[next]) {
		frame := put_frame(out, look, next, "", "", {})
		frame.behind, frame.behind_style = edge(widths, "└", "┴", "┘"), theme.rule
		next += 1
	}
	return next - first
}

@(private)
_table_edge :: proc(out: ^Out, lines: []Line, line: int, look: Look, edge: string) {
	if look.indent != "" do put_frame(out, look, line, "", "", {})
	put_swap(out, lines[line].start, lines[line].end, edge, look.theme.rule)
}

@(private)
_table_row :: proc(out: ^Out, text: string, line: Line, row: Row, widths: []int, aligns: []Align, look: Look, base: editor.Style) {
	theme := look.theme
	pad :: proc(b: ^strings.Builder, count: int) {
		for _ in 0 ..< count do strings.write_byte(b, ' ')
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "│ ")
	reached := line.start
	first := "" // for a line that has nothing before its first cell
	for width, c in widths {
		if c < len(row.cells) {
			cell := row.cells[c]
			free := width - cell.cells
			before := 0
			if c < len(aligns) do switch aligns[c] {
			case .Left:
			case .Center: before = free / 2
			case .Right: before = free
			}
			pad(&b, before)
			gap := strings.clone(strings.to_string(b), context.temp_allocator)
			if reached == cell.start do first = gap
			else do put_swap(out, reached, cell.start, gap, theme.rule)
			put_inline(out, text, theme, cell.start, cell.end, base, true)
			reached = cell.end
			strings.builder_reset(&b)
			pad(&b, free - before)
		} else {
			pad(&b, width)
		}
		strings.write_string(&b, " │ " if c < len(widths) - 1 else " │")
	}
	rest := strings.to_string(b)
	if first != "" || look.indent != "" || reached == line.end {
		frame := put_frame(out, look, row.line, first, "", theme.rule)
		if reached == line.end do frame.behind, frame.behind_style = rest, theme.rule
	}
	put_swap(out, reached, line.end, rest, theme.rule)
}

// _table_rule reads the line under the head of a table, like "| --- | :-: |".
@(private)
_table_rule :: proc(line: string) -> (aligns: []Align, ok: bool) {
	body := strings.trim_space(line)
	if strings.index_byte(body, '-') < 0 || strings.index_byte(body, '|') < 0 do return
	body = strings.trim_suffix(strings.trim_prefix(body, "|"), "|")
	found := make([dynamic]Align, context.temp_allocator)
	for part in strings.split_iterator(&body, "|") {
		cell := strings.trim_space(part)
		left, right := strings.has_prefix(cell, ":"), strings.has_suffix(cell, ":")
		dashes := strings.trim_suffix(strings.trim_prefix(cell, ":"), ":")
		if dashes == "" || strings.trim_left(dashes, "-") != "" do return nil, false
		append(&found, Align.Center if left && right else Align.Right if right else Align.Left)
	}
	return found[:], len(found) > 0
}

@(private)
_cells :: proc(text: string, line: Line) -> []Cell {
	cells := make([dynamic]Cell, context.temp_allocator)
	add :: proc(cells: ^[dynamic]Cell, text: string, start, end: int) {
		start, end := start, end
		for start < end && _is_space(text[start]) do start += 1
		for end > start && _is_space(text[end - 1]) do end -= 1
		append(cells, Cell{start = start, end = end})
	}
	start := line.start
	for start < line.end && _is_space(text[start]) do start += 1
	if start < line.end && text[start] == '|' do start += 1
	for at := start; at < line.end; {
		switch text[at] {
		case '\\':
			at += 2
		case '`':
			count := _run(text, at, line.end)
			close := _code_end(text, at + count, line.end, count)
			at = close + count if close >= 0 else at + count
		case '|':
			add(&cells, text, start, at)
			at += 1
			start = at
		case:
			at += 1
		}
	}
	// What is behind the last pipe is a cell, unless it is nothing.
	if strings.trim_space(text[min(start, line.end):line.end]) != "" do add(&cells, text, start, line.end)
	return cells[:]
}

// _shown_cells returns how many columns the text of cell takes once its marks
// are hidden.
@(private)
_shown_cells :: proc(text: string, cell: Cell, look: Look) -> (cells: int) {
	out := out_make()
	put_inline(&out, text, look.theme, cell.start, cell.end, {}, true)
	at := cell.start
	for swap in out.swaps {
		cells += editor.cells_of(text[at:swap.start]) + editor.cells_of(swap.text)
		at = swap.end
	}
	return cells + editor.cells_of(text[at:cell.end])
}
