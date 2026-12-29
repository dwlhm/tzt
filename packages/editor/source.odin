package editor

// Where a document's text comes from and goes to. load and save run on a
// thread of their own and must not touch the editor.

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "tzt:buffer"
import "tzt:glyph"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

Follow_Target :: struct {
	path:     string,    // path to open, as the user would name it
	line:     int,       // 0-based line to move to, or -1 to leave the cursor alone
	column:   Maybe(int), // byte in that line; nil: the line is all that is known, so its start
	document: ^Document, // non-nil: switch to this already-open document
	command, arguments: string, // command not "": run it instead of opening something
}

Source :: struct {
	load:        proc(path: string, out: ^Loaded) -> Load_Status,
	save:        proc(s: ^Save) -> Save_Status,
	forget:      proc(state: rawptr), // frees what load and save put in state
	margin:      layout.Margin, // nil: the whole line is shown
	follow:      proc(state: rawptr, doc_path, line: string, line_number: int) -> Follow_Target, // where Enter goes, or path == ""
	parent:      proc(state: rawptr, doc_path: string) -> string, // where '-' goes, or "" for filepath.dir
	dismissable: bool, // bare Esc in Normal mode closes and returns to the previous buffer
	list:        bool, // its lines are places to go through one by one, each found with follow
	stop:        proc(state: rawptr) -> bool, // for bare Esc: ends what still fills the document; false: nothing does
	// Names what was outside when state was made: another number once that is
	// changed, 0 when there was nothing. nil: the source cannot tell.
	stamp:       proc(state: rawptr) -> u64,
	// Copies of state what the next load of the same document needs; it becomes
	// Loaded.before. nil: nothing.
	carry:       proc(state: rawptr) -> rawptr,
	// The lines that a fold at line hides, for a text whose blocks only the
	// source knows. nil: they are found in the text.
	block:       proc(state: rawptr, text: ^rope.Node, line: int) -> (range: Line_Range, ok: bool),
	// Where typing starts when it is asked for at cursor, which is in the Draft
	// that starts at draft. nil: at cursor.
	entry:       proc(state: rawptr, text: ^rope.Node, draft, cursor: int) -> int,
	// What the text from start to cursor can become, in temporary memory. nil,
	// or no offers: it is completed as any text.
	offers:      proc(state: rawptr, text: ^rope.Node, draft, cursor: int) -> (start: int, offers: []Offer),
}

Offer :: struct {
	text: string,
	note: string, // shown beside it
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
	draft:   int, // READOUT: nobody can edit it
	message: string, // allocated; may be ""
	absent:  bool, // there is nothing at the path yet
	before:  rawptr, // from carry; a load that keeps it sets this to nil, else it goes to forget
	again:   bool, // a document has a text already and nobody waits: rather fail than return half of a new one
}

Save_Status :: enum {
	Saved,
	Needs_Consent, // plan says what would happen
	Failed,
}

Save :: struct {
	path:    string,
	text:    ^rope.Node,
	draft:   int, // where in text the Draft starts; save sets that of fresh
	state:   rawptr, // nil: this path was never loaded; replaced by save
	force:   bool,
	agreed:  string, // the plan the person said yes to
	unsaved: []string, // paths of the other documents that have unsaved changes
	pool:    rope.Pool, // for building fresh
	fresh:   ^rope.Node, // the text as it is now outside, when renewed
	renewed: bool,
	plan:    string, // allocated
	message: string, // allocated
	written: [dynamic]string, // what is not at path but was changed; see note_written
}

// note_written tells on_write that this save writes, makes, moves or removes
// what is at path, which must be absolute. A directory stands for all in it.
// For a save that changes more than the document's own file.
note_written :: proc(s: ^Save, path: string) {
	append(&s.written, strings.clone(path))
}

@(private)
Open_Job :: struct {
	e:         ^Editor,
	path:      string,
	sources:   []Source,
	source:    Source,
	target:    u64, // the id of the document to reload into, or 0
	before:    rawptr, // what carry made of its state
	carrier:   Source, // whose state that is
	data:      rawptr,
	loaded_by: Load_Done, // not nil: load_document wants it
	status:    Load_Status,
	loaded:    Loaded,
	ticket:    u64,
	cancelled: bool,
	line:      int, // 0-based line to move to, or -1
	column:    Maybe(int),
}

