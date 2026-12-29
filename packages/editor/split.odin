package editor

// Binary split layout tree for multi-window panes.

import "tzt:buffer"
import "tzt:layout"
import "tzt:rope"

Rect :: struct {
	row, col, rows, cols: int,
}

Split_Axis :: enum {
	Vertical,
	Horizontal,
}

Pane :: struct {
	id:       int,
	document: ^Document,
	view:     View,
	rect:     Rect,
}

Split_Node :: struct {
	is_leaf: bool,
	pane:    Pane,
	axis:    Split_Axis,
	ratio:   f32,
	first:   ^Split_Node,
	second:  ^Split_Node,
	rect:    Rect,
}

// split divides the active pane in two, placing the new pane on the right or below.
split :: proc(e: ^Editor, vertical: bool) {
	if e.active_pane == nil do return
	_sync_active_to_pane(e)
	cur := e.active_pane
	first := new(Split_Node)
	first.is_leaf = true
	first.pane = cur.pane

	second := new(Split_Node)
	second.is_leaf = true
	second.pane = {
		id       = e.next_pane_id,
		document = cur.pane.document,
		view     = cur.pane.view,
	}
	e.next_pane_id += 1

	cur^ = {
		is_leaf = false,
		axis    = .Vertical if vertical else .Horizontal,
		ratio   = 0.5,
		first   = first,
		second  = second,
		rect    = cur.rect,
	}
	e.active_pane = second
	_layout_panes(e)
}

// focus_pane moves focus to a leaf of e.root_pane.
focus_pane :: proc(e: ^Editor, leaf: ^Split_Node) {
	assert(leaf != nil && leaf.is_leaf, "editor: only a pane can have the focus")
	_activate_pane(e, leaf)
}

// focus_direction moves focus to the nearest pane in direction (dx, dy).
focus_direction :: proc(e: ^Editor, dx, dy: int) {
	if e.active_pane == nil || (dx == 0 && dy == 0) do return
	_layout_panes(e)
	cur := e.active_pane.pane.rect
	best := _find_neighbor(e.root_pane, e.active_pane, cur, dx, dy)
	if best != nil do _activate_pane(e, best)
}

// click_at activates the pane that shows the screen cell (row, col) and puts
// the cursor on the character there. Below the text that is the last row,
// right of a row its end, and in the gutter its start. Returns false where
// there is no pane.
click_at :: proc(e: ^Editor, row, col: int) -> bool {
	leaf := _leaf_at(e.root_pane, row, col)
	if leaf == nil do return false
	_activate_pane(e, leaf)
	_move_to_cell(e, leaf.pane.rect, row, col)
	return true
}

// drag_to moves the cursor to the screen cell (row, col) but stays in the
// active pane. Above or below it, that is the next row out of view.
drag_to :: proc(e: ^Editor, row, col: int) {
	if e.active_pane == nil do return
	r := e.active_pane.pane.rect
	_move_to_cell(e, r, clamp(row, r.row - 1, r.row + r.rows), clamp(col, r.col, r.col + max(r.cols - 1, 0)))
}

@(private)
_move_to_cell :: proc(e: ^Editor, rect: Rect, row, col: int) {
	d := e.current
	f := flow(e, d)
	top := layout.row_start(f, min(d.view.top, rope.length(d.text)))
	start := layout.rows_from(f, top, row - rect.row)
	column := max(col - rect.col - _gutter_width_for(e, d, rect.cols), 0)
	if f.no_wrap {
		move(d, layout.at_column(f, rope.line_of(d.text, start), column + d.view.left_col))
		return
	}

	move(d, layout.at_row_column(f, start, column))
}

@(private)
_leaf_at :: proc(node: ^Split_Node, row, col: int) -> ^Split_Node {
	if node == nil do return nil
	r := node.rect
	if row < r.row || row >= r.row + r.rows || col < r.col || col >= r.col + r.cols do return nil
	if node.is_leaf do return node
	if found := _leaf_at(node.first, row, col); found != nil do return found
	return _leaf_at(node.second, row, col)
}

