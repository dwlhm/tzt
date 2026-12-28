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
	kept:        Kept_Decor,
}

// Kept_Decor is what the slices of a Decor are of, and what belongs to each of
// their members. The tag of a member is its index.
@(private)
Kept_Decor :: struct {
	swaps:       [dynamic]layout.Swap,
	swap_styles: [dynamic]screen.Style,
	frames:      [dynamic]layout.Frame,
	looks:       [dynamic]Frame_Look,
	figures:     [dynamic]layout.Figure,
	runs:        [dynamic][]Decor_Run,
	blocks:      [dynamic][]u8, // what all strings are in, one for each change
	size, used:  int, // of the blocks, and how much of that is still pointed into
}

@(private)
Frame_Look :: struct {
	style:        screen.Style,
	behind:       string,
	behind_style: screen.Style,
}

// Decor_Place is the start of a line: how much of the text is before it.
Decor_Place :: struct {
	bytes, lines: int,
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
	return change_decor(d, version, {}, {}, {}, swaps, frames, figures)
}

// change_decor is set_decor after an edit that made [from, old_to) of the text
// that d has decor for into [from, new_to). It is given the decor of that part.
// What was before it stays, and what was behind it moves along.
change_decor :: proc(d: ^Document, version: u64, from, old_to, new_to: Decor_Place, swaps: []Decor_Swap, frames: []Decor_Frame, figures: []Decor_Figure = nil) -> bool {
	if d == nil || version != d.version do return false
	k := &d.decor.kept
	bytes, lines := new_to.bytes - old_to.bytes, new_to.lines - old_to.lines

	first_swap, old_swap := _changed_part(k.swaps[:], from.bytes, old_to.bytes, proc(s: ^layout.Swap) -> int {return s.start})
	first_frame, old_frame := _changed_part(k.frames[:], from.lines, old_to.lines, proc(f: ^layout.Frame) -> int {return f.line})
	first_figure, old_figure := _changed_part(k.figures[:], from.lines, old_to.lines, proc(f: ^layout.Figure) -> int {return f.first})
	for swap in k.swaps[first_swap:old_swap] do k.used -= len(swap.text)
	for i in first_frame ..< old_frame do for text in _frame_texts(k, i) do k.used -= len(text^)
	for runs in k.runs[first_figure:old_figure] {
		for run in runs do k.used -= len(run.text)
		delete(runs)
	}
	_make_room(&k.swaps, first_swap, old_swap, len(swaps))
	_make_room(&k.swap_styles, first_swap, old_swap, len(swaps))
	_make_room(&k.frames, first_frame, old_frame, len(frames))
	_make_room(&k.looks, first_frame, old_frame, len(frames))
	_make_room(&k.figures, first_figure, old_figure, len(figures))
	_make_room(&k.runs, first_figure, old_figure, len(figures))
	if bytes != 0 || lines != 0 || len(swaps) != old_swap - first_swap || len(frames) != old_frame - first_frame || len(figures) != old_figure - first_figure {
		for i in first_swap + len(swaps) ..< len(k.swaps) {
			swap := &k.swaps[i]
			swap.start, swap.end, swap.tag = swap.start + bytes, swap.end + bytes, i
		}
		for i in first_frame + len(frames) ..< len(k.frames) {
			frame := &k.frames[i]
			frame.line, frame.tag = frame.line + lines, i
		}
		for i in first_figure + len(figures) ..< len(k.figures) {
			figure := &k.figures[i]
			figure.first, figure.last, figure.tag = figure.first + lines, figure.last + lines, i
			figure.start, figure.end = figure.start + bytes, figure.end + bytes
		}
	}

	size := 0
	for figure in figures do for run in figure.runs do size += len(run.text)
	for swap in swaps do size += len(swap.text)
	for frame in frames do size += len(frame.first) + len(frame.rest) + len(frame.fill) + len(frame.tail) + len(frame.behind)
	block := _add_block(k, size)
	k.used += size
	// The same few texts, such as the lines of a table, come again and again.
	Measured :: struct {
		text:  string,
		cells: int,
	}
	Keeper :: struct {
		bytes:    strings.Builder,
		measured: [64]Measured,
	}
	keep :: proc(b: ^Keeper, text: string) -> (kept: string, cells: int) {
		if text == "" do return
		from := strings.builder_len(b.bytes)
		strings.write_string(&b.bytes, text)
		kept = strings.to_string(b.bytes)[from:]
		known := &b.measured[(len(text) + int(text[len(text) - 1])) % len(b.measured)]
		if known.text != kept do known^ = {kept, cells_of(kept)}
		return kept, known.cells
	}
	b := Keeper{bytes = strings.builder_from_bytes(block)}
	behind := k.swaps[first_swap - 1].end if first_swap > 0 else 0
	for swap, n in swaps {
		assert(behind <= swap.start && swap.start < swap.end && swap.end <= rope.length(d.text), "editor: swaps are not in order")
		behind = swap.end
		text, cells := keep(&b, swap.text)
		i := first_swap + n
		k.swaps[i], k.swap_styles[i] = {swap.start, swap.end, text, cells, i}, swap.style
	}
	next_swap := first_swap + len(swaps)
	assert(next_swap == len(k.swaps) || behind <= k.swaps[next_swap].start, "editor: swaps are not in order")
	line := k.frames[first_frame - 1].line if first_frame > 0 else -1
	for frame, n in frames {
		assert(line < frame.line, "editor: frames are not in order")
		line = frame.line
		i := first_frame + n
		kept := layout.Frame{line = frame.line, tag = i}
		kept.first, kept.first_cells = keep(&b, frame.first)
		kept.rest, kept.rest_cells = keep(&b, frame.rest)
		kept.tail, kept.tail_cells = keep(&b, frame.tail)
		fill_cells: int
		kept.fill, fill_cells = keep(&b, frame.fill)
		assert(fill_cells <= 1, "editor: fill is wider than one column")
		text, _ := keep(&b, frame.behind)
		k.frames[i], k.looks[i] = kept, {frame.style, text, frame.behind_style}
	}
	next_frame := first_frame + len(frames)
	assert(next_frame == len(k.frames) || line < k.frames[next_frame].line, "editor: frames are not in order")
	line = k.figures[first_figure - 1].last if first_figure > 0 else -1
	for figure, n in figures {
		assert(line < figure.first && figure.first <= figure.last, "editor: figures are not in order")
		line = figure.last
		start, end := rope.line_start(d.text, figure.first), rope.line_end(d.text, figure.last)
		assert(figure.rows > 0 && figure.rows <= end - start + 1, "editor: a figure has more rows than its lines have bytes")
		i := first_figure + n
		k.figures[i] = {lines = {figure.first, figure.last}, start = start, end = end, rows = figure.rows, tag = i}
		k.runs[i] = make([]Decor_Run, len(figure.runs))
		for run, j in figure.runs {
			assert(j == 0 || figure.runs[j - 1].row <= run.row, "editor: the runs of a figure are not in order")
			k.runs[i][j] = run
			k.runs[i][j].text, _ = keep(&b, run.text)
		}
	}
	next_figure := first_figure + len(figures)
	assert(next_figure == len(k.figures) || line < k.figures[next_figure].first, "editor: figures are not in order")
	_tidy_blocks(k)
	d.decor.version = version
	d.decor.lines = {k.swaps[:], k.frames[:], k.figures[:]}
	return true
}