@(private)
Save_Job :: struct {
	e:         ^Editor,
	document:  ^Document, // cannot be closed while it is saving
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
// document is shown. line < 0 leaves the cursor alone. column is that of
// Follow_Target.
open_at :: proc(e: ^Editor, path: string, line: int, column: Maybe(int) = nil) {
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
		_go_to_line(e, d, line, column)
		return
	}
	_start_open(e, full, nil, line, column)
}

// _go_to_line ends up as near as there is text: the document may be another
// than the one line and column are from.
@(private)
_go_to_line :: proc(e: ^Editor, d: ^Document, line: int, column: Maybe(int)) {
	if line < 0 do return
	target := clamp(line, 0, layout.last_line(d.text))
	at := layout.text_start(flow(e, d), target)
	if c, known := column.?; known {
		start, end := rope.line_start(d.text, target), rope.line_end(d.text, target)
		at = max(at, glyph.floor(d.text, start + clamp(c, 0, end - start)))
	}
	move(d, at)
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
		_start_open(e, strings.clone(d.path), d, -1, nil)
	}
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
	if target == d.path && d.draft == READOUT {
		fail(e, "This is read-only%s: there is no Draft to save", " while it is written" if d.growing else "")
		return
	}
	_start_save(e, d, source, target, "", force, state)
	if path != "" && d.path != "" && target != d.path do delete(target)
	d.then_quit = quit && d.saving
}

@(private)
_start_open :: proc(e: ^Editor, path: string, target: ^Document, line: int, column: Maybe(int)) {
	job := new(Open_Job)
	job.e, job.path, job.sources = e, path, e.sources[:]
	job.line, job.column = line, column
	rope.pool_init(&job.loaded.pool)
	if target != nil {
		job.target = target.id
		if target.source.carry != nil do job.before, job.carrier = target.source.carry(target.source_state), target.source
	}
	job.ticket = hold(e, &job.cancelled)
	say(e, "Opening %s (Esc cancels)", path)
	jobs.start(&e.jobs, job, _open_work, _open_done)
}

// Load is how load_document ended.
Load :: enum {
	Loaded, // the document is open now
	Open, // it was already, maybe only since the load began
	Missing, // there is nothing at the path
	Failed, // message tells why
}

// Load_Done is told the end of load_document. d is nil unless it is open;
// message is valid during the call and may be "".
Load_Done :: proc(e: ^Editor, data: rawptr, d: ^Document, result: Load, message: string)

// load_document opens path, which must be absolute, in the background: it is
// not shown, nothing waits and nothing is said. done is called exactly once,
// before the return when the document is open already; data must live until
// then.
load_document :: proc(e: ^Editor, path: string, data: rawptr, done: Load_Done) {
	assert(done != nil, "editor: nobody wants the document")
	if d := find_document(e, path); d != nil {
		done(e, data, d, .Open, "")
		return
	}
	job := new(Open_Job)
	job^ = {e = e, path = strings.clone(path), sources = e.sources[:], data = data, loaded_by = done}
	rope.pool_init(&job.loaded.pool)
	jobs.start(&e.jobs, job, _open_work, _load_done)
}

// find_document returns the open document with exactly this path, or nil.
find_document :: proc(e: ^Editor, path: string) -> ^Document {
	if path == "" do return nil
	for d in e.documents do if d.path == path do return d
	return nil
}

// document_of_id returns the document with this id, or nil once it is closed.
document_of_id :: proc(e: ^Editor, id: u64) -> ^Document {
	for d in e.documents do if d.id == id do return d
	return nil
}

@(private)
_open_work :: proc(data: rawptr) {
	job := (^Open_Job)(data)
	for source in job.sources {
		job.source = source
		own := job.before != nil && source.load == job.carrier.load
		if own do job.loaded.before = job.before
		job.status = source.load(job.path, &job.loaded)
		if own do job.before, job.loaded.before = job.loaded.before, nil
		if job.status != .Not_Mine do return
	}
}