// close_pane closes the active pane unless it is the last one.
close_pane :: proc(e: ^Editor) -> bool {
	if pane_count(e) <= 1 || e.active_pane == nil do return false
	parent := _find_parent(e.root_pane, e.active_pane)
	if parent == nil do return false
	old_active := e.active_pane
	old_doc := e.current
	sibling := parent.second if parent.first == old_active else parent.first
	parent^ = sibling^
	free(old_active)
	free(sibling)

	next_leaf := _first_leaf(parent)
	e.active_pane = next_leaf
	new_doc := next_leaf.pane.document
	if new_doc != old_doc {
		e.previous = old_doc
		e.current = new_doc
		buffer.group_end(&new_doc.buffer)
	}
	new_doc.view = next_leaf.pane.view
	_layout_panes(e)
	return true
}

// only_pane closes every pane except the active one.
only_pane :: proc(e: ^Editor) {
	if pane_count(e) <= 1 || e.active_pane == nil do return
	_sync_active_to_pane(e)
	kept := e.active_pane.pane
	_free_split_tree(e.root_pane)
	node := new(Split_Node)
	node.is_leaf = true
	node.pane = kept
	e.root_pane = node
	e.active_pane = node
	e.current = kept.document
	e.current.view = kept.view
	_layout_panes(e)
}

pane_count :: proc(e: ^Editor) -> int {
	return _count_leaves(e.root_pane)
}

// resize_pane adjusts the nearest ancestor split on axis by delta cells
// (positive grows the active pane, negative shrinks it).
resize_pane :: proc(e: ^Editor, axis: Split_Axis, delta: int) {
	if e.active_pane == nil || delta == 0 do return
	_layout_panes(e)
	child := e.active_pane
	for {
		parent := _find_parent(e.root_pane, child)
		if parent == nil do return
		if parent.axis == axis {
			total := parent.rect.cols if axis == .Vertical else parent.rect.rows
			avail := total - (1 if total >= 3 else 0)
			if avail < 2 do return
			signed := delta if parent.first == child else -delta
			parent.ratio = clamp(parent.ratio + f32(signed) / f32(avail), 0.1, 0.9)
			_layout_panes(e)
			return
		}
		child = parent
	}
}

// equalize_panes resets every split ratio to 0.5.
equalize_panes :: proc(e: ^Editor) {
	if e.root_pane == nil do return
	_equalize_node(e.root_pane)
	_layout_panes(e)
}

@(private)
_equalize_node :: proc(node: ^Split_Node) {
	if node == nil || node.is_leaf do return
	node.ratio = 0.5
	_equalize_node(node.first)
	_equalize_node(node.second)
}

@(private)
_init_panes :: proc(e: ^Editor, d: ^Document) {
	e.next_pane_id = 1
	node := new(Split_Node)
	node.is_leaf = true
	node.pane = {id = e.next_pane_id, document = d, view = d.view}
	e.next_pane_id += 1
	e.root_pane = node
	e.active_pane = node
	e.current = d
	_layout_panes(e)
}

@(private)
_free_split_tree :: proc(node: ^Split_Node) {
	if node == nil do return
	if !node.is_leaf {
		_free_split_tree(node.first)
		_free_split_tree(node.second)
	}
	free(node)
}

@(private)
_sync_active_to_pane :: proc(e: ^Editor) {
	if e.active_pane != nil && e.active_pane.pane.document != nil {
		e.active_pane.pane.view = e.active_pane.pane.document.view
	}
}

@(private)
_activate_pane :: proc(e: ^Editor, target: ^Split_Node) {
	if target == nil || target == e.active_pane do return
	_sync_active_to_pane(e)
	old_doc := e.current
	e.active_pane = target
	new_doc := target.pane.document
	if new_doc != old_doc {
		e.previous = old_doc
		e.current = new_doc
		buffer.group_end(&new_doc.buffer)
	}
	new_doc.view = target.pane.view
}

@(private)
_count_leaves :: proc(node: ^Split_Node) -> int {
	if node == nil do return 0
	if node.is_leaf do return 1
	return _count_leaves(node.first) + _count_leaves(node.second)
}

@(private)
_first_leaf :: proc(node: ^Split_Node) -> ^Split_Node {
	n := node
	for n != nil && !n.is_leaf do n = n.first
	return n
}

@(private)
_find_parent :: proc(node, target: ^Split_Node) -> ^Split_Node {
	if node == nil || node.is_leaf do return nil
	if node.first == target || node.second == target do return node
	if p := _find_parent(node.first, target); p != nil do return p
	return _find_parent(node.second, target)
}

