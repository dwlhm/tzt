package session

// Which files were open in a directory, where in them, and how the screen was
// split. It is written when tzt ends. :session brings it back, and with
// `set session on` tzt does so by itself when it is started without a name.
//
// It never holds text: unsaved changes are what recovery is for.

import "core:path/filepath"
import "core:os"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:glyph"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

Session :: struct {
	e:        ^editor.Editor,
	auto:     bool,
	named:    bool, // tzt was started with a name to open
	restored: bool, // what is open came from the saved session
	restore:  ^Restore, // not nil: it is being brought back
}

@(private)
Restore :: struct {
	s:          ^Session,
	directory:  string,
	auto:       bool, // nobody asked, so finding nothing is not worth a word
	found:      Found,
	saved:      Saved,
	problem:    string,
	opened:     []Opened, // for each file of saved
	loading:    int, // the file being loaded for the rest, once the panes are there
	waiting:    int, // loads that the panes need
	missing:    int,
	first_miss: string, // the name of the first of them
	reason:     string, // why it could not be loaded; "": it is not there
	ticket:     u64,
	cancelled:  bool,
}

@(private)
Opened :: struct {
	document: u64, // its id; 0: not open
	ours:     bool, // it was not open before
	closed:   bool, // the person closed it meanwhile, so it stays closed
}

@(private)
Load_One :: struct {
	r:    ^Restore,
	file: int,
	next: proc(r: ^Restore), // goes on once it is loaded
}

add :: proc(e: ^editor.Editor) -> ^Session {
	s := new(Session)
	s.e = e
	editor.add_command(e, "session", {data = s, description = "open what was open here last time, split the same way", run = proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
		_restore((^Session)(data), auto = false)
	}})
	editor.add_command(e, "session-auto", {data = s, description = "on or off: bring the session back when tzt starts without a name", run = proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
		s := (^Session)(data)
		switch strings.trim_space(arguments) {
		case "on":
			s.auto = true
		case "off":
			s.auto = false
		case:
			editor.fail(e, "session-auto: on or off")
		}
	}})
	editor.add_hook(e, {data = s, on_close = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
		r := (^Session)(data).restore
		if r == nil do return
		for &file, i in r.opened do if r.saved.files[i].path == d.path do file.closed = true
	}})
	return s
}

remove :: proc(s: ^Session) {
	free(s)
}

// begin is for the start of the program, after the configuration was read.
// named: a file or directory was given to open.
begin :: proc(s: ^Session, named: bool) {
	s.named = named
	if s.auto && !named do _restore(s, auto = true)
}

// leave saves the session at the end of the program. It returns what went
// wrong, or "".
leave :: proc(s: ^Session) -> string {
	if s.restore != nil do return "" // half of it is open; what is saved is better
	saved := _capture(s.e)
	defer _free_saved(&saved)
	if len(saved.files) == 0 do return ""
	directory, err := os.get_working_directory(context.temp_allocator)
	if err != nil do return strings.clone("the session is not saved: the working directory is gone")

	bytes := _write(&saved, directory)
	old, found, problem := _read(directory)
	defer _free_saved(&old)
	defer delete(problem)
	switch found {
	case .Newer:
		return strings.concatenate({"the session is not saved: ", problem})
	case .Found:
		if old.raw == bytes do return ""
		// Looking at one file, such as a commit message, is not the end of a
		// session with more, or of any when that file was named.
		alone := !s.restored && len(saved.files) == 1
		if alone && (s.named || len(old.files) > 1) do return ""
	case .None, .Damaged:
	}
	return _store(directory, bytes)
}

@(private)
_restore :: proc(s: ^Session, auto: bool) {
	if s.restore != nil {
		editor.fail(s.e, "The session is still being opened")
		return
	}
	directory, err := os.get_working_directory(context.allocator)
	if err != nil {
		editor.fail(s.e, "The working directory is gone")
		return
	}
	r := new(Restore)
	r.s, r.directory, r.auto = s, directory, auto
	s.restore = r
	r.ticket = editor.hold(s.e, &r.cancelled)
	if !auto do editor.say(s.e, "Opening the session (Esc cancels)")
	jobs.start(&s.e.jobs, r, proc(data: rawptr) {
		r := (^Restore)(data)
		r.saved, r.found, r.problem = _read(r.directory)
	}, _read_done)
}

@(private)
_end :: proc(r: ^Restore) {
	r.s.restore = nil
	_free_saved(&r.saved)
	delete(r.problem)
	delete(r.directory)
	delete(r.opened)
	delete(r.first_miss)
	delete(r.reason)
	free(r)
}

@(private)
_read_done :: proc(data: rawptr) {
	r := (^Restore)(data)
	e := r.s.e
	if r.found != .Found {
		if editor.unhold(e, r.ticket) {
			if r.found != .None do editor.fail(e, "The session cannot be opened: %s", r.problem)
			else if !r.auto do editor.fail(e, "No session is saved for %s", r.directory)
		}
		_end(r)
		return
	}
	r.opened = make([]Opened, len(r.saved.files))
	// The files in view come first and together, the screen waits for them. One
	// more is counted until all are asked for, as an open one answers at once.
	r.waiting = 1
	for _, i in r.saved.files {
		if !_in_panes(&r.saved, i) do continue
		r.waiting += 1
		_load(r, i, _pane_arrived)
	}
	_pane_arrived(r)
}

