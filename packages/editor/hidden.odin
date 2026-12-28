package editor

// Lines a view does not show, for folding and filtering. A view has at most
// one set of them, which belongs to the feature that made it. Views copied
// from each other, as by a split, share a set until one of them changes it.

import "core:slice"
import "core:strings"
import "tzt:buffer"
import "tzt:layout"
import "tzt:rope"

Line_Range :: layout.Range

// Reveal says how much is shown when something puts the cursor on a hidden line.
Reveal :: enum {
	Range, // its whole range, as opening a fold does
	Line, // only the line, as fits a filter
}

@(private)
Hidden_Set :: struct {
	using lines: layout.Hidden,
	owner:       string, // owned
	note:        string, // owned
	reveal:      Reveal,
	counted:     bool, // the line above a range says how many lines it has
	used:        bool, // by a view, while sweeping
}

// set_hidden hides ranges (in order and apart, lines counted from 0) in the
// view in focus, in place of what is hidden there. They follow edits; a range
// that an edit touches is shown again. A cursor on a hidden line moves to the
// shown line above. It returns false and changes nothing when d is not in
// focus, version is not d.version, or no line would be left. note is for the
// status line, to tell the person that lines are missing and how to get them.
// counted: the line above each range says how many lines it has. What another
// owner hid comes back when this owner clears its lines.
set_hidden :: proc(e: ^Editor, d: ^Document, owner: string, version: u64, ranges: []Line_Range, reveal := Reveal.Range, note := "", counted := false) -> bool {
	if d == nil || d != e.current || version != d.version do return false
	if len(ranges) == 0 {
		clear_hidden(e, d, owner)
		return true
	}
	last := layout.last_line(d.text)
	count := 0
	for r in ranges do count += r.last - r.first + 1
	if ranges[0].first < 0 || ranges[len(ranges) - 1].last > last || count > last do return false

	column := layout.column(flow(e, d), d.view.cursor)
	set := new(Hidden_Set)
	set.owner, set.note, set.reveal, set.counted = strings.clone(owner), strings.clone(note), reveal, counted
	layout.hidden_set(&set.lines, ranges)
	append(&d.hidden_sets, set)
	if d.view.hidden != nil && d.view.hidden.owner != owner do d.view.under = d.view.hidden
	d.view.hidden = set
	_sweep_hidden(e, d)

	f := flow(e, d)
	line := min(rope.line_of(d.text, d.view.cursor), last)
	if !layout.is_shown(f, line) do move(d, layout.at_column(f, layout.near_line(f, line), column))
	return true
}

// clear_hidden shows what owner hid in the view in focus, if d is in it. ""
// stands for every owner.
clear_hidden :: proc(e: ^Editor, d: ^Document, owner := "") {
	if d == nil || d != e.current || d.view.hidden == nil do return
	view := &d.view
	if view.under != nil && (owner == "" || view.under.owner == owner) do view.under = nil
	if owner == "" || view.hidden.owner == owner do view.hidden, view.under = view.under, nil
	_sweep_hidden(e, d)
}

// FOLD is the owner of folds. The person opens and closes them, but features
// can close some, too.
FOLD :: "fold"

// fold_lines closes a fold over range in every view of d, besides the folds
// that are there. A view that has its cursor on these lines keeps them, and so
// does one where another owner hides lines or where range crosses a fold.
fold_lines :: proc(e: ^Editor, d: ^Document, range: Line_Range) {
	if range.first < 1 || range.last < range.first || range.last > layout.last_line(d.text) do return
	_align(d)
	views := _views(e, d)
	for set in d.hidden_sets do set.used = false // from here on: it has the range
	added: ^Hidden_Set
	next: for view in views {
		line := rope.line_of(d.text, min(view.cursor, rope.length(d.text)))
		if line >= range.first && line <= range.last do continue
		set := view.hidden
		if set == nil {
			if added == nil {
				added = new(Hidden_Set)
				added.owner, added.counted = strings.clone(FOLD), true
				layout.hidden_set(&added.lines, {range})
				added.used = true
				append(&d.hidden_sets, added)
			}
			view.hidden = added
			continue
		}
		if set.used || set.owner != FOLD do continue
		for other in views do if other.hidden == set {
			at := rope.line_of(d.text, min(other.cursor, rope.length(d.text)))
			if at >= range.first && at <= range.last do continue next
		}
		count := layout.hidden_len(&set.lines)
		ranges := make([dynamic]Line_Range, 0, count + 1, context.temp_allocator)
		placed := false
		for i in 0 ..< count {
			old := layout.hidden_range(&set.lines, i)
			if !placed && old.first > range.first {
				append(&ranges, range)
				placed = true
			}
			if old.first >= range.first && old.last <= range.last do continue // inside of it
			if old.first <= range.last && old.last >= range.first do continue next
			append(&ranges, old)
		}
		if !placed do append(&ranges, range)
		layout.hidden_set(&set.lines, ranges[:])
		set.used = true
	}
	if e.active_pane != nil && e.active_pane.pane.document == d do e.active_pane.pane.view = d.view
}

