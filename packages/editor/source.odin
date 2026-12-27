package editor

// Where a document's text comes from and goes to. load and save run on a
// thread of their own and must not touch the editor.

import "core:os"
import "core:path/filepath"
import "core:strings"
import "tzt:buffer"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

Follow_Target :: struct {
	path:     string,    // path to open, as the user would name it
	line:     int,       // 0-based line to move to, or -1 to leave the cursor alone
	document: ^Document, // non-nil: switch to this already-open document
}

Source :: struct {
	load:        proc(path: string, out: ^Loaded) -> Load_Status,
	save:        proc(s: ^Save) -> Save_Status,
	forget:      proc(state: rawptr), // frees what load and save put in state
	margin:      layout.Margin, // nil: the whole line is shown
	follow:      proc(state: rawptr, doc_path, line: string, line_number: int) -> Follow_Target, // where Enter goes, or path == ""
	parent:      proc(state: rawptr, doc_path: string) -> string, // where '-' goes, or "" for filepath.dir
	dismissable: bool, // bare Esc in Normal mode closes and returns to the previous buffer
}

Load_Status :: enum {
	Not_Mine, // the next source is asked
	Loaded,
	Failed,
}

Loaded :: struct {
	pool:    rope.Pool, // for building text
	text:    ^rope.Node,
	state:   rawptr,
	message: string, // allocated; may be ""
}

Save_Status :: enum {
	Saved,
	Needs_Consent, // plan says what would happen
	Failed,
}

Save :: struct {
	path:    string,
	text:    ^rope.Node,
	state:   rawptr, // nil: this path was never loaded; replaced by save
	force:   bool,
	agreed:  string, // the plan the person said yes to
	pool:    rope.Pool, // for building fresh
	fresh:   ^rope.Node, // the text as it is now outside, when renewed
	renewed: bool,
	plan:    string, // allocated
	message: string, // allocated
}

@(private)
Open_Job :: struct {
	e:         ^Editor,
	path:      string,
	sources:   []Source,
	source:    Source,
	target:    ^Document, // reload into this one
	status:    Load_Status,
	loaded:    Loaded,
	ticket:    u64,
	cancelled: bool,
	line:      int, // 0-based line to move to, or -1
}

@(private)
Save_Job :: struct {
	e:         ^Editor,
	document:  ^Document,
	using save: Save,
	source:    Source,
	status:    Save_Status,
	version:   u64,
	content:   u64,
}

// open shows the document at path, loading it if needed. "" is refused.
open :: proc(e: ^Editor, path: string) {
	open_at(e, path, -1)
}

// open_at opens path and moves the cursor to line (0-based, clamped) once the
// document is shown. line < 0 leaves the cursor alone.
open_at :: proc(e: ^Editor, path: string, line: int) {
	if path == "" {
		fail(e, "No file name")
		return
	}
	full, ok := _absolute(path)
	if !ok {
		fail(e, "%s: the working directory is gone", path)
		return
	}
	for d in e.documents do if d.path == full {
		delete(full)
		show(e, d)
		_go_to_line(e, d, line)
		return
	}
	_start_open(e, full, nil, line)
}

@(private)
_go_to_line :: proc(e: ^Editor, d: ^Document, line: int) {
	if line < 0 do return
	target := clamp(line, 0, layout.last_line(d.text))
	move(d, layout.text_start(flow(e, d), target))
}

// _absolute works for names that do not exist yet, and leaves links and URIs alone.
@(private)
_absolute :: proc(path: string, allocator := context.allocator) -> (full: string, ok: bool) {
	if strings.contains(path, "://") do return strings.clone(path, allocator), true
	base := ""
	if !filepath.is_abs(path) {
		directory, err := os.get_working_directory(context.temp_allocator)
		if err != nil do return "", false
		base = directory
	}
	joined, err := filepath.join({base, path}, allocator)
	return joined, err == nil
}

// reload replaces the text with what is outside; undo brings it back.
reload :: proc(e: ^Editor, force: bool) {
	d := e.current
	switch {
	case d.path == "":
		fail(e, "Nothing to reload: no file name yet")
	case d.source.load == nil:
		fail(e, "Nothing to reload")
	case d.saving:
		fail(e, "Still saving")
	case modified(d) && !force:
		fail(e, "Unsaved changes (:e! throws them away)")
	case:
		_start_open(e, strings.clone(d.path), d, -1)
	}
}

