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
	lines := rope.line_count(text)
	size := rope.length(text)
	if lines > 1 && rope.line_start(text, lines - 1) == size do return lines - 2
	return lines - 1
}

// text_start returns where the visible part of line starts.
text_start :: proc(f: Flow, line: int) -> int {
	start := rope.line_start(f.text, line)
	if f.margin == nil do return start
	buf: [MARGIN_MAX]u8
	size := min(MARGIN_MAX, rope.line_end(f.text, line) - start)
	return start + f.margin(rope.read(f.text, start, buf[:size]))
}

// row_end returns where the row that starts at start ends, and whether the
// line ends with it. A row ends after a blank, so that words stay whole; a word
// that is wider than a row is cut. The blank itself may be one past the width.
row_end :: proc(f: Flow, start: int) -> (end: int, last: bool) {
	line := rope.line_of(f.text, start)
	if figure := figure_of(f, line); figure != nil {
		if start - figure.start < figure.rows - 1 do return start + 1, false
		return figure.end, true
	}
	stop := rope.line_end(f.text, line)
	if f.no_wrap do return stop, true
	limit := min(_next_segment(f, text_start(f, line), start), stop)
	_, prefix := row_prefix(f, start)
	width := f.width - prefix
	r := glyph.Reader{text = f.text}
	w := walk_from(f, &r, start)
	end = start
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
	return end, end >= stop
}

// row_start returns where the row that shows offset starts. An offset on a
// hidden line belongs to the end of the shown line above it.
row_start :: proc(f: Flow, offset: int) -> int {
	line := rope.line_of(f.text, offset)
	shown := near_line(f, min(line, last_line(f.text)))
	if figure := figure_of(f, shown); figure != nil {
		return figure.start + clamp(offset - figure.start, 0, figure.rows - 1)
	}
	first := text_start(f, shown)
	if f.no_wrap do return first
	offset := offset if line == shown else rope.line_end(f.text, shown) if shown < line else first
	start := _segment(f, first, max(offset, first))
	for {
		end, last := row_end(f, start)
		if offset < end || last do return start
		start = end
	}
}

// row_below returns the start of the row after the one that starts at start.
row_below :: proc(f: Flow, start: int) -> (below: int, ok: bool) {
	if !f.no_wrap {
		end, last := row_end(f, start)
		if !last do return end, true
	}
	line := rope.line_of(f.text, start)
	if figure := figure_of(f, line); figure != nil do line = figure.last
	below = lines_from(f, line, 1)
	if below <= line do return start, false
	return _first_row(f, below), true
}

// _first_row returns the start of the first row of line, or of the figure that
// is shown in its place.
@(private)
_first_row :: proc(f: Flow, line: int) -> int {
	figure := figure_of(f, line)
	return figure.start if figure != nil else text_start(f, line)
}

// row_above returns the start of the row before the one that starts at start.
row_above :: proc(f: Flow, start: int) -> (above: int, ok: bool) {
	line := rope.line_of(f.text, start)
	if figure := figure_of(f, line); figure != nil {
		if start > figure.start do return start - 1, true
		line = figure.first
	} else if !f.no_wrap && start > text_start(f, line) {
		return row_start(f, glyph.prev(f.text, start)), true
	}
	above = lines_from(f, line, -1)
	if above >= line do return start, false
	return row_start(f, rope.line_end(f.text, above)), true
}

// rows_from returns the start of the row that is rows below (or, negative,
// above) the one that starts at start, or the last one there is.
rows_from :: proc(f: Flow, start, rows: int) -> int {
	if f.no_wrap do return text_start(f, lines_from(f, rope.line_of(f.text, start), rows))
	at := start
	for _ in 0 ..< rows do at = row_below(f, at) or_break
	for left := -rows; left > 0; {
		line := rope.line_of(f.text, at)
		if figure := figure_of(f, line); figure != nil {
			if up := min(at - figure.start, left); up > 0 {
				at -= up
				left -= up
				continue
			}
			line = figure.first
		}
		first := _first_row(f, line)
		before := glyph.prev(f.text, at)
		if at <= first {
			above := lines_from(f, line, -1)
			if above >= line do break
			if figure := figure_of(f, above); figure != nil {
				at = figure.start + figure.rows - 1
				left -= 1
				continue
			}
			before = rope.line_end(f.text, above)
			first = text_start(f, above)
		}
		// Rows are only known from the start of their segment, so count them
		// all once instead of walking there again for each.
		from := _segment(f, first, max(before, first))
		last := row_start(f, before)
		count := 1
		for row := from; row < last; count += 1 do row, _ = row_end(f, row)
		row := from
		for _ in 0 ..< count - left do row, _ = row_end(f, row)
		at = row
		left -= count
	}
	return at
}

// row_column returns the column of offset inside the row that starts at start,
// with what stands before the row.
row_column :: proc(f: Flow, start, offset: int) -> int {
	if figure_of(f, rope.line_of(f.text, start)) != nil do return 0
	_, prefix := row_prefix(f, start)
	_, column := _walk(f, start, offset, max(int))
	return prefix + column
}

// at_row_column returns the offset of what is at column in the row that starts
// at start. Left of the text that is its start, and right of it the end of the
// line, or the last character when the line goes on in the next row. In a figure
// it is the last character that cursor_row has in that row or above it.
at_row_column :: proc(f: Flow, start, column: int) -> int {
	if figure := figure_of(f, rope.line_of(f.text, start)); figure != nil do return _at_figure_row(f, figure, start - figure.start)
	_, prefix := row_prefix(f, start)
	end, last := row_end(f, start)
	at, _ := _walk(f, start, end, max(column - prefix, 0))
	return at if at < end || last else glyph.prev(f.text, end)
}

// column returns the column of offset in its line, as if the line did not
// wrap. Whole segments before it count one column per byte.
column :: proc(f: Flow, offset: int) -> int {
	first := text_start(f, rope.line_of(f.text, offset))
	from := _segment(f, first, max(offset, first))
	_, column := _walk(_as_text(f), from, offset, max(int))
	return from - first + column
}

// at_column returns the offset in line nearest to column from the left.
at_column :: proc(f: Flow, line, column: int) -> int {
	first := text_start(f, line)
	stop := rope.line_end(f.text, line)
	from := _segment(f, first, min(first + column, stop))
	offset, _ := _walk(_as_text(f), from, stop, column - (from - first))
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
_walk :: proc(f: Flow, start, stop, column: int) -> (at, reached: int) {
	r := glyph.Reader{text = f.text}
	w := walk_from(f, &r, start)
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
