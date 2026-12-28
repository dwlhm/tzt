package lsp

// Changes to several files, of a rename or a code action. They are shown as
// text first. Saving that writes to disk, and only when every file is still
// the text the server worked on: otherwise none is touched.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

// Workspace_Edit is what a server wants to have changed.
@(private)
Workspace_Edit :: struct {
	files:   [dynamic]File_Edits, // sorted, each path once
	problem: string, // why it cannot be done, a constant; "": it can
}

@(private)
File_Edits :: struct {
	path:    string,
	version: Maybe(int), // of the text the edits are for; nil: the server did not say
	edits:   [dynamic]Text_Edit,
}

// New_Name is what the last rename is about.
@(private)
New_Name :: struct {
	old, new: string, // owned
}

@(private)
Plan :: struct {
	e:        ^editor.Editor,
	files:    [dynamic]Plan_File,
	encoding: Encoding,
	name:     New_Name, // "" when it is no rename
	done:     bool,
}

@(private)
Plan_File :: struct {
	using wanted: File_Edits,
	real:     string, // path without links
	text:     ^rope.Node, // what the server has of it; nil: it reads the disk
	identity: disk.Identity, // of the file it read
}

@(private)
_free_name :: proc(name: ^New_Name) {
	delete(name.old)
	delete(name.new)
	name^ = {}
}

@(private)
_free_file_edits :: proc(f: ^File_Edits) {
	delete(f.path)
	for edit in f.edits do delete(edit.new_text)
	delete(f.edits)
}

@(private)
_free_workspace_edit :: proc(edit: ^Workspace_Edit) {
	for &f in edit.files do _free_file_edits(&f)
	delete(edit.files)
	edit^ = {}
}

@(private)
_forget_plan :: proc(state: rawptr) {
	plan := (^Plan)(state)
	if plan == nil do return
	for &f in plan.files {
		_free_file_edits(&f.wanted)
		delete(f.real)
		rope.release(&plan.e.pool, f.text)
	}
	delete(plan.files)
	_free_name(&plan.name)
	free(plan)
}

// _parse_workspace_edit wants to understand all of it: half a change is worse
// than none.
@(private)
_parse_workspace_edit :: proc(v: json.Value) -> (edit: Workspace_Edit) {
	add_file :: proc(edit: ^Workspace_Edit, uri: string, version: Maybe(int), edits: json.Value) {
		list, is_list := edits.(json.Array)
		path := _uri_to_path(uri)
		parsed := _parse_text_edits(list)
		if path == "" do edit.problem = "it wants to change something that is no file"
		if !is_list || len(parsed) != len(list) do edit.problem = "it sent a change that cannot be read"
		for &f in edit.files do if f.path == path {
			append(&f.edits, ..parsed[:])
			if f.version != version do edit.problem = "it sent changes for two versions of a file"
			delete(parsed)
			return
		}
		if len(parsed) == 0 {
			delete(parsed)
			return
		}
		append(&edit.files, File_Edits{strings.clone(path), version, parsed})
	}
	obj, _ := v.(json.Object)
	if entries, versioned := obj["documentChanges"].(json.Array); versioned {
		for entry in entries {
			change, _ := entry.(json.Object)
			if "kind" in change {
				edit.problem = "it also wants to create, rename or delete files, which tzt does not do"
				continue
			}
			document, _ := change["textDocument"].(json.Object)
			uri, _ := document["uri"].(json.String)
			version: Maybe(int)
			#partial switch _ in document["version"] {
			case json.Integer, json.Float: version = _json_int(document["version"])
			}
			add_file(&edit, uri, version, change["edits"])
		}
	} else {
		changes, _ := obj["changes"].(json.Object)
		for uri, edits in changes do add_file(&edit, uri, nil, edits)
	}
	slice.sort_by(edit.files[:], proc(a, b: File_Edits) -> bool {return a.path < b.path})
	return
}