// _free_open frees the job with everything nobody took from it.
@(private)
_free_open :: proc(job: ^Open_Job) {
	rope.release(&job.e.pool, job.loaded.text)
	if job.loaded.state != nil && job.source.forget != nil do job.source.forget(job.loaded.state)
	if job.before != nil do job.carrier.forget(job.before)
	rope.pool_destroy(&job.loaded.pool)
	delete(job.loaded.message)
	delete(job.path)
	free(job)
}

@(private)
_load_done :: proc(data: rawptr) {
	job := (^Open_Job)(data)
	e := job.e
	d := find_document(e, job.path) // it may have been opened meanwhile
	result := Load.Open
	message := ""
	if d == nil do switch {
	case job.status != .Loaded:
		result = .Failed
		message = job.loaded.message if job.loaded.message != "" else "Nothing can open this"
	case job.loaded.absent:
		result = .Missing
	case:
		d = _new_document(e, job.path, job.source, job.loaded.state, job.loaded.text, job.loaded.draft)
		job.loaded.state, job.loaded.text = nil, nil
		_fire_open(e, d)
		result = .Loaded
	}
	job.loaded_by(e, job.data, d, result, message)
	_free_open(job)
}

@(private)
_open_done :: proc(data: rawptr) {
	job := (^Open_Job)(data)
	e := job.e
	defer _free_open(job)
	wanted := unhold(e, job.ticket)
	if !wanted || job.status != .Loaded {
		if wanted do fail(e, "%s", job.loaded.message if job.loaded.message != "" else "Nothing can open this")
		return
	}
	opened: ^Document
	if job.target != 0 {
		d := document_of_id(e, job.target)
		if d == nil {
			fail(e, "%s was closed while it was loaded", job.path)
			return
		}
		buffer.keep_redo(&d.buffer)
		d.draft = job.loaded.draft
		_renew(e, d, job.loaded.text)
		if d.source.forget != nil do d.source.forget(d.source_state)
		d.source, d.source_state = job.source, job.loaded.state
		job.loaded.state = nil
		_go_to_line(e, d, job.line, job.column)
		opened = d
	} else if d := find_document(e, job.path); d != nil {
		// load_document was faster.
		show(e, d)
		_go_to_line(e, d, job.line, job.column)
		return
	} else {
		opened = _new_document(e, job.path, job.source, job.loaded.state, job.loaded.text, job.loaded.draft)
		job.loaded.state, job.loaded.text = nil, nil
		show(e, opened)
		_go_to_line(e, opened, job.line, job.column)
	}
	say(e, "%s", job.loaded.message)
	_fire_open(e, opened)
}

// _renew makes text (borrowed) the document's saved content.
@(private)
_renew :: proc(e: ^Editor, d: ^Document, text: ^rope.Node) {
	_renew_part(e, d, {0, rope.length(d.text), text})
	move(d, layout.text_start(flow(e, d), rope.line_of(d.text, d.view.cursor)))
}

// _renew_part makes the text with edit in it the document's saved content.
// Every view of it stays on its lines.
@(private)
_renew_part :: proc(e: ^Editor, d: ^Document, edit: buffer.Edit) {
	Place :: struct {
		line, column: int, // of the cursor
		top, offset:  int, // the line of the first row, and where in it the row starts
	}
	views := _views(e, d)
	places := make([]Place, len(views), context.temp_allocator)
	size := rope.length(d.text)
	for view, i in views {
		f := _flow_for(e, d, view, 1)
		cursor, top := min(view.cursor, size), min(view.top, size)
		places[i] = {rope.line_of(d.text, cursor), layout.column(f, cursor), rope.line_of(d.text, top), 0}
		places[i].offset = top - layout.text_start(f, places[i].top)
	}

	typing := d.group != .None
	buffer.group_end(&d.buffer)
	err := buffer.apply(&d.buffer, d.version, {edit})
	assert(err == .None)
	if d.draft != 0 do set_draft(d, d.draft)
	if typing do buffer.group_begin(&d.buffer)
	d.saved = d.state

	last := layout.last_line(d.text)
	for view, i in views {
		f := _flow_for(e, d, view, 1)
		place := places[i]
		view.cursor = layout.at_column(f, min(place.line, last), place.column)
		view.column_known = false
		view.selection = {}
		top := min(place.top, last)
		view.top = clamp(layout.text_start(f, top) + place.offset, 0, rope.line_end(d.text, top))
	}
}