@(private)
_layout_panes :: proc(e: ^Editor) {
	if e.root_pane == nil do return
	rows := max(e.display.rows - FOOTER, 1)
	cols := max(e.display.columns, 1)
	_layout_node(e.root_pane, {0, 0, rows, cols})
}

@(private)
_layout_node :: proc(node: ^Split_Node, rect: Rect) {
	node.rect = rect
	if node.is_leaf {
		node.pane.rect = rect
		return
	}
	r1, r2 := _split_rects(rect, node.axis == .Vertical, node.ratio)
	_layout_node(node.first, r1)
	_layout_node(node.second, r2)
}

@(private)
_split_rects :: proc(rect: Rect, vertical: bool, ratio: f32) -> (r1, r2: Rect) {
	total := rect.cols if vertical else rect.rows
	sep := 1 if total >= 3 else 0
	avail := max(total - sep, 0)
	part1 := max(int(f32(avail) * ratio), 1) if avail >= 2 else avail
	part2 := max(avail - part1, 0)
	if vertical do return {rect.row, rect.col, rect.rows, part1}, {rect.row, rect.col + part1 + sep, rect.rows, part2}
	return {rect.row, rect.col, part1, rect.cols}, {rect.row + part1 + sep, rect.col, part2, rect.cols}
}

@(private)
_replace_pane_document :: proc(node: ^Split_Node, old_doc, new_doc: ^Document) {
	if node == nil do return
	if node.is_leaf {
		if node.pane.document == old_doc {
			node.pane.document = new_doc
			node.pane.view = new_doc.view
		}
		return
	}
	_replace_pane_document(node.first, old_doc, new_doc)
	_replace_pane_document(node.second, old_doc, new_doc)
}

@(private)
_Neighbor_Search :: struct {
	cur:     Rect,
	cur_cx:  int,
	cur_cy:  int,
	dx, dy:  int,
	active:  ^Split_Node,
	best:    ^Split_Node,
	overlap: bool,
	primary: int,
	second:  int,
}

@(private)
_find_neighbor :: proc(root, active: ^Split_Node, cur: Rect, dx, dy: int) -> ^Split_Node {
	s := _Neighbor_Search{
		cur    = cur,
		cur_cx = cur.col * 2 + cur.cols,
		cur_cy = cur.row * 2 + cur.rows,
		dx     = dx,
		dy     = dy,
		active = active,
	}
	_visit_neighbor(root, &s)
	return s.best
}

@(private)
_visit_neighbor :: proc(node: ^Split_Node, s: ^_Neighbor_Search) {
	if node == nil do return
	if !node.is_leaf {
		_visit_neighbor(node.first, s)
		_visit_neighbor(node.second, s)
		return
	}
	if node == s.active do return
	r := node.pane.rect
	if r.rows <= 0 || r.cols <= 0 do return

	primary, second, ok := _neighbor_distance(s, r)
	if !ok do return
	overlap := max(r.row, s.cur.row) < min(r.row + r.rows, s.cur.row + s.cur.rows) if s.dx != 0 else max(r.col, s.cur.col) < min(r.col + r.cols, s.cur.col + s.cur.cols)
	better := s.best == nil ||
		(overlap && !s.overlap) ||
		(overlap == s.overlap && (primary < s.primary || (primary == s.primary && second < s.second)))
	if better {
		s.best = node
		s.overlap = overlap
		s.primary = primary
		s.second = second
	}
}

@(private)
_neighbor_distance :: proc(s: ^_Neighbor_Search, r: Rect) -> (primary, second: int, ok: bool) {
	horiz := s.dx != 0
	dir := s.dx if horiz else s.dy
	r_span := [2]int{r.col, r.cols} if horiz else [2]int{r.row, r.rows}
	c_span := [2]int{s.cur.col, s.cur.cols} if horiz else [2]int{s.cur.row, s.cur.rows}
	gap := c_span[0] - (r_span[0] + r_span[1]) if dir < 0 else r_span[0] - (c_span[0] + c_span[1])
	if gap < 0 do return 0, 0, false
	o_mid := r.row * 2 + r.rows if horiz else r.col * 2 + r.cols
	c_mid := s.cur_cy if horiz else s.cur_cx
	return gap, abs(o_mid - c_mid), true
}