@(private)
_in_panes :: proc(saved: ^Saved, file: int) -> bool {
	for node in saved.nodes do if !node.split && node.file == file do return true
	return false
}

@(private)
_load :: proc(r: ^Restore, file: int, next: proc(r: ^Restore)) {
	one := new(Load_One)
	one^ = {r, file, next}
	editor.load_document(r.s.e, r.saved.files[file].path, one, proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document, result: editor.Load, message: string) {
		one := (^Load_One)(data)
		defer free(one)
		_note_loaded(one.r, one.file, d, result, message)
		one.next(one.r)
	})
}

// _note_loaded notes how a load ended.
@(private)
_note_loaded :: proc(r: ^Restore, file: int, d: ^editor.Document, result: editor.Load, message: string) {
	if d == nil {
		if r.missing == 0 {
			r.first_miss = strings.clone(filepath.base(r.saved.files[file].path))
			r.reason = strings.clone(message)
		}
		r.missing += 1
		return
	}
	opened := &r.opened[file]
	opened.ours = result == .Loaded
	if opened.ours && opened.closed {
		editor.close_document(r.s.e, d)
		return
	}
	opened.document = d.id
	if opened.ours do _go(d, r.saved.files[file].at)
}

// _go moves to where the text was looked at, or as near as it still has.
@(private)
_go :: proc(d: ^editor.Document, at: Place) {
	last := layout.last_line(d.text)
	line := min(at.line, last)
	start := rope.line_start(d.text, line)
	offset := glyph.floor(d.text, min(start + at.column, rope.line_end(d.text, line)))
	editor.move(d, max(offset, layout.text_start({text = d.text, width = 1, margin = d.source.margin}, line)))
	d.view.top = rope.line_start(d.text, min(at.top, last))
}

@(private)
_pane_arrived :: proc(r: ^Restore) {
	r.waiting -= 1
	if r.waiting > 0 do return
	e := r.s.e
	if !editor.unhold(e, r.ticket) || sync.atomic_load(&r.cancelled) {
		_take_back(r)
		_end(r)
		return
	}
	if _is_there(r, 0) {
		editor.only_pane(e)
		active: ^editor.Split_Node
		_build(r, 0, e.root_pane, &active)
		if active != nil do editor.focus_pane(e, active)
	}
	r.loading = -1
	_load_next(r)
}

// _take_back closes what was opened for a restore that is not wanted any more.
@(private)
_take_back :: proc(r: ^Restore) {
	e := r.s.e
	for file in r.opened {
		if file.document == 0 || !file.ours do continue
		d := editor.document_of_id(e, file.document)
		if d == nil || editor.modified(d) || _is_shown(e.root_pane, d) do continue
		editor.close_document(e, d)
	}
}

@(private)
_is_shown :: proc(node: ^editor.Split_Node, d: ^editor.Document) -> bool {
	if node.is_leaf do return node.pane.document == d
	return _is_shown(node.first, d) || _is_shown(node.second, d)
}

// _is_there reports whether any pane of the node has its file.
@(private)
_is_there :: proc(r: ^Restore, index: int) -> bool {
	node := r.saved.nodes[index]
	if node.split do return _is_there(r, index + 1) || _is_there(r, node.second)
	return r.opened[node.file].document != 0
}

// _build makes leaf look like the saved node. A pane whose file is gone leaves
// its place to its neighbour.
@(private)
_build :: proc(r: ^Restore, index: int, leaf: ^editor.Split_Node, active: ^^editor.Split_Node) {
	e, node := r.s.e, r.saved.nodes[index]
	if node.split {
		first, second := index + 1, node.second
		switch {
		case !_is_there(r, first):
			_build(r, second, leaf, active)
		case !_is_there(r, second):
			_build(r, first, leaf, active)
		case:
			editor.focus_pane(e, leaf)
			editor.split(e, node.vertical)
			leaf.ratio = node.ratio
			_build(r, first, leaf.first, active)
			_build(r, second, leaf.second, active)
		}
		return
	}
	d := editor.document_of_id(e, r.opened[node.file].document)
	if d == nil do return // closed since, which only a hook could do
	editor.focus_pane(e, leaf)
	editor.show(e, d)
	_go(d, node.at)
	if node.active do active^ = leaf
}

// _load_next opens the files that are not in view, one after the other, while
// the person already works.
@(private)
_load_next :: proc(r: ^Restore) {
	for r.loading += 1; r.loading < len(r.saved.files); r.loading += 1 {
		if _in_panes(&r.saved, r.loading) || r.opened[r.loading].closed do continue
		_load(r, r.loading, _load_next)
		return
	}
	e, count := r.s.e, len(r.saved.files)
	r.s.restored = r.missing < count
	switch {
	case r.missing == 0:
		if !r.auto do editor.say(e, "Session: %d %s", count, "file" if count == 1 else "files")
	case:
		why := r.reason if r.reason != "" else "it is gone"
		more := r.missing - 1
		if more == 0 do editor.fail(e, "Session: %s is left out: %s", r.first_miss, why)
		else do editor.fail(e, "Session: %s and %d more of %d are left out: %s", r.first_miss, more, count, why)
	}
	_end(r)
}