// Reload is how reload_document ended.
Reload :: enum {
	Reloaded, // the document has the text from outside
	Unchanged, // it had that text already
	Edited, // dropped: it has unsaved changes, or was changed while loading
	Saved, // dropped: it is being saved, or was while loading
	Closed, // dropped: there is no such document any more
	Superseded, // dropped: reload_document was called for it again
	Moved_On, // dropped: what is outside has another stamp than the one asked for
	Missing, // there is nothing at its path; the text stays
	Failed, // message tells why; the text stays
}

@(private)
Reload_Job :: struct {
	e:              ^Editor,
	document:       u64,
	version, saves: u64,
	ticket:         u64,
	path:           string,
	source:         Source,
	status:         Load_Status,
	loaded:         Loaded,
	text:           ^rope.Node, // what the loaded text is compared with
	saved:          u64,
	stamp:          u64, // 0: any
	check:          bool, // only compare
	before:         rawptr, // what carry made of the state
	// Where the texts differ: [start, end) of text became [start, new_end).
	start:          int,
	end, new_end:   int,
	data:           rawptr,
	done:           Reload_Done,
}

// Reload_Done is told the end of a reload. d is nil after .Closed; message is
// valid during the call and may be "".
Reload_Done :: proc(e: ^Editor, data: rawptr, d: ^Document, result: Reload, message: string)

// reload_document replaces the text of any document with what is outside, in
// the background: nothing waits, the focus stays, and so do the line of the
// cursor and the scroll position in every pane. Undo brings the old text back,
// and after it what redo would have.
// With force unsaved changes are replaced too, but never what is typed while
// loading. done is called exactly once, before the return when d cannot be
// reloaded now; data must live until then. It shows no messages itself.
// With stamp, for a source that has them, only that very content is taken.
reload_document :: proc(e: ^Editor, d: ^Document, data: rawptr, done: Reload_Done, force := false, stamp: u64 = 0) {
	_start_reload(e, d, d.text, force || !modified(d), false, stamp, data, done)
}

// check_document asks whether what is outside is still the text that d had
// when it was last loaded or saved, whatever was typed since. The text of d
// stays in any case. .Unchanged: it is the same, and d.source_state is of what
// is there now, unless the source has carry: what was typed is about the older
// state then. .Edited: it is another one. The rest is as in reload_document.
check_document :: proc(e: ^Editor, d: ^Document, data: rawptr, done: Reload_Done, stamp: u64 = 0) {
	text, known := buffer.text_of(&d.buffer, d.saved)
	_start_reload(e, d, text, known, true, stamp, data, done)
}

// _start_reload loads what is outside to compare it with text (borrowed). When
// that may not be, because of what was typed, the answer is .Edited.
@(private)
_start_reload :: proc(e: ^Editor, d: ^Document, text: ^rope.Node, may: bool, check: bool, stamp: u64, data: rawptr, done: Reload_Done) {
	switch {
	case d.path == "" || d.source.load == nil:
		done(e, data, d, .Failed, "Nothing to load")
		return
	case d.saving:
		done(e, data, d, .Saved, "")
		return
	case !may:
		done(e, data, d, .Edited, "")
		return
	}
	assert(stamp == 0 || d.source.stamp != nil, "editor: this source has no stamps")
	d.reload += 1
	job := new(Reload_Job)
	job^ = {
		e        = e,
		document = d.id,
		version  = d.version,
		saves    = d.saves,
		ticket   = d.reload,
		path     = strings.clone(d.path),
		source   = d.source,
		text     = rope.retain(text),
		saved    = d.saved,
		stamp    = stamp,
		check    = check,
		data     = data,
		done     = done,
	}
	rope.pool_init(&job.loaded.pool)
	if d.source.carry != nil do job.before = d.source.carry(d.source_state)
	jobs.start(&e.jobs, job, _reload_work, _reload_done)
}

@(private)
_reload_work :: proc(data: rawptr) {
	job := (^Reload_Job)(data)
	job.loaded.before, job.loaded.again = job.before, true
	job.status = job.source.load(job.path, &job.loaded)
	job.before = job.loaded.before
	if job.status == .Loaded do job.start, job.end, job.new_end = _difference(job.text, job.loaded.text)
}

