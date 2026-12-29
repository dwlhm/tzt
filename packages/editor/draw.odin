package editor

import "core:fmt"
import "core:slice"
import "core:unicode/utf8"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"
import "tzt:screen"

// Gutter is the column left of the text. nil procedures: there is none.
Gutter :: struct {
	width: proc(text: ^rope.Node) -> int,
	// cursor_line is as many lines from line as are shown between them.
	label: proc(e: ^Editor, line, cursor_line: int, buf: []u8) -> string,
}

// Rows below the text: the status and the message or prompt.
@(private)
FOOTER :: 2

set_size :: proc(e: ^Editor, rows, columns: int) {
	screen.resize(&e.display, max(rows, FOOTER + 1), max(columns, 1))
	_layout_panes(e)
}

text_rows :: proc(e: ^Editor) -> int {
	if e.active_pane != nil && e.active_pane.pane.rect.rows > 0 {
		return e.active_pane.pane.rect.rows
	}
	return max(e.display.rows - FOOTER, 1)
}

// draw returns the bytes that bring the terminal up to date.
draw :: proc(e: ^Editor) -> []u8 {
	s := &e.display
	screen.clear_next(s)
	s.cursor.shape = e.shape
	if e.consent.active {
		rect := Rect{0, 0, max(s.rows - FOOTER, 1), s.columns}
		_draw_text(e, {text = e.consent.plan, width = s.columns}, &e.consent.view, rect, 0, true, nil)
	} else {
		_sync_active_to_pane(e)
		_fire_looks(e, e.root_pane)
		_draw_split_node(e, e.root_pane)
		hint_row := _hint_row(e)
		if hint_row != NO_ROW do _draw_hint(e, hint_row)
		if e.popup.active do _draw_popup(e, hint_row)
	}
	_draw_footer(e)
	return screen.present(s)
}

// scroll moves the view and the cursor by rows. The view goes down only until
// the last row is at its bottom, the cursor to the end.
scroll :: proc(e: ^Editor, rows: int) {
	d := e.current
	f := flow(e, d)
	top := layout.row_start(f, d.view.top)
	d.view.top = layout.rows_from(f, top, rows)
	if rows > 0 {
		last := layout.cursor_row(f, rope.length(d.text))
		// A view that was already further down stays.
		d.view.top = max(top, min(d.view.top, layout.rows_from(f, last, 1 - text_rows(e))))
	}
	row := layout.cursor_row(f, d.view.cursor)
	column := layout.row_column(f, row, d.view.cursor)
	target := layout.rows_from(f, row, rows)
	at := layout.at_row_column(f, target, column)
	// Not every row of a figure has a character. Going on to the next one keeps
	// the cursor from being stuck in a tall one.
	if rows > 0 do for at < rope.length(d.text) && layout.cursor_row(f, at) < target do at = glyph.next(d.text, at)
	move(d, at)
}

// place scrolls so the cursor's row is the given row of the view.
place :: proc(e: ^Editor, row: int) {
	d := e.current
	f := flow(e, d)
	d.view.top = layout.rows_from(f, layout.cursor_row(f, d.view.cursor), -row)
}

@(private)
SIGN_WIDTH :: 1

// _gutter_for returns how wide the signs and the label next to them are in a
// pane of cols columns. What would leave too little for the text is left out,
// the signs first.
@(private)
_gutter_for :: proc(e: ^Editor, d: ^Document, cols: int) -> (signs, label: int) {
	if e.gutter.width != nil && !d.bare do label = e.gutter.width(d.text)
	if label * 2 >= cols do label = 0
	if _has_signs(d) && (label + SIGN_WIDTH) * 2 < cols do signs = SIGN_WIDTH
	return
}

@(private)
_gutter_width_for :: proc(e: ^Editor, d: ^Document, cols: int) -> int {
	signs, label := _gutter_for(e, d, cols)
	return signs + label
}