// FOLLOW_MAX is how much of a line can name something to open.
@(private)
FOLLOW_MAX :: 2048

// follow opens what the line under the cursor points at, if anything.
follow :: proc(e: ^Editor) -> bool {
	d := e.current
	if d.source.follow == nil do return false
	line := rope.line_of(d.text, d.view.cursor)
	start := rope.line_start(d.text, line)
	buf: [FOLLOW_MAX]u8 = ---
	size := min(len(buf), rope.line_end(d.text, line) - start)
	target := d.source.follow(d.source_state, d.path, string(rope.read(d.text, start, buf[:size])), line)
	if target.document != nil {
		for doc in e.documents do if doc == target.document {
			show(e, target.document)
			_go_to_line(e, target.document, target.line)
			return true
		}
		return false
	}
	if target.path == "" do return false
	open_at(e, target.path, target.line)
	return true
}

open_parent :: proc(e: ^Editor) {
	d := e.current
	if d.source.parent != nil {
		if target := d.source.parent(d.source_state, d.path); target != "" {
			open(e, target)
			return
		}
	}
	open(e, filepath.dir(d.path) if d.path != "" else ".")
}

// save writes the document in view, to path if it has no place yet.
save :: proc(e: ^Editor, path := "", force := false, quit := false) {
	d := e.current
	target, source, state := d.path, d.source, d.source_state
	if target == "" {
		if path == "" {
			fail(e, "No file name (:w name)")
			return
		}
		ok: bool
		target, ok = _absolute(path, context.temp_allocator)
		if !ok {
			fail(e, "%s: the working directory is gone", path)
			return
		}
		for other in e.documents do if other.path == target {
			fail(e, "%s is already open", path)
			return
		}
		source = e.sources[len(e.sources) - 1]
		state = nil
	} else if path != "" {
		ok: bool
		target, ok = _absolute(path)
		if !ok {
			fail(e, "%s: the working directory is gone", path)
			return
		}
		if target == d.path {
			delete(target)
			target = d.path
		} else {
			for other in e.documents do if other != d && other.path == target {
				delete(target)
				fail(e, "%s is already open", path)
				return
			}
			source = e.sources[len(e.sources) - 1]
			state = nil
		}
	}
	if source.save == nil {
		if path != "" && d.path != "" && target != d.path do delete(target)
		fail(e, "Cannot save this document")
		return
	}
	_start_save(e, d, source, target, "", force, state)
	if path != "" && d.path != "" && target != d.path do delete(target)
	d.then_quit = quit && d.saving
}

@(private)
_start_open :: proc(e: ^Editor, path: string, target: ^Document, line: int) {
	job := new(Open_Job)
	job.e, job.path, job.target, job.sources = e, path, target, e.sources[:]
	job.line = line
	rope.pool_init(&job.loaded.pool)
	job.ticket = hold(e, &job.cancelled)
	say(e, "Opening %s (Esc cancels)", path)
	jobs.start(&e.jobs, job, _open_work, _open_done)
}

@(private)
_open_work :: proc(data: rawptr) {
	job := (^Open_Job)(data)
	for source in job.sources {
		job.source = source
		job.status = source.load(job.path, &job.loaded)
		if job.status != .Not_Mine do return
	}
}

@(private)
_open_done :: proc(data: rawptr) {
	job := (^Open_Job)(data)
	e := job.e
	defer {
		rope.pool_destroy(&job.loaded.pool)
		delete(job.loaded.message)
		delete(job.path)
		free(job)
	}
	wanted := unhold(e, job.ticket)
	if !wanted || job.status != .Loaded {
		rope.release(&e.pool, job.loaded.text)
		if job.loaded.state != nil do job.source.forget(job.loaded.state)
		if wanted do fail(e, "%s", job.loaded.message if job.loaded.message != "" else "Nothing can open this")
		return
	}
	opened: ^Document
	if job.target != nil {
		_renew(e, job.target, job.loaded.text)
		job.target.source.forget(job.target.source_state)
		job.target.source_state = job.loaded.state
		rope.release(&e.pool, job.loaded.text)
		_go_to_line(e, job.target, job.line)
		opened = job.target
	} else {
		opened = _new_document(e, job.path, job.source, job.loaded.state, job.loaded.text)
		show(e, opened)
		_go_to_line(e, opened, job.line)
	}
	say(e, "%s", job.loaded.message)
	_fire_open(e, opened)
}

