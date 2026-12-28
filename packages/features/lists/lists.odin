package lists

// For every document made of lines to choose from, whoever made it: going
// through the last list (]q [q gb), and a filter that shows only the lines
// that match (gF). The filter hides the others and leaves the text alone.

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:jobs"
import "tzt:layout"
import "tzt:pattern"
import "tzt:rope"

// OWNER names the lines hidden here, and the timer.
@(private)
OWNER :: "filter"

// A list that is still growing is filtered again this often.
@(private)
AGAIN_MS :: 50

// Only so much of a longer line is matched.
@(private)
LINE_MAX :: 64 * 1024

@(private)
CLEARED_BY :: "gF Enter clears"

// Filter is the one in effect for a document.
@(private)
Filter :: struct {
	document: u64, // its id
	text:     string,
	stale:    bool, // lines came in from outside since
}

Lists :: struct {
	e:       ^editor.Editor,
	filters: [dynamic]Filter,
	job:     ^Job, // the newest one, nil when none runs
	// The view when a filter was asked for.
	asked:   u64, // the id of the document
	before:  string, // its filter
	cursor:  int,
	top:     int,
	kept:   bool, // the prompt ended with Enter
}

@(private)
Job :: struct {
	lists:      ^Lists, // nil once the feature is gone
	document:   u64,
	version:    u64,
	flow:       layout.Flow,
	text:       string, // of the filter
	last:       bool, // Enter: keys wait for it, and it says what it did
	again:      bool, // it was in effect before
	ticket:     u64,
	cancelled:  bool, // atomic
	ranges:     [dynamic]editor.Line_Range,
	shown, all: int, // lines
}

add :: proc(e: ^editor.Editor) -> ^Lists {
	l := new(Lists)
	l.e = e
	editor.add_commands(e, l, COMMANDS)
	editor.add_keys(e, editor.COMMAND_MODES[:], KEYS)
	editor.add_hook(e, {on_open = _opened, on_change = _changed, on_close = _closed, on_view = _viewed, data = l})
	return l
}

@(private)
COMMANDS :: editor.Commands {
	{"list: go back to the last list of results", _cmd_list},
	{"list-next: open the next place of the last list", _cmd_next},
	{"list-previous: open the place before in the last list", _cmd_previous},
	{"filter: show only the lines that match: filter <expression>, or nothing to show all", _cmd_filter},
}

@(private)
KEYS :: editor.Keys {
	{"gb", "list", "", "back to the last list of results", true},
	{"]q", "list-next", editor.COUNT, "next place of the last list", true},
	{"[q", "list-previous", editor.COUNT, "place before in the last list", true},
	{"gF", "filter", "", "show only the lines that match", false},
}

remove :: proc(l: ^Lists) {
	editor.cancel_timer(l.e, OWNER)
	if prompt := &l.e.prompt; prompt.active && prompt.data == l do prompt.on_close = nil // it would filter once more
	_cancel(l)
	for filter in l.filters do delete(filter.text)
	delete(l.filters)
	delete(l.before)
	free(l)
}

@(private)
_cmd_list :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	editor.show_list(e)
}

@(private)
_cmd_next :: proc(e: ^editor.Editor, _: rawptr, count: string, _: bool) {
	_step(e, count, 1)
}

@(private)
_cmd_previous :: proc(e: ^editor.Editor, _: rawptr, count: string, _: bool) {
	_step(e, count, -1)
}

@(private)
_step :: proc(e: ^editor.Editor, count: string, way: int) {
	steps := 1
	if text := strings.trim_space(count); text != "" {
		ok: bool
		steps, ok = strconv.parse_int(text, 10)
		if !ok || steps < 1 {
			editor.fail(e, "%s is not a number of places", text)
			return
		}
	}
	editor.step_list(e, steps * way)
}

@(private)
_cmd_filter :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	l := (^Lists)(data)
	delete(l.before)
	l.before = strings.clone(_filter_of(l, e.current))
	l.asked, l.cursor, l.top = e.current.id, e.current.view.cursor, e.current.view.top
	if text := strings.trim_space(arguments); text != "" {
		_apply(l, text, last = true)
		return
	}
	l.kept = false
	editor.ask(e, "filter: ", l, on_change = proc(_: ^editor.Editor, data: rawptr, text: string) {
		_apply((^Lists)(data), text, last = false)
	}, submit = proc(_: ^editor.Editor, data: rawptr, text: string) {
		l := (^Lists)(data)
		l.kept = true
		_apply(l, text, last = true)
	}, on_close = proc(_: ^editor.Editor, data: rawptr) {
		l := (^Lists)(data)
		if !l.kept do _go_back(l)
	})
}

// _go_back brings the view back as it was before the prompt.
@(private)
_go_back :: proc(l: ^Lists) {
	d := l.e.current
	if d.id != l.asked do return
	if l.job != nil || _filter_of(l, d) != l.before do _apply(l, l.before, last = false, again = true)
	editor.move(d, l.cursor)
	d.view.top = l.top
}

// _look_around scrolls so that there are lines on both sides of the cursor:
// other lines are shown now than those the view was scrolled for.
@(private)
_look_around :: proc(e: ^editor.Editor, d: ^editor.Document) {
	f := editor.flow(e, d)
	d.view.top = layout.rows_from(f, layout.cursor_row(f, d.view.cursor), -editor.text_rows(e) / 2)
}

// _find returns the filter of a document, nil if it has none. It is valid
// until filters change.
@(private)
_find :: proc(l: ^Lists, document: u64) -> ^Filter {
	for &filter in l.filters do if filter.document == document do return &filter
	return nil
}

@(private)
_filter_of :: proc(l: ^Lists, d: ^editor.Document) -> string {
	filter := _find(l, d.id)
	return filter.text if filter != nil else ""
}