// _flow_for returns how d falls in a pane of cols columns that shows view.
@(private)
_flow_for :: proc(e: ^Editor, d: ^Document, view: ^View, cols: int) -> layout.Flow {
	_align(d)
	width := max(cols - _gutter_width_for(e, d, cols), 1)
	if d.measure > 0 && e.options.wrap do width = min(width, d.measure)
	decor, raw := _decor_for(e, d, view)
	return {
		text      = d.text,
		width     = width,
		margin    = d.source.margin,
		tab_width = e.options.tab_width,
		no_wrap   = !e.options.wrap,
		hidden    = &view.hidden.lines if view.hidden != nil else nil,
		decor     = decor,
		raw       = raw,
	}
}

@(private)
_draw_split_node :: proc(e: ^Editor, node: ^Split_Node) {
	if node == nil do return
	if node.is_leaf {
		rect := node.pane.rect
		if rect.rows <= 0 || rect.cols <= 0 do return
		d := node.pane.document
		is_active := node == e.active_pane
		view := &d.view if is_active else &node.pane.view
		f := _flow_for(e, d, view, rect.cols)
		_draw_text(e, f, view, rect, _gutter_width_for(e, d, rect.cols), is_active, d)
		if is_active do node.pane.view = d.view
		return
	}
	_draw_split_node(e, node.first)
	_draw_split_node(e, node.second)
	rect := node.rect
	vertical := node.axis == .Vertical
	limit := rect.cols if vertical else rect.rows
	if limit < 3 do return
	count := rect.rows if vertical else rect.cols
	fixed := node.first.rect.col + node.first.rect.cols if vertical else node.first.rect.row + node.first.rect.rows
	ch := "│" if vertical else "─"
	for i in 0 ..< count {
		r := rect.row + i if vertical else fixed
		c := fixed if vertical else rect.col + i
		screen.put(&e.display, r, c, ch, 1, e.theme.border)
	}
}

// _reveal moves view.top as little as needed to show the cursor's row, and
// centres it after a jump. It returns where that row starts, and the first of
// the rows from view.top on, which are those that it came by.
@(private)
_reveal :: proc(f: layout.Flow, r: ^glyph.Reader, view: ^View, height: int) -> (row: int, seen: []layout.Row) {
	cursor := min(view.cursor, rope.length(f.text))
	if f.no_wrap {
		cur_col := layout.column(f, cursor)
		if cur_col < view.left_col {
			view.left_col = cur_col
		} else if cur_col >= view.left_col + f.width {
			view.left_col = cur_col - f.width + 1
		}
	} else {
		view.left_col = 0
	}
	row = layout.cursor_row(f, cursor)
	top := layout.row_of(f, r, min(view.top, rope.length(f.text)))
	view.top = top.start
	at := top.start
	// A visual row never spans more than one layout segment plus line margin.
	// Hidden lines take bytes but no rows, so with them bytes say nothing.
	max_row_bytes := layout.SEGMENT + layout.MARGIN_MAX + 1
	hides := layout.hidden_len(f.hidden) > 0
	if row < at {
		if !hides && at - row > height * max_row_bytes {
			view.top = layout.rows_from(f, row, -height / 2)
		} else {
			view.top = row if layout.rows_from(f, at, -height) <= row else layout.rows_from(f, row, -height / 2)
		}
		return
	}
	if hides || row - at <= 2 * height * max_row_bytes {
		rows := make([dynamic]layout.Row, 0, 2 * height, context.temp_allocator)
		append(&rows, top)
		for distance in 0 ..< 2 * height {
			if rows[distance].start == row {
				seen = rows[max(distance - height + 1, 0):]
				view.top = seen[0].start
				return
			}
			append(&rows, layout.row_next(f, r, rows[distance]) or_break)
		}
	}
	view.top = layout.rows_from(f, row, -height / 2)
	return
}

