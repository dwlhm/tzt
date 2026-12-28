package layout

// Where text falls on screen: every line wraps at the width, and every
// question costs a bounded amount of work however long the line is. A line
// longer than SEGMENT bytes is laid out in segments that each start a row.

import "tzt:glyph"
import "tzt:rope"

SEGMENT :: 4 * 1024

// Margin returns how many bytes at the start of line the person does not see.
// They must end in a control character, so nothing after them joins them.
Margin :: proc(line: []u8) -> int

MARGIN_MAX :: 32

Flow :: struct {
	text:      ^rope.Node,
	width:     int,
	margin:    Margin, // nil: none
	tab_width: int,    // 0: glyph.TAB_STOP (8)
	no_wrap:   bool,   // true: one visual row per logical line
	hidden:    ^Hidden, // lines without rows; nil: none
	decor:     ^Decor, // nil: the text is shown as it is
	raw:       int, // with decor: the line that no swap is for, as it is edited
}

@(private)
_tab_stop :: proc(f: Flow) -> int {
	return f.tab_width if f.tab_width > 0 else glyph.TAB_STOP
}

// last_line ignores the empty line after a final newline.
last_line :: proc(text: ^rope.Node) -> int {
	return rope.line_count(text) - (2 if rope.ends_line(text) else 1)
}

// text_start returns where the visible part of line starts.
text_start :: proc(f: Flow, line: int) -> int {
	if f.margin == nil do return rope.line_start(f.text, line)
	return _visible(f, rope.line_numbered(f.text, line))
}

@(private)
_visible :: proc(f: Flow, line: rope.Line) -> int {
	if f.margin == nil do return line.start
	buf: [MARGIN_MAX]u8
	size := min(MARGIN_MAX, line.end - line.start)
	return line.start + f.margin(rope.read(f.text, line.start, buf[:size]))
}

// Row is one row and the line it is of, so that going on from it does not look
// for that line again. It is good for as long as its flow is.
Row :: struct {
	line:       rope.Line, // for a figure all of its lines, with the number of the first
	first:      int, // where what is visible of line starts
	start, end: int,
	last:       bool, // line ends with it
	figure:     ^Figure, // nil: none
}

// row_at returns the row that starts at start.
row_at :: proc(f: Flow, r: ^glyph.Reader, start: int) -> Row {
	line := rope.line_at(f.text, start)
	if figure := figure_of(f, line.number); figure != nil do return _figure_row(figure, start)
	return _text_row(f, r, line, _visible(f, line), start)
}

// row_next returns the row below row.
row_next :: proc(f: Flow, r: ^glyph.Reader, row: Row) -> (next: Row, ok: bool) {
	if !row.last && !f.no_wrap {
		if row.figure != nil do return _figure_row(row.figure, row.end), true
		return _text_row(f, r, row.line, row.first, row.end), true
	}
	number := row.figure.last if row.figure != nil else row.line.number
	below := lines_from(f, number, 1)
	if below <= number do return row, false
	if figure := figure_of(f, below); figure != nil do return _figure_row(figure, figure.start), true
	above := rope.Line{number, row.line.start, row.line.end}
	line := rope.line_after(f.text, above) if below == number + 1 else rope.line_numbered(f.text, below)
	first := _visible(f, line)
	return _text_row(f, r, line, first, first), true
}

@(private)
_figure_row :: proc(figure: ^Figure, start: int) -> Row {
	row := Row{{figure.first, figure.start, figure.end}, figure.start, start, start + 1, false, figure}
	if start - figure.start >= figure.rows - 1 do row.end, row.last = figure.end, true
	return row
}

