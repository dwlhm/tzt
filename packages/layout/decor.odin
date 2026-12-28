package layout

// What the screen shows in place of parts of the text, or beside it, while the
// text stays as it is. Only questions about rows know of it: column and
// at_column count what is in the text, so edits never depend on decor.

import "core:slice"
import "tzt:glyph"
import "tzt:rope"

// Swap shows text for the bytes [start, end) of one line. It is never cut: it
// is on one row as a whole.
Swap :: struct {
	start, end: int,
	text:       string, // "": the bytes are not shown at all
	cells:      int, // of text
	tag:        int, // for whoever made it
}

// Frame is what stands around the text of a line: first before its first row,
// rest before the others. Behind the text the row is filled up with fill, one
// cell wide, and ends with tail.
Frame :: struct {
	line:                                int,
	first, rest, fill, tail:             string,
	first_cells, rest_cells, tail_cells: int,
	tag:                                 int,
}

// Figure is shown in place of the lines first to last as a whole, on as many
// rows as it needs. Row n starts at offset start + n, whatever is there, so that
// every row has an offset of its own: rows may be at most end - start + 1.
// While one of its lines is raw or hidden, its lines are shown instead.
Figure :: struct {
	using lines: Range,
	start, end:  int, // of the bytes, without the last line break
	rows:        int,
	tag:         int, // for whoever made it
}

// Decor has its swaps in order and apart, and at most one frame for a line, in
// order. A line longer than SEGMENT must have no swaps. Figures are in order
// and apart.
Decor :: struct {
	swaps:   []Swap,
	frames:  []Frame,
	figures: []Figure,
}

// figure_of returns the figure that is shown in place of line, nil when there
// is none.
figure_of :: proc(f: Flow, line: int) -> ^Figure {
	if f.decor == nil || len(f.decor.figures) == 0 do return nil
	i, _ := slice.binary_search_by(f.decor.figures, line, proc(figure: Figure, line: int) -> slice.Ordering {
		return .Less if figure.last < line else .Greater
	})
	if i == len(f.decor.figures) do return nil
	figure := &f.decor.figures[i]
	if line < figure.first || f.raw >= figure.first && f.raw <= figure.last do return nil
	if index, _ := hidden_find(f.hidden, figure.last); hidden_len(f.hidden) > 0 && index >= 0 {
		if hidden_range(f.hidden, index).last >= figure.first do return nil
	}
	return figure
}

// cursor_row returns the start of the row that a cursor at offset is shown in.
// It differs from row_start in a figure: each of its lines has a share of the
// rows, so that a cursor that goes through the lines goes through the figure.
cursor_row :: proc(f: Flow, offset: int) -> int {
	line := rope.line_of(f.text, offset)
	figure := figure_of(f, line)
	if figure == nil do return row_start(f, offset)
	first, last := _share(figure, line)
	start := rope.line_start(f.text, line)
	row := min(first + offset - start, last)
	if offset > start && offset >= glyph.prev(f.text, rope.line_end(f.text, line)) do row = last
	return figure.start + row
}

// _share returns the first and last row of figure that are for line. Lines
// share a row where there are more of them.
@(private)
_share :: proc(figure: ^Figure, line: int) -> (first, last: int) {
	count, index := figure.last - figure.first + 1, line - figure.first
	first = index * figure.rows / count
	return first, max((index + 1) * figure.rows / count - 1, first)
}

@(private)
_at_figure_row :: proc(f: Flow, figure: ^Figure, row: int) -> int {
	count := figure.last - figure.first + 1
	line := figure.first + ((row + 1) * count - 1) / figure.rows
	first, last := _share(figure, line)
	start, end := rope.line_start(f.text, line), rope.line_end(f.text, line)
	if row == first || start == end do return start
	final := glyph.prev(f.text, end)
	if row == last || final == start do return final
	return glyph.floor(f.text, min(start + row - first, glyph.prev(f.text, final)))
}

// frame_of returns the frame of line, nil when there is none.
frame_of :: proc(f: Flow, line: int) -> ^Frame {
	if f.decor == nil do return nil
	i, found := slice.binary_search_by(f.decor.frames, line, proc(frame: Frame, line: int) -> slice.Ordering {
		return slice.cmp(frame.line, line)
	})
	return &f.decor.frames[i] if found else nil
}

// row_prefix returns what stands before the row that starts at start. In a flow
// too narrow for it there is none.
row_prefix :: proc(f: Flow, start: int) -> (text: string, cells: int) {
	if f.decor == nil do return
	line := rope.line_of(f.text, start)
	frame := frame_of(f, line)
	if frame == nil do return
	text, cells = frame.rest, frame.rest_cells
	if start == text_start(f, line) do text, cells = frame.first, frame.first_cells
	if cells * 2 > f.width do return "", 0
	return
}

// Walk goes over what a row shows, one Step after the other.
Walk :: struct {
	reader:   ^glyph.Reader,
	swaps:    []Swap, // those that end after at
	at:       int,
	column:   int, // behind the last step, not counting the prefix
	tab_stop: int,
	buf:      [glyph.SHAPE_BUFFER]u8,
}

// Step is one cluster of the text, or the bytes that swap stands for.
Step :: struct {
	start, end: int,
	column:     int,
	cells:      int,
	shape:      glyph.Shape, // valid until the next step; empty for a swap
	swap:       ^Swap, // nil: none
	blank:      bool,
}

walk_from :: proc(f: Flow, reader: ^glyph.Reader, start: int) -> (w: Walk) {
	w.reader, w.at, w.tab_stop = reader, start, _tab_stop(f)
	if f.decor == nil || len(f.decor.swaps) == 0 || rope.line_of(f.text, start) == f.raw do return
	lo, hi := 0, len(f.decor.swaps)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if f.decor.swaps[mid].end <= start do lo = mid + 1
		else do hi = mid
	}
	w.swaps = f.decor.swaps[lo:]
	return
}

// walk_next returns the step at w.at, unless that is stop or after it.
walk_next :: proc(w: ^Walk, stop: int) -> (step: Step, ok: bool) {
	if w.at >= stop do return
	step.start, step.column = w.at, w.column
	for len(w.swaps) > 0 && w.swaps[0].end <= w.at do w.swaps = w.swaps[1:]
	if len(w.swaps) > 0 && w.swaps[0].start <= w.at {
		step.swap = &w.swaps[0]
		step.end, step.cells = step.swap.end, step.swap.cells
	} else {
		cluster := glyph.at(w.reader, w.at)
		step.blank = glyph.class(cluster) == .Blank
		step.shape = glyph.shape(cluster, w.column, &w.buf, w.tab_stop)
		step.end, step.cells = w.at + len(cluster), step.shape.cells
	}
	w.at = step.end
	w.column += step.cells
	return step, true
}