// _carry_out does what edit says, the answer to asked. A change to nothing but
// the document asked about is made there, anything else is a plan called title
// first. done says what has happened then.
@(private)
_carry_out :: proc(s: ^Server, asked: Pending, edit: Workspace_Edit, title, done: string, name: New_Name = {}) {
	c, d := s.client, asked.document
	problem := edit.problem
	alone := len(edit.files) == 1 && edit.files[0].path == d.path
	if problem == "" && (!alone && s.told != asked.told || _outdated(s, edit)) do problem = "the text has changed since, ask again"
	if problem == "" && alone && _open_at(s, d.path) == nil && editor.modified(d) do problem = "it does not know the unsaved changes, save them first"
	if problem == "" && alone {
		if _, sound := _byte_edits(d.text, edit.files[0].edits[:], s.encoding); sound {
			_apply_doc_edits(c.e, d, edit.files[0].edits[:], s.encoding)
			editor.say(c.e, "%s (%d edits)", done, len(edit.files[0].edits))
			return
		}
		problem = NO_SUCH_PLACE
	}
	if problem != "" {
		editor.fail(c.e, "LSP server %s: %s; nothing was changed", _name(s), problem)
		return
	}

	job := new(Plan_Job)
	job.asked, job.title = asked, title
	job.plan = new_clone(Plan{e = c.e, encoding = s.encoding, name = {strings.clone(name.old), strings.clone(name.new)}})
	for f in edit.files {
		file := Plan_File{wanted = {strings.clone(f.path), f.version, make([dynamic]Text_Edit, 0, len(f.edits))}}
		for change in f.edits do append(&file.edits, Text_Edit{change.first, change.last, strings.clone(change.new_text)})
		if known := _open_at(s, f.path); known != nil do file.text = rope.retain(known.document.text)
		append(&job.plan.files, file)
	}
	_start_work(c, &job.work, job, _look_at_files, _show_plan)
}

@(private)
NO_SUCH_PLACE :: "it named places that are not in the text, or that overlap"

// _open_at returns the file at path if s has its text from tzt.
@(private)
_open_at :: proc(s: ^Server, path: string) -> ^File {
	for _, f in s.client.files do if f.server == s && f.open && f.path == path do return f
	return nil
}

// _outdated tells whether edit is for another text than that of the buffers.
@(private)
_outdated :: proc(s: ^Server, edit: Workspace_Edit) -> bool {
	for wanted in edit.files {
		f := _open_at(s, wanted.path)
		if f == nil do continue
		if f.sent != f.document.version || wanted.version != nil && wanted.version != f.version do return true
	}
	return false
}

// Plan_Job finds out which files on disk a plan is about.
@(private)
Plan_Job :: struct {
	using work: Work,
	plan:    ^Plan,
	asked:   Pending,
	title:   string, // a constant
	problem: string, // allocated
}

@(private)
_look_at_files :: proc(data: rawptr) {
	job := (^Plan_Job)(data)
	for &f, i in job.plan.files {
		resolved := posix.realpath(disk.c_path(f.path))
		info: posix.stat_t
		if resolved == nil || posix.stat(resolved, &info) != .OK {
			job.problem = disk.problem(filepath.base(f.path))
			return
		}
		f.real = strings.clone(string(resolved))
		posix.free(rawptr(resolved))
		f.identity = disk.identity(info)
		if !posix.S_ISREG(info.st_mode) {
			job.problem = fmt.aprintf("%s is not a regular file", filepath.base(f.path))
			return
		}
		for other in job.plan.files[:i] do if other.real == f.real {
			job.problem = fmt.aprintf("%s and %s are the same file", other.path, f.path)
			return
		}
	}
}

@(private)
_show_plan :: proc(data: rawptr) {
	job := (^Plan_Job)(data)
	plan := job.plan
	defer {
		delete(job.problem)
		free(job)
	}
	c := _end_work(&job.work)
	if c == nil || !_wanted(c, job.asked) {
		_forget_plan(plan)
		return
	}
	if job.problem != "" {
		editor.fail(c.e, "%s; nothing was changed", job.problem)
		_forget_plan(plan)
		return
	}
	count := len(plan.files)
	if editor.new_scratch(c.e, job.title, {save = _save_plan, forget = _forget_plan}, plan, transmute([]u8)_plan_text(plan, "")) != nil {
		editor.say(c.e, "Plan ready (%d files) — :w to preview and apply", count)
	}
}

// _plan_text names the files on a line each. It is temporary.
@(private)
_plan_text :: proc(plan: ^Plan, before: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for f, i in plan.files {
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%s%s (%d edits)", before, f.path, len(f.edits))
	}
	return strings.to_string(b)
}

