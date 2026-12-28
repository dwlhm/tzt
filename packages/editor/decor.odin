package editor

// How a document looks where that is not how its text reads: parts of it shown
// as something else, and lines with something around them. The text stays as it
// is for every edit, search and copy, and the line that is typed in is shown
// without swaps. Going over a line does not change how it looks.

import "core:slice"
import "core:strings"
import "tzt:layout"
import "tzt:rope"
import "tzt:screen"

// Decor_Swap shows text for the bytes [start, end) of one line, or nothing.
Decor_Swap :: struct {
	start, end: int,
	text:       string,
	style:      screen.Style,
}

// Decor_Frame puts first before the first row of line and rest before its
// others. Right behind the text stands behind. After that fill, one column
// wide, goes on to the end of the row, where tail stands.
Decor_Frame :: struct {
	line:                    int,
	first, rest, fill, tail: string,
	style:                   screen.Style, // of these four
	behind:                  string,
	behind_style:            screen.Style,
}

// Decor_Figure is shown in place of the lines first to last as a whole, on rows
// of its own, until the cursor comes to one of them. Each row needs a byte of
// those lines; figure_room says how many there are.
Decor_Figure :: struct {
	first, last: int,
	rows:        int,
	runs:        []Decor_Run, // in the order of the rows
}

// Decor_Run is a part of one row of a figure, behind the runs before it.
Decor_Run :: struct {
	row:   int,
	text:  string,
	style: screen.Style,
}

// figure_room returns how many rows a figure in place of text may have, which
// is whole lines without the last line break.
figure_room :: proc(text: string) -> int {
	return len(text) + 1
}

// Highlight colours the code in text, which is written in language: a name as
// people call it, or what file names end with. Spans count from the start of
// text. It runs while a frame is made, so text must be short. nil: no colours.
Highlight :: struct {
	run:  proc(data: rawptr, language: string, text: []u8, out: ^[dynamic]Span),
	data: rawptr,
}

// cells_of returns how many columns text takes in decor.
cells_of :: proc(text: string) -> int {
	cells, _ := _measure_line(text, max(int))
	return cells
}

Decor :: struct {
	using lines: layout.Decor,
	version:     u64, // of the text it is for; for any other it is not shown
	bytes:       []u8, // what all its strings are in
	styles:      []screen.Style, // tag is the index
	behind:      []Behind, // for each frame
	runs:        [][]Decor_Run, // for each figure
}

@(private)
Behind :: struct {
	text:  string,
	style: screen.Style,
}

// set_decor replaces the decor of d if version matches d.version. After the
// next edit it is not shown until it is set again. Swaps must be in order and
// apart, frames in order with one for a line. A line of more than
// layout.SEGMENT bytes can have no swaps. Figures must be in order and apart;
// swaps and frames on their lines are for when the lines are shown. All is
// copied.
set_decor :: proc(d: ^Document, version: u64, swaps: []Decor_Swap, frames: []Decor_Frame, figures: []Decor_Figure = nil) -> bool {
	if d == nil || version != d.version do return false
	_free_decor(&d.decor)
	size := 0
	for figure in figures do for run in figure.runs do size += len(run.text)
	for swap in swaps do size += len(swap.text)
	for frame in frames do size += len(frame.first) + len(frame.rest) + len(frame.fill) + len(frame.tail) + len(frame.behind)
	d.decor = {
		version = version,
		bytes   = make([]u8, size),
		styles  = make([]screen.Style, len(swaps) + len(frames)),
		behind  = make([]Behind, len(frames)),
		runs    = make([][]Decor_Run, len(figures)),
		lines   = {
			swaps   = make([]layout.Swap, len(swaps)),
			frames  = make([]layout.Frame, len(frames)),
			figures = make([]layout.Figure, len(figures)),
		},
	}
	b := strings.builder_from_bytes(d.decor.bytes)
	keep :: proc(b: ^strings.Builder, text: string) -> (kept: string, cells: int) {
		from := strings.builder_len(b^)
		strings.write_string(b, text)
		kept = strings.to_string(b^)[from:]
		return kept, cells_of(kept)
	}
	length := rope.length(d.text)
	behind := 0
	for swap, i in swaps {
		assert(behind <= swap.start && swap.start < swap.end && swap.end <= length, "editor: swaps are not in order")
		behind = swap.end
		text, cells := keep(&b, swap.text)
		d.decor.swaps[i] = {swap.start, swap.end, text, cells, i}
		d.decor.styles[i] = swap.style
	}
	for frame, i in frames {
		assert(i == 0 || frames[i - 1].line < frame.line, "editor: frames are not in order")
		tag := len(swaps) + i
		kept := layout.Frame{line = frame.line, tag = tag}
		kept.first, kept.first_cells = keep(&b, frame.first)
		kept.rest, kept.rest_cells = keep(&b, frame.rest)
		kept.tail, kept.tail_cells = keep(&b, frame.tail)
		fill_cells: int
		kept.fill, fill_cells = keep(&b, frame.fill)
		assert(fill_cells <= 1, "editor: fill is wider than one column")
		d.decor.behind[i].text, _ = keep(&b, frame.behind)
		d.decor.behind[i].style = frame.behind_style
		d.decor.frames[i], d.decor.styles[tag] = kept, frame.style
	}
	for figure, i in figures {
		assert(figure.first <= figure.last && (i == 0 || figures[i - 1].last < figure.first), "editor: figures are not in order")
		start, end := rope.line_start(d.text, figure.first), rope.line_end(d.text, figure.last)
		assert(figure.rows > 0 && figure.rows <= end - start + 1, "editor: a figure has more rows than its lines have bytes")
		d.decor.figures[i] = {lines = {figure.first, figure.last}, start = start, end = end, rows = figure.rows, tag = i}
		d.decor.runs[i] = make([]Decor_Run, len(figure.runs))
		for run, j in figure.runs {
			assert(j == 0 || figure.runs[j - 1].row <= run.row, "editor: the runs of a figure are not in order")
			d.decor.runs[i][j] = run
			d.decor.runs[i][j].text, _ = keep(&b, run.text)
		}
	}
	return true
}