@(private)
_draw_text :: proc(e: ^Editor, f: layout.Flow, view: ^View, rect: Rect, left: int, is_active: bool, d: ^Document) {
	height := rect.rows
	if height <= 0 do return
	r := glyph.Reader{text = f.text}
	cursor_start, seen := _reveal(f, &r, view, height)
	if d != nil do _fire_view(e, d, view^)
	cursor_line := rope.line_of(f.text, min(view.cursor, rope.length(f.text)))

	active_layers: [MAX_SPAN_LAYERS]^Span_Layer
	active_count := 0
	if d != nil {
		for &layer in d.layers {
			if layer.version == d.version && len(layer.spans) > 0 && active_count < MAX_SPAN_LAYERS {
				active_layers[active_count] = &layer
				active_count += 1
			}
		}
	}

	text_col := rect.col + left
	max_col := rect.col + rect.cols
	left_col := view.left_col if f.no_wrap else 0
	signs, label := 0, 0
	if d != nil do signs, label = _gutter_for(e, d, rect.cols)
	cursor_line_seen := false
	row: layout.Row
	for row_idx in 0 ..< height {
		if row_idx < len(seen) do row = seen[row_idx]
		else if row_idx == 0 do row = layout.row_at(f, &r, view.top)
		else do row = layout.row_next(f, &r, row) or_break
		screen_row := rect.row + row_idx
		figure, line, start, end, last := row.figure, row.line.number, row.start, row.end, row.last
		at_cursor := is_active && cursor_line >= line && cursor_line <= (figure.last if figure != nil else line)
		if at_cursor {
			if !cursor_line_seen do e.cursor_rows[0] = screen_row
			cursor_line_seen = true
			e.cursor_rows[1] = screen_row
		}
		if label > 0 && start == row.first {
			buf: [32]u8
			text := e.gutter.label(e, line, line - layout.lines_between(f, cursor_line, line), buf[:])
			_draw_line(e, screen_row, rect.col + signs, text, e.theme.gutter_current if at_cursor else e.theme.gutter, text_col)
		}
		if signs > 0 && start == row.first {
			if sign, ok := sign_at(d, line); ok {
				bytes, size := utf8.encode_rune(sign.char)
				screen.put(&e.display, screen_row, rect.col, string(bytes[:size]), 1, sign.style)
			}
		}
		column: int
		if figure != nil {
			column = _draw_figure(e, d, view, figure, start, screen_row, text_col, max_col) - text_col
			line = figure.last // what is behind it is about that one
		} else {
			column = _draw_row(e, f, &r, d, view, row, screen_row, text_col, max_col, left_col, active_layers[:active_count])
		}
		if is_active && start == cursor_start {
			at := layout.column(f, view.cursor) if f.no_wrap else layout.column_in(f, row, view.cursor)
			e.display.cursor.row = screen_row
			e.display.cursor.column = min(text_col + max(at - left_col, 0), max_col - 1)
		}
		if last && end >= view.selection[0] && end < view.selection[1] && text_col + column < max_col {
			screen.put(&e.display, screen_row, text_col + column, " ", 1, e.theme.selection)
		}
		if last && text_col + column < max_col do for layer in active_layers[:active_count] {
			i, _ := slice.binary_search_by(layer.spans[:], end, proc(span: Span, at: int) -> slice.Ordering {
				return .Less if span.start < at else .Greater
			})
			if i < len(layer.spans) && layer.spans[i].start == end && layer.spans[i].end == end && layer.spans[i].style.bg != 0 {
				screen.put(&e.display, screen_row, text_col + column, " ", 1, layer.spans[i].style)
			}
		}
		if last && f.decor != nil && figure == nil do column = _draw_behind(e, d, f, line, screen_row, text_col, text_col + column, max_col) - text_col
		if last && view.hidden != nil && view.hidden.counted {
			column = max(_draw_hidden(e, f, line, screen_row, text_col, text_col + column, max_col) - text_col, column)
		}
		if last && d != nil do _draw_notes(e, d, line, screen_row, text_col + column, max_col)
	}
}

// Blank columns before a line's note.
@(private)
NOTE_GAP :: 2