// _renew makes text (borrowed) the document's saved content.
@(private)
_renew :: proc(e: ^Editor, d: ^Document, text: ^rope.Node) {
	line := rope.line_of(d.text, d.view.cursor)
	buffer.group_end(&d.buffer)
	err := buffer.apply(&d.buffer, d.version, {{0, rope.length(d.text), text}})
	assert(err == .None)
	d.saved = d.state
	move(d, layout.text_start(flow(e, d), min(line, layout.last_line(d.text))))
}

@(private)
_start_save :: proc(e: ^Editor, d: ^Document, source: Source, path, agreed: string, force: bool, state: rawptr) {
	if d.saving {
		fail(e, "Still saving")
		return
	}
	job := new(Save_Job)
	job.e, job.document, job.source = e, d, source
	job.path = strings.clone(path)
	job.agreed = strings.clone(agreed)
	job.text = rope.retain(d.text)
	job.state, job.force = state, force
	job.version, job.content = d.version, d.state
	rope.pool_init(&job.pool)
	d.saving = true
	say(e, "Saving %s", path)
	jobs.start(&e.jobs, job, _save_work, _save_done)
}

@(private)
_save_work :: proc(data: rawptr) {
	job := (^Save_Job)(data)
	job.status = job.source.save(&job.save)
}

@(private)
_save_done :: proc(data: rawptr) {
	job := (^Save_Job)(data)
	e, d := job.e, job.document
	defer {
		rope.release(&e.pool, job.text)
		rope.release(&e.pool, job.fresh)
		rope.pool_destroy(&job.pool)
		delete(job.path)
		delete(job.agreed)
		delete(job.plan)
		delete(job.message)
		free(job)
	}
	d.saving = false
	then_quit := d.then_quit
	d.then_quit = false
	save_as := d.path != "" && job.path != d.path
	if d.path == "" && job.status == .Saved {
		delete(d.path)
		d.path = strings.clone(job.path)
		d.source = job.source
		d.source_state = job.state
	} else if save_as {
		#partial switch job.status {
		case .Saved:
			if d.source.forget != nil && d.source_state != nil do d.source.forget(d.source_state)
			delete(d.path)
			d.path = strings.clone(job.path)
			d.source = job.source
			d.source_state = job.state
		case .Failed:
			if job.state != nil && job.source.forget != nil do job.source.forget(job.state)
		case .Needs_Consent:
			// keep original document state; the consent will re-run with the original source
			if job.state != nil && job.source.forget != nil do job.source.forget(job.state)
		}
	} else if d.path != "" {
		if job.state != d.source_state {
			if job.status == .Saved {
				if d.source.forget != nil && d.source_state != nil do d.source.forget(d.source_state)
				d.source_state = job.state
			} else if job.state != nil && job.source.forget != nil {
				job.source.forget(job.state)
			}
		}
	}
	switch job.status {
	case .Failed:
		if d.path == "" && job.state != nil && job.source.forget != nil do job.source.forget(job.state)
		fail(e, "%s", job.message)
	case .Needs_Consent:
		_ask_consent(e, d, job.plan, then_quit)
	case .Saved:
		d.saved = job.content
		if job.renewed && d.version == job.version do _renew(e, d, job.fresh)
		say(e, "%s", job.message)
		_fire_save(e, d)
		if then_quit do quit(e, false)
	}
}

// quit ends the editor unless something would be lost. While a document is
// being saved it waits for that; forcing twice leaves even then.
quit :: proc(e: ^Editor, force: bool) {
	for d in e.documents do if d.saving && !(force && d.then_quit) {
		d.then_quit = true
		say(e, "Quitting once %s is saved", d.path if d.path != "" else "the new document")
		return
	}
	if !force do for d in e.documents {
		if modified(d) {
			show(e, d)
			fail(e, "Unsaved changes in %s (:q! throws them away)", d.path if d.path != "" else "a new document")
			return
		}
	}
	e.quit = true
}