// _changed_part returns the indices [first, old_end) of the items whose place is
// in [from, old_to).
@(private)
_changed_part :: proc(items: []$T, from, old_to: int, $place: proc(item: ^T) -> int) -> (first, old_end: int) {
	first_from :: proc(items: []T, at: int) -> int {
		lo, hi := 0, len(items)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			if place(&items[mid]) < at do lo = mid + 1
			else do hi = mid
		}
		return lo
	}
	return first_from(items, from), first_from(items, old_to)
}

@(private)
_frame_texts :: proc(k: ^Kept_Decor, index: int) -> [5]^string {
	frame := &k.frames[index]
	return {&frame.first, &frame.rest, &frame.fill, &frame.tail, &k.looks[index].behind}
}

// _make_room makes [first, old_end) of array count long. What is there then is
// to be written.
@(private)
_make_room :: proc(array: ^[dynamic]$T, first, old_end, count: int) {
	old := len(array)
	wanted := first + count + old - old_end
	resize(array, max(old, wanted))
	copy(array[first + count:], array[old_end:old])
	resize(array, wanted)
}

@(private)
_add_block :: proc(k: ^Kept_Decor, size: int) -> []u8 {
	if size == 0 do return nil
	block := make([]u8, size)
	append(&k.blocks, block)
	k.size += size
	return block
}