// _draw_hidden says how many lines are hidden below line, behind its text or,
// where that leaves no room, over its end. It returns the column after that,
// 0 when it said nothing.
@(private)
_draw_hidden :: proc(e: ^Editor, f: layout.Flow, line, row, text_col, column, max_col: int) -> int {
	index, hidden := layout.hidden_find(f.hidden, line + 1)
	if !hidden do return 0
	range := layout.hidden_range(f.hidden, index)
	if range.first != line + 1 do return 0
	buf: [48]u8
	count := range.last - range.first + 1
	text := fmt.bprintf(buf[:], " ··· %d %s ", count, "line" if count == 1 else "lines")
	at := min(column + NOTE_GAP - 1, max_col - utf8.rune_count(text))
	if at < text_col do return 0
	return _draw_line(e, row, at, text, e.theme.gutter, max_col)
}

// _draw_notes draws what the current note layers say about line from column on.
@(private)
_draw_notes :: proc(e: ^Editor, d: ^Document, line, row, column, max_col: int) {
	column := column
	for &layer in d.notes {
		if layer.version != d.version do continue
		i, found := slice.binary_search_by(layer.notes[:], line, proc(note: Line_Note, line: int) -> slice.Ordering {
			return slice.cmp(note.line, line)
		})
		if !found do continue
		note := &layer.notes[i]
		column = _draw_line(e, row, column + NOTE_GAP, note.text, note.style, max_col)
	}
}

@(private)
_merge_style :: proc(dst: ^screen.Style, src: screen.Style) {
	if src.fg != 0 do dst.fg = src.fg
	if src.bg != 0 do dst.bg = src.bg
	dst.attrs += src.attrs
}