@(private)
_reload_done :: proc(data: rawptr) {
	job := (^Reload_Job)(data)
	e := job.e
	d := document_of_id(e, job.document)
	result := Reload.Reloaded
	switch {
	case d == nil:
		result = .Closed
	case d.reload != job.ticket || job.check && d.saved != job.saved:
		result = .Superseded
	case d.saving || d.saves != job.saves:
		result = .Saved
	case d.version != job.version && !job.check:
		result = .Edited
	case job.status != .Loaded:
		result = .Failed
	case job.loaded.absent:
		result = .Missing
	case job.stamp != 0 && job.source.stamp(job.loaded.state) != job.stamp:
		result = .Moved_On
	case job.start == job.end && job.start == job.new_end:
		result = .Unchanged
	case job.check:
		result = .Edited
	}
	state := job.loaded.state
	if !job.check && result == .Unchanged && d.draft != job.loaded.draft {
		if job.loaded.draft != 0 do set_draft(d, job.loaded.draft)
		else do d.draft = 0
	}
	if result == .Reloaded {
		d.draft = job.loaded.draft
		buffer.keep_redo(&d.buffer)
		part := rope.slice(&e.pool, job.loaded.text, job.start, job.new_end)
		_renew_part(e, d, {job.start, job.end, part})
		rope.release(&e.pool, part)
	}
	if !job.check && (result == .Reloaded || result == .Unchanged) {
		d.saved = d.state
		state, d.source_state = d.source_state, state
	} else if job.check && result == .Unchanged && job.source.carry == nil {
		state, d.source_state = d.source_state, state
	}
	if state != nil && job.source.forget != nil do job.source.forget(state)
	if job.before != nil do job.source.forget(job.before)

	message := job.loaded.message if result == .Reloaded || result == .Failed else ""
	if result == .Failed && message == "" do message = "It is no longer what it was"
	job.done(e, job.data, d, result, message)
	rope.release(&e.pool, job.text)
	rope.release(&e.pool, job.loaded.text)
	rope.pool_destroy(&job.loaded.pool)
	delete(job.loaded.message)
	delete(job.path)
	free(job)
}

// _difference returns the smallest part that differs: [start, old_end) of old
// is [start, new_end) in new, and everything around it is the same.
@(private)
_difference :: proc(old, new: ^rope.Node) -> (start, old_end, new_end: int) {
	old_end, new_end = rope.length(old), rope.length(new)
	for start < min(old_end, new_end) {
		a, a_start := rope.chunk_at(old, start)
		b, b_start := rope.chunk_at(new, start)
		a, b = a[start - a_start:], b[start - b_start:]
		same := slice.prefix_length(a, b)
		start += same
		if same < min(len(a), len(b)) do break
	}
	for old_end > start && new_end > start {
		a, a_start := rope.chunk_at(old, old_end - 1)
		b, b_start := rope.chunk_at(new, new_end - 1)
		size := min(old_end - max(a_start, start), new_end - max(b_start, start))
		a, b = a[:old_end - a_start], b[:new_end - b_start]
		same := 0
		for same < size && a[len(a) - 1 - same] == b[len(b) - 1 - same] do same += 1
		old_end -= same
		new_end -= same
		if same < size do break
	}
	return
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
	job.text, job.draft = rope.retain(d.text), d.draft
	job.state, job.force = state, force
	unsaved := make([dynamic]string)
	for other in e.documents do if other != d && other.path != "" && modified(other) do append(&unsaved, strings.clone(other.path))
	job.unsaved = unsaved[:]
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
		for other in job.unsaved do delete(other)
		delete(job.unsaved)
		delete(job.plan)
		delete(job.message)
		for path in job.written do delete(path)
		delete(job.written)
		free(job)
	}
	if len(job.written) > 0 do for hook in e.hooks do if hook.on_write != nil do hook.on_write(e, hook.data, job.written[:])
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
			if d.draft != 0 do set_draft(d, 0) // a file of the person's own now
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
		d.saves += 1
		d.saved = job.content
		if job.renewed && d.version == job.version {
			d.draft = job.draft
			_renew(e, d, job.fresh)
		}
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
