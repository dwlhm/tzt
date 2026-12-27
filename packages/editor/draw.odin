package editor

import "core:slice"
import "core:unicode/utf8"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"
import "tzt:screen"

// Gutter is the column left of the text. nil procedures: there is none.
Gutter :: struct {
	width: proc(text: ^rope.Node) -> int,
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
		_draw_split_node(e, e.root_pane)
		if e.popup.active do _draw_popup(e)
	}
	_draw_footer(e)
	return screen.present(s)
}

// scroll moves the view and the cursor by rows.
scroll :: proc(e: ^Editor, rows: int) {
	d := e.current
	f := flow(e, d)
	d.view.top = layout.rows_from(f, layout.row_start(f, d.view.top), rows)
	row := layout.row_start(f, d.view.cursor)
	column := layout.row_column(f, row, d.view.cursor)
	target := layout.rows_from(f, row, rows)
	end, _ := layout.row_end(f, target)
	at := target
	for at < end && layout.row_column(f, target, glyph.next(d.text, at)) <= column do at = glyph.next(d.text, at)
	move(d, at)
}

// place scrolls so the cursor's row is the given row of the view.
place :: proc(e: ^Editor, row: int) {
	d := e.current
	f := flow(e, d)
	d.view.top = layout.rows_from(f, layout.row_start(f, d.view.cursor), -row)
}

@(private)
_gutter_width :: proc(e: ^Editor, d: ^Document) -> int {
	return _gutter_width_for(e, d, e.display.columns)
}

@(private)
_gutter_width_for :: proc(e: ^Editor, d: ^Document, cols: int) -> int {
	if e.gutter.width == nil do return 0
	width := e.gutter.width(d.text)
	return width if width * 2 < cols else 0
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
		left := _gutter_width_for(e, d, rect.cols)
		f := layout.Flow {
			text      = d.text,
			width     = max(rect.cols - left, 1),
			margin    = d.source.margin,
			tab_width = e.options.tab_width,
			no_wrap   = !e.options.wrap,
		}
		_draw_text(e, f, view, rect, left, is_active, d)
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
// centres it after a jump.
@(private)
_reveal :: proc(f: layout.Flow, view: ^View, height: int) {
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
	row := layout.row_start(f, cursor)
	view.top = layout.row_start(f, min(view.top, rope.length(f.text)))
	at := view.top
	// A visual row never spans more than one layout segment plus line margin.
	max_row_bytes := layout.SEGMENT + layout.MARGIN_MAX + 1
	if row < at {
		if at - row > height * max_row_bytes {
			view.top = layout.rows_from(f, row, -height / 2)
		} else {
			view.top = row if layout.rows_from(f, at, -height) <= row else layout.rows_from(f, row, -height / 2)
		}
		return
	}
	if row - at <= 2 * height * max_row_bytes {
		for distance in 0 ..< 2 * height {
			if at == row {
				view.top = layout.rows_from(f, view.top, max(distance - height + 1, 0))
				return
			}
			at = layout.rows_from(f, at, 1)
		}
	}
	view.top = layout.rows_from(f, row, -height / 2)
}

@(private)
_draw_text :: proc(e: ^Editor, f: layout.Flow, view: ^View, rect: Rect, left: int, is_active: bool, d: ^Document) {
	height := rect.rows
	if height <= 0 do return
	_reveal(f, view, height)
	if d != nil do _fire_view(e, d, view^)
	cursor_pos := min(view.cursor, rope.length(f.text))
	cursor_line := rope.line_of(f.text, cursor_pos)
	r := glyph.Reader{text = f.text}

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
	tab_stop := f.tab_width if f.tab_width > 0 else glyph.TAB_STOP
	start := view.top
	line := rope.line_of(f.text, start)
	last_ln := layout.last_line(f.text)
	line_text_start := layout.text_start(f, line)
	for row_idx in 0 ..< height {
		screen_row := rect.row + row_idx
		if left > 0 && start == line_text_start {
			buf: [32]u8
			_draw_line(e, screen_row, rect.col, e.gutter.label(e, line, cursor_line, buf[:]), e.theme.gutter, text_col)
		}
		end, last := layout.row_end(f, start)
		column := _draw_row(e, &r, view, screen_row, text_col, max_col, start, end, left_col, tab_stop, active_layers[:active_count])
		if is_active && view.cursor >= start && (view.cursor < end || last && view.cursor <= end) {
			at := layout.column(f, view.cursor) if f.no_wrap else layout.row_column(f, start, view.cursor)
			e.display.cursor.row = screen_row
			e.display.cursor.column = min(text_col + max(at - left_col, 0), max_col - 1)
		}
		if last && end >= view.selection[0] && end < view.selection[1] && text_col + column < max_col {
			screen.put(&e.display, screen_row, text_col + column, " ", 1, e.theme.selection)
		}
		if last && d != nil do _draw_notes(e, d, line, screen_row, text_col + column, max_col)
		if !last {
			start = end
		} else {
			if line >= last_ln do break
			line += 1
			if f.margin == nil {
				start = end + 1
				line_text_start = start
			} else {
				line_text_start = layout.text_start(f, line)
				start = line_text_start
			}
		}
	}
}

// Blank columns before a line's note.
@(private)
NOTE_GAP :: 2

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
	r: ^glyph.Reader,
	view: ^View,
	screen_row, text_col, max_col, start, end, left_col, tab_stop: int,
	layers: []^Span_Layer,
) -> (visible_col: int) {
	indices: [MAX_SPAN_LAYERS]int = ---
	if len(layers) > 0 {
		for layer, li in layers {
			spans := layer.spans[:]
			lo, hi := 0, len(spans)
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if spans[mid].end <= start {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			indices[li] = lo
		}
	}
	visible_width := max(max_col - text_col, 0)
	col := 0
	buf: [glyph.SHAPE_BUFFER]u8
	for at := start; at < end; {
		if col >= left_col + visible_width do break
		cluster := glyph.at(r, at)
		shape := glyph.shape(cluster, col, &buf, tab_stop)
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
		col += shape.cells
		at += len(cluster)
	}
	return
}

@(private)
_draw_popup :: proc(e: ^Editor) {
	p := &e.popup
	if !p.active || len(p.items) == 0 do return
	s := &e.display
	avail_rows := max(s.rows - FOOTER, 1)
	visible := min(len(p.items), min(p.max_rows, avail_rows))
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
		width = min(max_len, min(48, s.columns))
		below := s.cursor.row + 1
		if below + visible <= avail_rows {
			start_row = below
		} else {
			start_row = max(s.cursor.row - visible, 0)
		}
		start_col = clamp(s.cursor.column, 0, max(s.columns - width, 0))
	}

	end_col := min(start_col + width, s.columns)
	for i in 0 ..< visible {
		idx := top_item + i
		row := start_row + i
		style := e.theme.selection if idx == p.selected else e.theme.status
		for c in start_col ..< end_col do screen.put(s, row, c, " ", 1, style)
		_draw_line(e, row, start_col + 1, p.items[idx], style, end_col)
	}
}

@(private)
_draw_footer :: proc(e: ^Editor) {
	s := &e.display
	status, last := s.rows - 2, s.rows - 1
	screen.fill(s, status, 0, e.theme.status)
	buf: [1024]u8
	if e.status != nil do _draw_line(e, status, 0, e.status(e, buf[:]), e.theme.status, s.columns)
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
		_, size := utf8.decode_rune(rest)
		size = max(size, 1)
		column += _draw_cluster(e, row, 0, column, max_col, transmute([]u8)rest[:size], style)
		rest = rest[size:]
	}
	return column
}