@(private)
_draw_row :: proc(
	e: ^Editor,
	f: layout.Flow,
	r: ^glyph.Reader,
	d: ^Document, // nil only without decor
	view: ^View,
	row: layout.Row,
	screen_row, text_col, max_col, left_col: int,
	layers: []^Span_Layer,
) -> (visible_col: int) {
	indices: [MAX_SPAN_LAYERS]int = ---
	if len(layers) > 0 {
		for layer, li in layers {
			spans := layer.spans[:]
			lo, hi := 0, len(spans)
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if spans[mid].end <= row.start {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			indices[li] = lo
		}
	}
	visible_width := max(max_col - text_col, 0)
	prefix, prefix_cells, frame := layout.row_prefix(f, row.line.number, row.start == row.first)
	if prefix_cells > 0 {
		_draw_line(e, screen_row, text_col, prefix, d.decor.kept.looks[frame.tag].style, max_col)
		visible_col = min(prefix_cells, visible_width)
	}
	w := layout.walk_from(f, r, row.line.number, row.start)
	for step in layout.walk_next(&w, row.end) {
		at, shape, col := step.start, step.shape, prefix_cells + step.column
		if col >= left_col + visible_width do break
		if step.swap != nil {
			// Only where rows wrap, so left_col is 0.
			style := d.decor.kept.swap_styles[step.swap.tag]
			if step.start < view.selection[1] && step.end > view.selection[0] do _merge_style(&style, e.theme.selection)
			_draw_line(e, screen_row, text_col + col, step.swap.text, style, max_col)
			visible_col = min(col + step.cells, visible_width)
			continue
		}
		if col + shape.cells > left_col {
			style: screen.Style
			for layer, li in layers {
				spans := layer.spans[:]
				idx := indices[li]
				for idx < len(spans) && spans[idx].end <= at do idx += 1
				indices[li] = idx
				if idx < len(spans) && spans[idx].start <= at do _merge_style(&style, spans[idx].style)
			}
			if at >= view.selection[0] && at < view.selection[1] do _merge_style(&style, e.theme.selection)
			if shape.escaped do style.attrs += {.Dim}
			vis := col - left_col
			if vis >= 0 && text_col + vis + shape.cells <= max_col {
				_put_shape(e, screen_row, text_col + vis, shape, style)
			} else if vis < 0 && len(shape.text) == shape.cells {
				skip := -vis
				for i in skip ..< shape.cells {
					if text_col + (i - skip) >= max_col do break
					screen.put(&e.display, screen_row, text_col + (i - skip), shape.text[i:i + 1], 1, style)
				}
			}
			visible_col = min(col + shape.cells - left_col, visible_width)
		}
	}
	return
}

// POPUP_COLUMNS is the most that a popup at the cursor takes.
@(private)
POPUP_COLUMNS :: 72

@(private)
_draw_popup :: proc(e: ^Editor, hint_row: int) {
	p := &e.popup
	if !p.active || len(p.items) == 0 do return
	s := &e.display
	avail_rows := max(s.rows - FOOTER, 1)
	visible := min(len(p.items), min(p.max_rows, avail_rows))
	// A box at the cursor goes below it, or above it where it fits better.
	above, below := s.cursor.row, s.cursor.row + 1
	if hint_row != NO_ROW {
		if hint_row > s.cursor.row {
			below = hint_row + 1
		} else {
			above = hint_row
		}
	}
	upwards := visible > avail_rows - below && above > avail_rows - below
	if p.anchor == .Cursor do visible = min(visible, above if upwards else avail_rows - below)
	if visible <= 0 do return

	top_item := 0
	if p.selected >= visible do top_item = p.selected - visible + 1
	if top_item + visible > len(p.items) do top_item = max(len(p.items) - visible, 0)

	start_row, start_col, width := 0, 0, s.columns
	if p.anchor == .Bottom {
		start_row = avail_rows - visible
	} else {
		max_len := 16
		for i in top_item ..< top_item + visible {
			max_len = max(max_len, len(p.items[i]) + 2)
		}
		width = min(max_len, POPUP_COLUMNS, s.columns)
		start_row = above - visible if upwards else below
		start_col = clamp(s.cursor.column, 0, max(s.columns - width, 0))
	}

	end_col := min(start_col + width, s.columns)
	for i in 0 ..< visible {
		idx := top_item + i
		row := start_row + i
		style := e.theme.popup_selected if idx == p.selected else e.theme.popup
		for c in start_col ..< end_col do screen.put(s, row, c, " ", 1, style)
		_draw_line(e, row, start_col + 1, p.items[idx], style, end_col)
	}
}

@(private)
_draw_footer :: proc(e: ^Editor) {
	s := &e.display
	status, last := s.rows - 2, s.rows - 1
	_draw_status(e, status)
	if e.prompt.active {
		column := _draw_line(e, last, 0, e.prompt.label, {}, s.columns)
		column = _draw_line(e, last, column, string(e.prompt.text[:]), {}, s.columns)
		s.cursor = {last, min(column, s.columns - 1), .Bar}
		return
	}
	_draw_line(e, last, 0, e.message.text, e.theme.error if e.message.error else {}, s.columns)
}

@(private)
_put_shape :: proc(e: ^Editor, row, col: int, shape: glyph.Shape, style: screen.Style) {
	if len(shape.text) == shape.cells {
		for i in 0 ..< shape.cells do screen.put(&e.display, row, col + i, shape.text[i:i + 1], 1, style)
	} else {
		screen.put(&e.display, row, col, shape.text, shape.cells, style)
	}
}

// _draw_cluster draws one cluster at column, counted from left, and returns
// its width.
@(private)
_draw_cluster :: proc(e: ^Editor, row, left, column, max_col: int, cluster: []u8, style: screen.Style) -> int {
	buf: [glyph.SHAPE_BUFFER]u8
	style := style
	shape := glyph.shape(cluster, column, &buf)
	if shape.escaped do style.attrs += {.Dim}
	if left + column + shape.cells > max_col do return shape.cells
	_put_shape(e, row, left + column, shape, style)
	return shape.cells
}

// _draw_line draws one line of plain text up to max_col and returns the column
// after what it drew.
@(private)
_draw_line :: proc(e: ^Editor, row, column: int, text: string, style: screen.Style, max_col: int) -> int {
	column := column
	for rest := text; len(rest) > 0 && column < max_col; {
		size := glyph.first_size(rest)
		column += _draw_cluster(e, row, 0, column, max_col, transmute([]u8)rest[:size], style)
		rest = rest[size:]
	}
	return column
}