// _text_row returns the row of line that starts at start. It ends after a blank,
// so that words stay whole; a word that is wider than a row is cut. The blank
// itself may be one past the width.
@(private)
_text_row :: proc(f: Flow, r: ^glyph.Reader, line: rope.Line, first, start: int) -> Row {
	if f.no_wrap do return {line, first, start, line.end, true, nil}
	limit := line.end if first + SEGMENT > line.end else min(_next_segment(f, first, start), line.end)
	_, prefix, _ := row_prefix(f, line.number, start == first)
	width := f.width - prefix
	w := walk_from(f, r, line.number, start)
	end := start
	word := start // where the word at end starts
	inked := false // something before end is not blank
	for step in walk_next(&w, limit) {
		if step.column + step.cells > width && step.start > start {
			if step.blank && step.column >= width {
				end = step.end
			} else if !step.blank && word > start {
				end = word
			}
			break
		}
		end = step.end
		inked |= !step.blank
		if step.blank && inked do word = end // indentation stays with what it indents
	}
	return {line, first, start, end, end >= line.end, nil}
}

// row_end returns where the row that starts at start ends, and whether the
// line ends with it.
row_end :: proc(f: Flow, start: int) -> (end: int, last: bool) {
	r := glyph.Reader{text = f.text}
	row := row_at(f, &r, start)
	return row.end, row.last
}

// row_of returns the row that shows offset. An offset on a hidden line belongs
// to the end of the shown line above it.
row_of :: proc(f: Flow, r: ^glyph.Reader, offset: int) -> Row {
	line := rope.line_at(f.text, offset)
	shown := near_line(f, min(line.number, last_line(f.text)))
	if figure := figure_of(f, shown); figure != nil {
		return _figure_row(figure, figure.start + clamp(offset - figure.start, 0, figure.rows - 1))
	}
	offset := offset
	if shown != line.number {
		is_above := shown < line.number
		line = rope.line_numbered(f.text, shown)
		offset = line.end if is_above else line.start
	}
	first := _visible(f, line)
	if f.no_wrap do return _text_row(f, r, line, first, first)
	row := _text_row(f, r, line, first, _segment(f, first, max(offset, first)))
	for offset >= row.end && !row.last do row = _text_row(f, r, line, first, row.end)
	return row
}

// row_start returns where the row that shows offset starts.
row_start :: proc(f: Flow, offset: int) -> int {
	r := glyph.Reader{text = f.text}
	return row_of(f, &r, offset).start
}

// row_below returns the start of the row after the one that starts at start.
row_below :: proc(f: Flow, start: int) -> (below: int, ok: bool) {
	r := glyph.Reader{text = f.text}
	row: Row
	row, ok = row_next(f, &r, row_at(f, &r, start))
	return row.start, ok
}

// row_above returns the start of the row before the one that starts at start.
row_above :: proc(f: Flow, start: int) -> (above: int, ok: bool) {
	line := rope.line_at(f.text, start)
	number := line.number
	if figure := figure_of(f, number); figure != nil {
		if start > figure.start do return start - 1, true
		number = figure.first
	} else if !f.no_wrap && start > _visible(f, line) {
		return row_start(f, glyph.prev(f.text, start)), true
	}
	above = lines_from(f, number, -1)
	if above >= number do return start, false
	return row_start(f, rope.line_end(f.text, above)), true
}

// rows_from returns the start of the row that is rows below (or, negative,
// above) the one that starts at start, or the last one there is.
rows_from :: proc(f: Flow, start, rows: int) -> int {
	if rows == 0 && !f.no_wrap do return start
	if f.no_wrap do return text_start(f, lines_from(f, rope.line_of(f.text, start), rows))
	r := glyph.Reader{text = f.text}
	if rows > 0 {
		row := row_at(f, &r, start)
		for _ in 0 ..< rows do row = row_next(f, &r, row) or_break
		return row.start
	}
	at := start
	for left := -rows; left > 0; {
		line := rope.line_at(f.text, at)
		first, before: int
		figure := figure_of(f, line.number)
		if figure != nil {
			if up := min(at - figure.start, left); up > 0 {
				at -= up
				left -= up
				continue
			}
		} else {
			first = _visible(f, line)
		}
		if figure == nil && at > first {
			before = glyph.prev(f.text, at)
		} else {
			number := figure.first if figure != nil else line.number
			above := lines_from(f, number, -1)
			if above >= number do break
			if over := figure_of(f, above); over != nil {
				at = over.start + over.rows - 1
				left -= 1
				continue
			}
			line = rope.line_numbered(f.text, above)
			first, before = _visible(f, line), line.end
		}
		// Rows are only known from the start of their segment, so count them
		// all once instead of walking there again for each.
		from := _text_row(f, &r, line, first, _segment(f, first, max(before, first)))
		row, count := from, 1
		for ; before >= row.end && !row.last; count += 1 do row = _text_row(f, &r, line, first, row.end)
		if left > 1 {
			row = from
			for _ in 0 ..< count - left do row = _text_row(f, &r, line, first, row.end)
		}
		at = row.start
		left -= count
	}
	return at
}