@(private)
_drop :: proc(l: ^Lists, document: u64) {
	for filter, i in l.filters do if filter.document == document {
		delete(filter.text)
		unordered_remove(&l.filters, i)
		return
	}
}

@(private)
_cancel :: proc(l: ^Lists) {
	if l.job == nil do return
	sync.atomic_store(&l.job.cancelled, true)
	l.job.lists = nil
	l.job = nil
}

// _apply filters the document in focus, on a thread of its own because it may
// be long. "" shows every line again. again: the filter is not a new one, so
// the view need not scroll.
@(private)
_apply :: proc(l: ^Lists, text: string, last: bool, again := false) {
	e := l.e
	d := e.current
	_cancel(l)
	if text == "" {
		had := _find(l, d.id) != nil
		_drop(l, d.id)
		editor.clear_hidden(e, d, OWNER)
		if had && !again do _look_around(e, d)
		if last do editor.say(e, "All lines are shown" if had else "No filter")
		return
	}
	job := new(Job)
	job.lists, job.document, job.version = l, d.id, d.version
	job.flow = editor.flow(e, d)
	job.flow.hidden = nil // stays with this thread
	rope.retain(job.flow.text)
	job.text = strings.clone(text)
	job.last, job.again = last && !e.hold.active, again
	l.job = job
	if job.last do job.ticket = editor.hold(e, &job.cancelled)
	Owned :: struct {
		e:   ^editor.Editor,
		job: ^Job,
	}
	jobs.start(&e.jobs, new_clone(Owned{e, job}), proc(data: rawptr) {_match((^Owned)(data).job)}, proc(data: rawptr) {
		owned := (^Owned)(data)
		_matched(owned.e, owned.job)
		free(owned)
	})
}

@(private)
_match :: proc(job: ^Job) {
	expression, any_case := pattern.read(job.text)
	defer if compiled, ok := expression.?; ok do pattern.free_expression(compiled)
	text := job.flow.text
	job.all = layout.last_line(text) + 1
	for line in 0 ..< job.all {
		if sync.atomic_load(&job.cancelled) do return
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		start := layout.text_start(job.flow, line)
		size := min(rope.line_end(text, line) - start, LINE_MAX)
		content := string(rope.read(text, start, make([]u8, size, context.temp_allocator)))
		matches: bool
		if compiled, ok := expression.?; ok {
			walk := pattern.matches(compiled, content)
			_, matches = pattern.next_match(&walk)
		} else {
			matches = pattern.contains(content, job.text, any_case)
		}
		if matches {
			job.shown += 1
		} else if n := len(job.ranges); n > 0 && job.ranges[n - 1].last == line - 1 {
			job.ranges[n - 1].last = line
		} else {
			append(&job.ranges, editor.Line_Range{line, line})
		}
	}
}

@(private)
_matched :: proc(e: ^editor.Editor, job: ^Job) {
	defer {
		rope.release(&e.pool, job.flow.text)
		delete(job.text)
		delete(job.ranges)
		free(job)
	}
	wanted := !job.last || editor.unhold(e, job.ticket)
	l := job.lists
	if l == nil do return // a newer one took its place
	l.job = nil
	d := e.current
	if !wanted {
		_go_back(l)
		return
	}
	if d.id != job.document do return
	if d.version != job.version {
		// The list grew meanwhile, or the person edits it and is left alone.
		if job.last || !editor.modified(d) do _apply(l, job.text, job.last, job.again)
		else if filter := _find(l, d.id); filter != nil do filter.stale = true
		return
	}
	if job.shown == 0 {
		if !job.last do return
		editor.fail(e, "No line matches %s", job.text)
		_go_back(l)
		return
	}
	note := fmt.tprintf("[filter: %s, %s]", job.text, CLEARED_BY)
	editor.set_hidden(e, d, OWNER, job.version, job.ranges[:], .Line, note)
	if !job.again do _look_around(e, d)
	_drop(l, d.id)
	append(&l.filters, Filter{document = d.id, text = strings.clone(job.text)})
	if job.last do editor.say(e, "%d of %d lines match %s", job.shown, job.all, job.text)
}

// _opened: a document with a new text starts without a filter.
@(private)
_opened :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	l := (^Lists)(data)
	if _find(l, d.id) == nil do return
	_drop(l, d.id)
	editor.clear_hidden(e, d, OWNER)
}

@(private)
_closed :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	_drop((^Lists)(data), d.id)
}

// _changed looks for text that came from outside, such as more results. Lines
// the person edits stay in view whether they match or not.
@(private)
_changed :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	filter := _find((^Lists)(data), d.id)
	if filter != nil && !editor.modified(d) do filter.stale = true
}

// _viewed filters again what changed, once it is in focus.
@(private)
_viewed :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	l := (^Lists)(data)
	if d != e.current || _due(l) == nil || editor.timer_active(e, OWNER) do return
	editor.schedule_timer(e, OWNER, AGAIN_MS, _again, l)
}

// _due returns the filter to be applied again now, or nil. It is nil for as
// long as nothing could come of it, or the timer would run on and on.
@(private)
_due :: proc(l: ^Lists) -> ^Filter {
	e := l.e
	filter := _find(l, e.current.id)
	if filter == nil || !filter.stale do return nil
	if l.job != nil || e.prompt.active || editor.modified(e.current) do return nil
	return filter
}

@(private)
_again :: proc(e: ^editor.Editor, data: rawptr) {
	l := (^Lists)(data)
	filter := _due(l)
	if filter == nil do return
	filter.stale = false
	// Folds took its place; they are not to be undone.
	if owner := editor.hidden_owner(e.current.view); owner != "" && owner != OWNER do return
	_apply(l, strings.clone(filter.text, context.temp_allocator), last = false, again = true)
}