clear_decor :: proc(d: ^Document) {
	_free_decor(&d.decor)
}

@(private)
_free_decor :: proc(decor: ^Decor) {
	delete(decor.swaps)
	delete(decor.frames)
	delete(decor.figures)
	for runs in decor.runs do delete(runs)
	delete(decor.runs)
	delete(decor.bytes)
	delete(decor.styles)
	delete(decor.behind)
	decor^ = {}
}

// row_width returns how wide a row of d is in the narrowest pane that shows it,
// or would be in the one in focus.
row_width :: proc(e: ^Editor, d: ^Document) -> int {
	narrowest :: proc(e: ^Editor, d: ^Document, node: ^Split_Node) -> int {
		if node == nil do return max(int)
		if !node.is_leaf do return min(narrowest(e, d, node.first), narrowest(e, d, node.second))
		if node.pane.document != d || node.pane.rect.cols <= 0 do return max(int)
		return _flow_for(e, d, &d.view, node.pane.rect.cols).width
	}
	width := narrowest(e, d, e.root_pane)
	return width if width < max(int) else flow(e, d).width
}

// _fire_looks calls on_look for what the panes below node show.
@(private)
_fire_looks :: proc(e: ^Editor, node: ^Split_Node) {
	if node == nil do return
	if !node.is_leaf {
		_fire_looks(e, node.first)
		_fire_looks(e, node.second)
		return
	}
	d := node.pane.document
	if d == nil do return
	look := Look{row_width(e, d), e.options.emoji}
	if look == d.look do return
	d.look = look
	for hook in e.hooks do if hook.on_look != nil do hook.on_look(e, hook.data, d)
}

// _decor_for returns what a flow over d as view shows it needs.
@(private)
_decor_for :: proc(e: ^Editor, d: ^Document, view: ^View) -> (decor: ^layout.Decor, raw: int) {
	if d.decor.version != d.version || !e.options.wrap || !e.options.decor do return nil, 0
	if len(d.decor.styles) == 0 && len(d.decor.runs) == 0 do return nil, 0
	if d != e.current || view != &d.view || e.mode != INSERT do return &d.decor.lines, -1
	raw = rope.line_of(d.text, min(view.cursor, rope.length(d.text)))
	if d.growing && raw >= layout.last_line(d.text) do raw = -1
	return &d.decor.lines, raw
}

// _draw_figure draws the row of figure that starts at start, and returns the
// column after it.
@(private)
_draw_figure :: proc(e: ^Editor, d: ^Document, view: ^View, figure: ^layout.Figure, start, row, text_col, max_col: int) -> int {
	runs := d.decor.runs[figure.tag]
	index := start - figure.start
	selected := figure.start < view.selection[1] && figure.end >= view.selection[0] && view.selection[0] < view.selection[1]
	column := text_col
	first, _ := slice.binary_search_by(runs, index, proc(run: Decor_Run, row: int) -> slice.Ordering {
		return .Less if run.row < row else .Greater
	})
	for run in runs[first:] {
		if run.row != index do break
		style := run.style
		// The colour of the text can be what a picture is made of.
		if selected do style.bg = e.theme.selection.bg
		column = _draw_line(e, row, column, run.text, style, max_col)
	}
	return column
}

// _draw_behind draws what the frame of line has behind its text, which ends at
// column, and returns the column after it.
@(private)
_draw_behind :: proc(e: ^Editor, d: ^Document, f: layout.Flow, line, row, text_col, column, max_col: int) -> int {
	frame := layout.frame_of(f, line)
	if frame == nil do return column
	style := d.decor.styles[frame.tag]
	behind := d.decor.behind[frame.tag - len(d.decor.swaps)]
	right := min(text_col + f.width, max_col)
	column := column
	column = _draw_line(e, row, column, behind.text, behind.style, max_col)
	if frame.fill == "" && frame.tail == "" do return column
	tail_at := right - frame.tail_cells
	if tail_at < column do tail_at = right // no room for it
	if frame.fill != "" do for column < tail_at do column = _draw_line(e, row, column, frame.fill, style, tail_at)
	if tail_at < right do column = _draw_line(e, row, tail_at, frame.tail, style, right)
	return column
}