// hidden_owner returns who hid lines in view, "" when none are hidden. The
// string is valid until the next change of what is hidden.
hidden_owner :: proc(view: View) -> string {
	return view.hidden.owner if view.hidden != nil && layout.hidden_len(&view.hidden.lines) > 0 else ""
}

// hidden_note returns the note given with what is hidden in view, "" when
// nothing is. It is valid as long as hidden_owner's.
hidden_note :: proc(view: View) -> string {
	return view.hidden.note if hidden_owner(view) != "" else ""
}

// hidden_ranges returns the ranges hidden in the view of d in focus, as they
// are after every edit so far.
hidden_ranges :: proc(d: ^Document, allocator := context.temp_allocator) -> []Line_Range {
	_align(d)
	if d.view.hidden == nil do return nil
	h := &d.view.hidden.lines
	ranges := make([]Line_Range, layout.hidden_len(h), allocator)
	for &r, i in ranges do r = layout.hidden_range(h, i)
	return ranges
}

// reveal_line shows line in the view in focus if it is hidden: its range, or
// only the line, as set_hidden was told. It reports whether it was hidden.
reveal_line :: proc(e: ^Editor, line: int) -> bool {
	d := e.current
	_align(d)
	if d.view.hidden == nil do return false
	index, hidden := layout.hidden_find(&d.view.hidden.lines, line)
	if !hidden do return false
	_own_hidden(e, d)
	set := d.view.hidden
	range := layout.hidden_range(&set.lines, index)
	if set.reveal == .Line do range = {line, line}
	layout.hidden_show(&set.lines, range.first, range.last)
	return true
}

// reveal_cursor does that for the line of the cursor. It also happens after
// every key and every finished job, so a jump never ends out of sight.
reveal_cursor :: proc(e: ^Editor) -> bool {
	d := e.current
	if d.view.hidden == nil do return false
	return reveal_line(e, min(rope.line_of(d.text, d.view.cursor), layout.last_line(d.text)))
}

// _align takes what is attached to lines along with the changes since the
// last call. Everything that reads hidden lines or signs comes through here.
@(private)
_align :: proc(d: ^Document) {
	change, ok := buffer.take_change(&d.buffer)
	if !ok do return
	for set in d.hidden_sets {
		layout.hidden_change(&set.lines, change.first, change.old_end, change.new_end)
		// The lines that were shown are gone: show the others rather than none.
		if layout.hidden_count(&set.lines) > layout.last_line(d.text) do layout.hidden_set(&set.lines, nil)
	}
	_align_signs(d, change)
}

// _views returns every view of d: its own and those of the panes that show it
// without the focus.
@(private)
_views :: proc(e: ^Editor, d: ^Document) -> []^View {
	views := make([dynamic]^View, context.temp_allocator)
	append(&views, &d.view)
	_add_views(e.root_pane, e.active_pane, d, &views)
	return views[:]
}

@(private)
_add_views :: proc(node, active: ^Split_Node, d: ^Document, views: ^[dynamic]^View) {
	if node == nil do return
	if !node.is_leaf {
		_add_views(node.first, active, d, views)
		_add_views(node.second, active, d, views)
	} else if node.pane.document == d {
		// The pane in focus holds an older copy of d.view.
		if node == active do node.pane.view = d.view
		else do append(views, &node.pane.view)
	}
}

// _own_hidden gives the view in focus a set that no other view uses.
@(private)
_own_hidden :: proc(e: ^Editor, d: ^Document) {
	users := 0
	for view in _views(e, d) do if view.hidden == d.view.hidden || view.under == d.view.hidden do users += 1
	if users <= 1 do return
	old := d.view.hidden
	set := new_clone(old^)
	set.owner, set.note = strings.clone(old.owner), strings.clone(old.note)
	set.runs = slice.clone_to_dynamic(old.runs[:])
	append(&d.hidden_sets, set)
	d.view.hidden = set
	if e.active_pane.pane.document == d do e.active_pane.pane.view = d.view
}

// _sweep_hidden frees the sets that no view uses any more.
@(private)
_sweep_hidden :: proc(e: ^Editor, d: ^Document) {
	for set in d.hidden_sets do set.used = false
	for view in _views(e, d) {
		if view.hidden != nil do view.hidden.used = true
		if view.under != nil do view.under.used = true
	}
	for i := len(d.hidden_sets) - 1; i >= 0; i -= 1 do if !d.hidden_sets[i].used {
		_free_hidden(d.hidden_sets[i])
		unordered_remove(&d.hidden_sets, i)
	}
}

@(private)
_free_hidden :: proc(set: ^Hidden_Set) {
	layout.hidden_destroy(&set.lines)
	delete(set.owner)
	delete(set.note)
	free(set)
}
