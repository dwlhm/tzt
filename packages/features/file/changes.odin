package file

// :changes, a buffer with what differs between the disk and the text here.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "tzt:diff"
import "tzt:editor"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

@(private)
CHANGES :: "changes://"

@(private)
SPAN_LAYER :: "changes"

@(private)
HEADER_LINES :: 1

@(private)
Compare_Job :: struct {
	e:         ^editor.Editor,
	path:      string,
	source:    editor.Source,
	text:      ^rope.Node, // of the document
	loaded:    editor.Loaded,
	status:    editor.Load_Status,
	same:      bool,
	break_differs: bool,
	out:       strings.Builder,
	rows:      []diff.Row,
	ticket:    u64,
	cancelled: bool,
}

// Changes is what a buffer of :changes keeps for Enter.
@(private)
Changes :: struct {
	path: string,
	rows: []diff.Row,
}

@(private)
_cmd_changes :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	d := e.current
	if d.path == "" || d.source.stamp == nil {
		editor.fail(e, "There is nothing on the disk to compare this with")
		return
	}
	job := new(Compare_Job)
	job.e, job.source = e, d.source
	job.path = strings.clone(d.path)
	job.text = rope.retain(d.text)
	rope.pool_init(&job.loaded.pool)
	job.ticket = editor.hold(e, &job.cancelled)
	editor.say(e, "Comparing with the disk (Esc cancels)")
	jobs.start(&e.jobs, job, _compare_work, _compare_done)
}

@(private)
_compare_work :: proc(data: rawptr) {
	job := (^Compare_Job)(data)
	job.status = job.source.load(job.path, &job.loaded)
	if job.status != .Loaded || job.loaded.absent do return

	pool := &job.loaded.pool
	old, new := job.loaded.text, job.text
	if job.source.margin != nil {
		old, new = _without_margin(pool, old, job.source.margin), _without_margin(pool, new, job.source.margin)
	}
	defer if job.source.margin != nil {
		rope.release(pool, old)
		rope.release(pool, new)
	}
	hunks := diff.compare(old, new)
	defer delete(hunks)
	job.same = len(hunks) == 0
	job.break_differs = diff.final_break_differs(old, new)
	if job.same do return
	job.out = strings.builder_make()
	fmt.sbprintf(&job.out, "# %s: - on the disk, + here  [Enter: go there]\n", filepath.base(job.path))
	job.rows = diff.unified(&job.out, old, new, hunks)
}

// _without_margin leaves out what the screen does not show either.
@(private)
_without_margin :: proc(pool: ^rope.Pool, text: ^rope.Node, margin: layout.Margin) -> ^rope.Node {
	raw := make([]u8, rope.length(text))
	defer delete(raw)
	rope.read(text, 0, raw)
	b: rope.Builder
	rope.builder_init(&b, pool)
	rest := string(raw)
	for line in strings.split_after_iterator(&rest, "\n") {
		bytes := transmute([]u8)line
		rope.builder_append(&b, bytes[margin(bytes):])
	}
	return rope.builder_finish(&b)
}

@(private)
_compare_done :: proc(data: rawptr) {
	job := (^Compare_Job)(data)
	e := job.e
	defer {
		rope.release(&e.pool, job.text)
		rope.release(&e.pool, job.loaded.text)
		if job.loaded.state != nil do job.source.forget(job.loaded.state)
		rope.pool_destroy(&job.loaded.pool)
		delete(job.loaded.message)
		delete(job.path)
		delete(job.rows)
		strings.builder_destroy(&job.out)
		free(job)
	}
	if !editor.unhold(e, job.ticket) do return
	name := filepath.base(job.path)
	switch {
	case job.status != .Loaded:
		editor.fail(e, "%s", job.loaded.message if job.loaded.message != "" else "It is no longer what it was")
		return
	case job.loaded.absent:
		editor.fail(e, "%s is not on the disk", name)
		return
	case job.same && job.break_differs:
		editor.say(e, "%s: only the line break at the end differs from the disk", name)
		return
	case job.same:
		editor.say(e, "%s: no differences from the disk", name)
		return
	}
	state := new_clone(Changes{strings.clone(job.path), job.rows})
	job.rows = nil
	source := editor.Source{forget = _forget_changes, follow = _follow_changes, parent = _parent_changes, dismissable = true}
	d := editor.new_scratch(e, fmt.tprintf("%s%s", CHANGES, job.path), source, state, job.out.buf[:], draft = editor.READOUT)
	if d == nil do return

	spans := make([dynamic]editor.Span, context.temp_allocator)
	for row in state.rows do #partial switch row.kind {
	case .Hunk:
		append(&spans, editor.Span{row.start, row.end, e.theme.function})
	case .Removed:
		append(&spans, editor.Span{row.start, row.end, e.theme.diag_error})
	case .Added:
		append(&spans, editor.Span{row.start, row.end, e.theme.string_lit})
	case .Note:
		append(&spans, editor.Span{row.start, row.end, e.theme.comment})
	}
	editor.set_spans(d, SPAN_LAYER, d.version, spans[:])
}

@(private)
_forget_changes :: proc(raw: rawptr) {
	state := (^Changes)(raw)
	delete(state.path)
	delete(state.rows)
	free(state)
}

@(private)
_follow_changes :: proc(raw: rawptr, _, _: string, line: int) -> editor.Follow_Target {
	state := (^Changes)(raw)
	row := line - HEADER_LINES
	if row < 0 || row >= len(state.rows) do return {path = state.path, line = -1}
	return {path = state.path, line = state.rows[row].line}
}

@(private)
_parent_changes :: proc(raw: rawptr, _: string) -> string {
	return (^Changes)(raw).path
}
