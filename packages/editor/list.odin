package editor

// Going through the places a list names, one by one. Any document whose source
// has `list` set is one; whoever made it needs to do nothing else. The last
// list is the one that had the focus last and is still open.

import "tzt:layout"
import "tzt:rope"

@(private)
NO_LIST :: "There is no list yet, such as that of :grep or :find"

// last_list returns the last list, nil if none is open.
last_list :: proc(e: ^Editor) -> ^Document {
	found: ^Document
	for d in e.documents do if d.source.list && d.listed > (found.listed if found != nil else 0) do found = d
	return found
}

// show_list brings the last list into view, with the cursor on the place that
// was gone to last.
show_list :: proc(e: ^Editor) -> bool {
	d := last_list(e)
	if d == nil {
		fail(e, NO_LIST)
		return false
	}
	show(e, d)
	return true
}

// step_list goes steps places further in the last list (negative: back), or as
// far as there are any, and opens that place in the view in focus. Lines that
// name nothing and hidden lines are passed over. In a list from which nothing
// was opened yet the place at the cursor is the first step. Every view of the
// list that is not in focus follows.
step_list :: proc(e: ^Editor, steps: int) -> bool {
	d := last_list(e)
	if d == nil {
		fail(e, NO_LIST)
		return false
	}
	f := flow(e, d)
	line := min(rope.line_of(d.text, d.view.cursor), layout.last_line(d.text))
	left, way := abs(steps), 1 if steps > 0 else -1
	stay := steps > 0 && !d.followed
	found := -1
	target: Follow_Target
	for left > 0 {
		if !stay {
			next := layout.lines_from(f, line, way)
			if next == line do break
			line = next
		}
		stay = false
		place := _target(d, line) or_continue
		target, found = place, line
		left -= 1
	}
	if found < 0 {
		fail(e, "No %s place in %s", "further" if way > 0 else "earlier", d.path)
		return false
	}
	start := layout.text_start(f, found)
	for view in _views(e, d) {
		view.cursor = start
		view.column_known = false
	}
	d.followed = true
	return _go_to(e, target)
}

// follow opens what the line under the cursor points at, if anything.
follow :: proc(e: ^Editor) -> bool {
	d := e.current
	target := _target(d, rope.line_of(d.text, d.view.cursor)) or_return
	d.followed = true
	return _go_to(e, target)
}

// FOLLOW_MAX is how much of a line can name something to open.
@(private)
FOLLOW_MAX :: 2048

// _target returns what line of d points at. It is valid until temporary memory
// is freed or the source changes it.
@(private)
_target :: proc(d: ^Document, line: int) -> (target: Follow_Target, ok: bool) {
	if d.source.follow == nil do return
	start := rope.line_start(d.text, line)
	buf := make([]u8, min(FOLLOW_MAX, rope.line_end(d.text, line) - start), context.temp_allocator)
	target = d.source.follow(d.source_state, d.path, string(rope.read(d.text, start, buf)), line)
	return target, target.document != nil || target.command != "" || target.path != ""
}

@(private)
_go_to :: proc(e: ^Editor, target: Follow_Target) -> bool {
	switch {
	case target.document != nil:
		for d in e.documents do if d == target.document {
			show(e, d)
			_go_to_line(e, d, target.line, target.column)
			return true
		}
		return false
	case target.command != "":
		return run(e, target.command, target.arguments)
	}
	open_at(e, target.path, target.line, target.column)
	return true
}

// _note_list remembers that the list in view is the last one.
@(private)
_note_list :: proc(e: ^Editor) {
	d := e.current
	if !d.source.list || d.listed != 0 && d.listed == e.lists_shown do return
	e.lists_shown += 1
	d.listed = e.lists_shown
}