// BLOCKS_MIN is how much of the blocks may be of no use in any case.
@(private)
BLOCKS_MIN :: 16 * 1024

// _tidy_blocks puts all strings into one block once more than half is of no
// use. As many bytes were replaced since the last time, so it costs a fixed
// amount for each of those.
@(private)
_tidy_blocks :: proc(k: ^Kept_Decor) {
	if k.size <= 2 * k.used + BLOCKS_MIN do return
	old := k.blocks
	k.blocks, k.size = nil, 0
	block := _add_block(k, k.used)
	at := 0
	move :: proc(block: []u8, at: ^int, text: ^string) {
		start := at^
		at^ += copy(block[start:], text^)
		text^ = string(block[start:at^])
	}
	for &swap in k.swaps do move(block, &at, &swap.text)
	for i in 0 ..< len(k.frames) do for text in _frame_texts(k, i) do move(block, &at, text)
	for runs in k.runs do for &run in runs do move(block, &at, &run.text)
	assert(at == k.used, "editor: decor has lost count of its strings")
	for unused in old do delete(unused)
	delete(old)
}

clear_decor :: proc(d: ^Document) {
	_free_decor(&d.decor)
}

@(private)
_free_decor :: proc(decor: ^Decor) {
	k := &decor.kept
	delete(k.swaps)
	delete(k.swap_styles)
	delete(k.frames)
	delete(k.looks)
	delete(k.figures)
	for runs in k.runs do delete(runs)
	delete(k.runs)
	for block in k.blocks do delete(block)
	delete(k.blocks)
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
	if len(d.decor.swaps) == 0 && len(d.decor.frames) == 0 && len(d.decor.figures) == 0 do return nil, 0
	if d != e.current || view != &d.view || e.mode != INSERT do return &d.decor.lines, -1
	raw = rope.line_of(d.text, min(view.cursor, rope.length(d.text)))
	if d.growing && raw >= layout.last_line(d.text) do raw = -1
	return &d.decor.lines, raw
}

// _draw_figure draws the row of figure that starts at start, and returns the
// column after it.
@(private)
_draw_figure :: proc(e: ^Editor, d: ^Document, view: ^View, figure: ^layout.Figure, start, row, text_col, max_col: int) -> int {
	runs := d.decor.kept.runs[figure.tag]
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
	look := d.decor.kept.looks[frame.tag]
	style := look.style
	right := min(text_col + f.width, max_col)
	column := column
	column = _draw_line(e, row, column, look.behind, look.behind_style, max_col)
	if frame.fill == "" && frame.tail == "" do return column
	tail_at := right - frame.tail_cells
	if tail_at < column do tail_at = right // no room for it
	if frame.fill != "" do for column < tail_at do column = _draw_line(e, row, column, frame.fill, style, tail_at)
	if tail_at < right do column = _draw_line(e, row, tail_at, frame.tail, style, right)
	return column
}