// row_column returns the column of offset inside the row that starts at start,
// with what stands before the row.
row_column :: proc(f: Flow, start, offset: int) -> int {
	line := rope.line_at(f.text, start)
	if figure_of(f, line.number) != nil do return 0
	return _column_in(f, line.number, start == _visible(f, line), start, offset)
}

// column_in is row_column for a row that is known.
column_in :: proc(f: Flow, row: Row, offset: int) -> int {
	if row.figure != nil do return 0
	return _column_in(f, row.line.number, row.start == row.first, row.start, offset)
}

@(private)
_column_in :: proc(f: Flow, line: int, is_first: bool, start, offset: int) -> int {
	_, prefix, _ := row_prefix(f, line, is_first)
	_, column := _walk(f, line, start, offset, max(int))
	return prefix + column
}

// at_row_column returns the offset of what is at column in the row that starts
// at start. Left of the text that is its start, and right of it the end of the
// line, or the last character when the line goes on in the next row. In a figure
// it is the last character that cursor_row has in that row or above it.
at_row_column :: proc(f: Flow, start, column: int) -> int {
	r := glyph.Reader{text = f.text}
	row := row_at(f, &r, start)
	if row.figure != nil do return _at_figure_row(f, row.figure, start - row.figure.start)
	_, prefix, _ := row_prefix(f, row.line.number, start == row.first)
	at, _ := _walk(f, row.line.number, start, row.end, max(column - prefix, 0))
	return at if at < row.end || row.last else glyph.prev(f.text, row.end)
}

// column returns the column of offset in its line, as if the line did not
// wrap. Whole segments before it count one column per byte.
column :: proc(f: Flow, offset: int) -> int {
	line := rope.line_at(f.text, offset)
	first := _visible(f, line)
	from := _segment(f, first, max(offset, first))
	_, column := _walk(_as_text(f), line.number, from, offset, max(int))
	return from - first + column
}

// at_column returns the offset in line nearest to column from the left.
at_column :: proc(f: Flow, line, column: int) -> int {
	first := text_start(f, line)
	stop := rope.line_end(f.text, line)
	from := _segment(f, first, min(first + column, stop))
	offset, _ := _walk(_as_text(f), line, from, stop, column - (from - first))
	return offset
}

@(private)
_as_text :: proc(f: Flow) -> Flow {
	f := f
	f.decor = nil
	return f
}

// _walk steps from start until offset stop or until the cluster that covers
// column, whichever comes first. What a swap stands for is one step.
@(private)
_walk :: proc(f: Flow, line, start, stop, column: int) -> (at, reached: int) {
	r := glyph.Reader{text = f.text}
	w := walk_from(f, &r, line, start)
	at = start
	for step in walk_next(&w, stop) {
		if step.column + step.cells > column || step.swap != nil && step.end > stop do break
		at, reached = step.end, w.column
	}
	return
}

// _segment returns the start of the segment that holds offset, in the line
// whose visible text starts at first.
@(private)
_segment :: proc(f: Flow, first, offset: int) -> int {
	whole := (offset - first) / SEGMENT * SEGMENT
	return first if whole == 0 else glyph.floor(f.text, first + whole)
}

// _next_segment returns the start of the segment after the one holding start.
@(private)
_next_segment :: proc(f: Flow, first, start: int) -> int {
	for whole := (start - first) / SEGMENT + 1; ; whole += 1 {
		next := first + whole * SEGMENT
		if next >= rope.length(f.text) do return rope.length(f.text)
		// A segment can start a little before its multiple of SEGMENT.
		if limit := glyph.floor(f.text, next); limit > start do return limit
	}
}