// _save_plan keeps what it needs in temporary memory, which ends with its
// thread.
@(private)
_save_plan :: proc(s: ^editor.Save) -> editor.Save_Status {
	plan := (^Plan)(s.state)
	if plan == nil || plan.done {
		s.message = strings.clone("Nothing to apply" if plan == nil else "This was applied already")
		return .Failed
	}
	Content :: struct {
		bytes:    []u8,
		identity: disk.Identity, // of the file it replaces
	}
	contents := make([]Content, len(plan.files), context.temp_allocator)
	for &f, i in plan.files {
		problem: string
		contents[i].bytes, contents[i].identity, problem = _new_content(plan, &f, s.unsaved)
		if problem != "" {
			s.message = fmt.aprintf("%s; nothing was written", problem)
			return .Failed
		}
	}
	text := _plan_text(plan, "edit ")
	if s.agreed != text {
		s.plan = strings.clone(text)
		return .Needs_Consent
	}
	for f, i in plan.files {
		problem: string
		if info, there := disk.look(f.real); !there || disk.identity(info) != contents[i].identity {
			problem = fmt.aprintf("%s has just changed", filepath.base(f.path))
		} else {
			problem = disk.atomic_write(f.real, contents[i].bytes, "lsp")
		}
		if problem != "" {
			s.message = fmt.aprintf("%s; %d of %d files were written", problem, i, len(plan.files))
			delete(problem)
			return .Failed
		}
		editor.note_written(s, f.real)
	}
	plan.done = true
	s.message = fmt.aprintf("Changed %d files", len(plan.files))
	return .Saved
}

// _new_content makes the content of a file with its edits, or tells why that
// must not be written.
@(private)
_new_content :: proc(plan: ^Plan, f: ^Plan_File, unsaved: []string) -> (content: []u8, identity: disk.Identity, problem: string) {
	context.allocator = context.temp_allocator
	name := filepath.base(f.path)
	path := disk.c_path(f.real)
	info: posix.stat_t
	if posix.stat(path, &info) != .OK do return nil, {}, disk.problem(name)
	identity = disk.identity(info)
	if disk.named(info, unsaved) do return nil, {}, fmt.tprintf("%s has unsaved changes: save it first", name)
	if f.text == nil && identity != f.identity do return nil, {}, fmt.tprintf("%s was changed since: ask again", name)
	if posix.access(path, {.W_OK}) != .OK || posix.access(disk.c_path(filepath.dir(f.real)), {.W_OK}) != .OK do return nil, {}, disk.problem(name)
	data, err := os.read_entire_file(f.real, context.allocator)
	if err != nil do return nil, {}, fmt.tprintf("%s cannot be read", name)
	if f.text != nil && !_holds(data, f.text) do return nil, {}, fmt.tprintf("%s on disk is not the text the server knows: ask again", name)

	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	text := rope.from_bytes(&pool, data)
	defer rope.release(&pool, text)
	edits, sound := _byte_edits(text, f.edits[:], plan.encoding)
	if !sound do return nil, {}, fmt.tprintf("%s: %s", name, NO_SUCH_PLACE)
	out := strings.builder_make(0, len(data))
	at := 0
	for edit in edits {
		// Servers may know an older text of files that are not open. The name
		// must be there, quoted perhaps.
		replaced := string(data[edit.start:edit.end])
		if replaced != "" && plan.name.old != "" && edit.text == plan.name.new && !strings.contains(replaced, plan.name.old) {
			return nil, {}, fmt.tprintf("%s is not the text the server knows: there is no %s at line %d", name, plan.name.old, rope.line_of(text, edit.start) + 1)
		}
		strings.write_bytes(&out, data[at:edit.start])
		strings.write_string(&out, edit.text)
		at = edit.end
	}
	strings.write_bytes(&out, data[at:])
	return out.buf[:], identity, ""
}

// _holds tells whether data is text, as saving it leaves it: with a line break
// at the end.
@(private)
_holds :: proc(data: []u8, text: ^rope.Node) -> bool {
	size := rope.length(text)
	if len(data) != size && !(len(data) == size + 1 && data[size] == '\n') do return false
	for at := 0; at < size; {
		chunk, start := rope.chunk_at(text, at)
		if string(chunk) != string(data[start:start + len(chunk)]) do return false
		at = start + len(chunk)
	}
	return true
}

// _reload_changed shows what was written in the buffers of those files.
@(private)
_reload_changed :: proc(e: ^editor.Editor, plan: ^Plan) {
	for f in plan.files do for d in e.documents {
		if d.path != f.path && d.path != f.real do continue
		editor.reload_document(e, d, nil, proc(e: ^editor.Editor, _: rawptr, d: ^editor.Document, result: editor.Reload, message: string) {
			switch result {
			case .Reloaded, .Unchanged, .Closed, .Superseded:
			case .Edited, .Saved, .Moved_On:
				editor.fail(e, "%s was changed on disk, but not here: there are newer edits", filepath.base(d.path))
			case .Missing, .Failed:
				editor.fail(e, "%s was changed on disk, but cannot be loaded: %s", filepath.base(d.path), message)
			}
		})
	}
}
