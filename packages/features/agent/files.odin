package agent

// Files that the agent reads and writes through tzt. They are done one after
// the other, on a job's thread. Only what is really inside the directory of the
// session counts, whatever links lead there, and nothing below .git. What the
// person has not saved is what the agent reads, and is never written over.
// A write to something hidden, such as .envrc or .vscode/tasks.json, may make
// other programs run things, so tzt asks before it.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:unicode/utf8"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:process"
import "tzt:rope"
import "tzt:rpc"

// READ_MAX is the longest text that an agent gets at once.
@(private)
READ_MAX :: 10 * 1024 * 1024

// UNSENT_MAX is how much may wait for the agent to take it before the next
// file is read or written.
@(private)
UNSENT_MAX :: 8 * 1024 * 1024

// FILES_MAX is how many requests may wait, CONTENT_MAX how much text in them.
@(private)
FILES_MAX :: 1000
@(private)
CONTENT_MAX :: 64 * 1024 * 1024

@(private)
File_Request :: struct {
	talk:      ^Talk, // nil: the conversation is gone
	e:         ^editor.Editor,
	id:        string, // JSON
	write:     bool,
	path:      string,
	roots:     []string, // it has to be inside of one
	line:     int, // the first to read, from 1; 0: all
	limit:     int, // how many; -1: all
	content:   string,
	agreed:    string, // the real path that the person said yes to
	cancelled: bool, // atomic
	unsaved:   []Unsaved,
	// What became of it.
	result:    string, // JSON
	code:      int, // not 0: it failed, and problem says why
	problem:   string,
	real:      string,
	ask:       string, // not "": the person has to agree to this first
	fresh:     bool, // what is read is not on the disk
}

// Unsaved is a document that differs from the disk.
@(private)
Unsaved :: struct {
	path: string,
	text: ^rope.Node,
}

@(private)
NO_TURN :: "no turn is running"

@(private)
_ask_file :: proc(t: ^Talk, id: string, params: json.Object, write: bool) {
	path, _ := params["path"].(json.String)
	content, has_content := params["content"].(json.String)
	line, has_line := params["line"]
	limit, has_limit := params["limit"]
	switch {
	case !strings.has_prefix(path, "/") || strings.index_byte(path, 0) >= 0:
		_refuse(t, id, INVALID_PARAMS, "path must be absolute")
		return
	case write && !has_content:
		_refuse(t, id, INVALID_PARAMS, "content is missing")
		return
	case !_at_work(t):
		_refuse(t, id, CANCELLED, NO_TURN)
		return
	}
	waiting := len(content)
	for f in t.files do waiting += len(f.content)
	if len(t.files) >= FILES_MAX || waiting > CONTENT_MAX {
		_refuse(t, id, INTERNAL_ERROR, "too many files are waiting already")
		return
	}
	f := new(File_Request)
	f.talk, f.e, f.write = t, t.a.e, write
	f.id, f.path, f.roots = strings.clone(id), strings.clone(path), _clone_all(_root(t).roots)
	f.content = strings.clone(content)
	f.limit = -1
	if has_line && line != nil do f.line = max(rpc.integer(line), 1)
	if has_limit && limit != nil do f.limit = max(rpc.integer(limit), 0)
	append(&t.files, f)
	_next_file(t)
}

@(private)
_free_file :: proc(f: ^File_Request) {
	_free_unsaved(f)
	for text in ([?]string{f.id, f.path, f.content, f.agreed, f.result, f.problem, f.real, f.ask}) do delete(text)
	_delete_all(f.roots)
	free(f)
}

@(private)
_free_unsaved :: proc(f: ^File_Request) {
	for other in f.unsaved {
		delete(other.path)
		rope.release(&f.e.pool, other.text)
	}
	delete(f.unsaved)
	f.unsaved = nil
}

@(private)
_next_file :: proc(t: ^Talk) {
	link := _root(t).link
	if t.filing != nil || len(t.files) == 0 || link == nil do return
	// An agent that does not take its answers gets no more of them until it
	// has; the drained handler calls this again then.
	if process.unsent(link.process) > UNSENT_MAX do return
	f := t.files[0]
	ordered_remove(&t.files, 0)
	t.filing = f
	unsaved := make([dynamic]Unsaved)
	for d in f.e.documents {
		if !strings.has_prefix(d.path, "/") || !editor.modified(d) && !d.saving do continue
		append(&unsaved, Unsaved{strings.clone(d.path), rope.retain(d.text)})
	}
	f.unsaved = unsaved[:]
	jobs.start(&f.e.jobs, f, _file_work, _file_done)
}

@(private)
_file_done :: proc(data: rawptr) {
	f := (^File_Request)(data)
	_free_unsaved(f)
	t := f.talk
	if t == nil {
		_free_file(f)
		return
	}
	t.filing = nil
	defer _next_file(t)
	turn := _turn(t)
	shown := _clone_visible(f.real if f.real != "" else f.path, context.temp_allocator)
	if f.cancelled || !_at_work(t) {
		// It was refused when the turn ended, or was too far to stop.
		if !f.cancelled { // the time between turns ran out, and nobody has said so
			switch {
			case f.code != 0:  _refuse(t, f.id, f.code, f.problem)
			case f.ask != "": _refuse(t, f.id, CANCELLED, NO_TURN)
			case:              _reply(t, f.id, f.result)
			}
		}
		if f.write && f.code == 0 && f.ask == "" do _put_line(t, "* wrote %s:1", shown)
		_free_file(f)
		if turn != nil && turn.phase == .Settling do _take_snapshot(t)
		return
	}
	switch {
	case f.code != 0:
		_refuse(t, f.id, f.code, f.problem)
		if f.write {
			_speak(t, .Work)
			_put_line(t, REFUSED + "%s: %s", shown, _clone_visible(f.problem, context.temp_allocator))
		}
	case f.ask != "":
		q := new(Question)
		q.file, q.title = f, fmt.aprintf("write the hidden file %s", shown)
		q.text, f.ask = f.ask, ""
		q.options = make([]Option, 2)
		q.options[0], q.options[1] = _option(0, WRITE, "Write it", ""), _option(1, REFUSE, "Do not write it", "")
		_put_question(t, q)
		return
	case:
		_reply(t, f.id, f.result)
		if f.write {
			_speak(t, .Work)
			_put_line(t, "* wrote %s:1", shown)
		} else if f.fresh {
			_speak(t, .Work)
			_put_line(t, "* read %s:1 with your unsaved changes", shown)
		}
	}
	_free_file(f)
}

// _file_answered goes on with a write that the person was asked about.
@(private)
_file_answered :: proc(t: ^Talk, f: ^File_Request, yes: bool) {
	if !yes {
		_refuse(t, f.id, INTERNAL_ERROR, "the person does not allow it")
		_free_file(f)
		return
	}
	f.agreed, f.real = f.real, ""
	inject_at(&t.files, 0, f)
	_next_file(t)
}

// _drop_files refuses what is not done yet.
@(private)
_drop_files :: proc(t: ^Talk) {
	for f in t.files {
		_refuse(t, f.id, CANCELLED, "the turn is over")
		_free_file(f)
	}
	clear(&t.files)
	if t.filing != nil && !t.filing.cancelled {
		_refuse(t, t.filing.id, CANCELLED, "the turn is over")
		sync.atomic_store(&t.filing.cancelled, true)
	}
}

@(private)
_withdraw_file :: proc(t: ^Talk, id: string) {
	WHY :: "the agent took it back"
	for f, i in t.files do if f.id == id {
		_refuse(t, id, CANCELLED, WHY)
		_free_file(f)
		ordered_remove(&t.files, i)
		return
	}
	if t.filing != nil && t.filing.id == id && !t.filing.cancelled {
		_refuse(t, id, CANCELLED, WHY)
		sync.atomic_store(&t.filing.cancelled, true)
	}
}

@(private)
_file_work :: proc(data: rawptr) {
	f := (^File_Request)(data)
	real, missing, problem := _resolve(f.path)
	if problem != "" {
		_fail_file(f, INTERNAL_ERROR, problem)
		return
	}
	f.real = strings.clone(real)
	within: string
	inside := false
	for root in f.roots do if !inside do within, inside = _within(root, real)
	if !inside {
		_fail_file(f, INTERNAL_ERROR, "it is outside of the directory of the session")
		return
	}
	hidden := false
	for part in strings.split_iterator(&within, "/") {
		if strings.equal_fold(part, ".git") {
			_fail_file(f, INTERNAL_ERROR, "tzt keeps agents out of .git")
			return
		}
		hidden ||= strings.has_prefix(part, ".")
	}
	mine := _unsaved_at(f, real)
	if f.write do _write_file(f, missing, hidden, mine)
	else do _read_file(f, missing > 0, mine)
}

@(private)
_fail_file :: proc(f: ^File_Request, code: int, problem: string) {
	f.code, f.problem = code, strings.clone(problem)
}

// _within returns path as seen from directory, both without links.
@(private)
_within :: proc(directory, path: string) -> (rest: string, ok: bool) {
	base := strings.trim_suffix(directory, "/")
	if !strings.has_prefix(path, base) || len(path) <= len(base) + 1 || path[len(base)] != '/' do return "", false
	return path[len(base) + 1:], true
}

// _resolve follows every link on the way to path. missing is how many names at
// the end of it are not there yet.
@(private)
_resolve :: proc(path: string) -> (real: string, missing: int, problem: string) {
	rest := path
	tail := ""
	for {
		if found := posix.realpath(disk.c_path(rest)); found != nil {
			defer posix.free(rawptr(found))
			base := strings.trim_suffix(string(found), "/")
			if tail == "" do return strings.clone(base if base != "" else "/", context.temp_allocator), missing, ""
			return fmt.tprintf("%s%s", base, tail), missing, ""
		}
		if errno := posix.errno(); errno != .ENOENT do return "", 0, string(posix.strerror(errno))
		if _, there := disk.look(rest); there do return "", 0, "it is a link to nothing"
		at := strings.last_index_byte(rest, '/')
		name := rest[at + 1:]
		if at < 0 || name == "" || name == "." || name == ".." do return "", 0, "there is no such directory"
		tail = fmt.tprintf("/%s%s", name, tail)
		missing += 1
		rest = rest[:at] if at > 0 else "/"
	}
}

@(private)
_unsaved_at :: proc(f: ^File_Request, real: string) -> ^rope.Node {
	for other in f.unsaved do if _same_file(other.path, real) do return other.text
	return nil
}

// _same_file tells whether path leads to real, also by another name.
@(private)
_same_file :: proc(path, real: string) -> bool {
	if path == real do return true
	other, _, problem := _resolve(path)
	if problem == "" && other == real do return true
	a, b: posix.stat_t
	if posix.stat(disk.c_path(path), &a) != .OK || posix.stat(disk.c_path(real), &b) != .OK do return false
	return a.st_dev == b.st_dev && a.st_ino == b.st_ino
}

@(private)
_read_file :: proc(f: ^File_Request, missing: bool, mine: ^rope.Node) {
	text: string
	if mine != nil {
		f.fresh = true
		text = string(rope.read(mine, 0, make([]u8, rope.length(mine), context.temp_allocator)))
	} else {
		if missing {
			_fail_file(f, NOT_FOUND, "there is no such file")
			return
		}
		info, there := disk.look(f.real)
		switch {
		case !there || !posix.S_ISREG(info.st_mode):
			_fail_file(f, INTERNAL_ERROR, "it is no file")
			return
		case info.st_size > FILE_MAX:
			_fail_file(f, INTERNAL_ERROR, "it is too large")
			return
		}
		data, err := os.read_entire_file(f.real, context.temp_allocator)
		if err != nil {
			_fail_file(f, INTERNAL_ERROR, fmt.tprintf("%v", err))
			return
		}
		text = string(data)
	}
	for line := 1; line < f.line && text != ""; line += 1 do text = _after_line(text)
	if f.limit >= 0 {
		rest := text
		for _ in 0 ..< f.limit {
			if rest == "" do break
			rest = _after_line(rest)
		}
		text = text[:len(text) - len(rest)]
	}
	switch {
	case len(text) > READ_MAX:
		_fail_file(f, INTERNAL_ERROR, "it is too large; ask for fewer lines")
	case !utf8.valid_string(text):
		_fail_file(f, INTERNAL_ERROR, "it is no text")
	case:
		f.result = fmt.aprintf(`{{"content":"%s"}}`, rpc.escape(text))
	}
}

@(private)
_after_line :: proc(text: string) -> string {
	at := strings.index_byte(text, '\n')
	return text[at + 1:] if at >= 0 else ""
}

@(private)
_write_file :: proc(f: ^File_Request, missing: int, hidden: bool, mine: ^rope.Node) {
	if mine != nil {
		_fail_file(f, INTERNAL_ERROR, "it has unsaved changes in the editor")
		return
	}
	if missing == 0 {
		info, there := disk.look(f.real)
		switch {
		case !there || !posix.S_ISREG(info.st_mode):
			_fail_file(f, INTERNAL_ERROR, "it is no file")
			return
		case posix.access(disk.c_path(f.real), {.W_OK}) != .OK:
			_fail_file(f, INTERNAL_ERROR, "it is read-only")
			return
		}
	}
	if hidden && f.agreed != f.real {
		old: []u8
		if missing == 0 {
			err: os.Error
			old, err = os.read_entire_file(f.real, context.temp_allocator)
			if err != nil {
				_fail_file(f, INTERNAL_ERROR, fmt.tprintf("%v", err))
				return
			}
		}
		b := strings.builder_make(context.temp_allocator)
		_write_diff(&b, string(old), f.content)
		lines := strings.builder_make(context.temp_allocator)
		_write_quoted(&lines, "", strings.to_string(b))
		f.ask = strings.clone(strings.to_string(lines))
		return
	}
	directory := filepath.dir(f.real)
	if missing > 1 {
		if !_make_directories(directory) {
			_fail_file(f, INTERNAL_ERROR, "its directory could not be made")
			return
		}
	}
	// Somebody may have put a link there since.
	if now, _, problem := _resolve(directory); problem != "" || now != directory {
		_fail_file(f, INTERNAL_ERROR, "its directory was changed meanwhile")
		return
	}
	if sync.atomic_load(&f.cancelled) {
		_fail_file(f, CANCELLED, "the turn is over")
		return
	}
	if problem := disk.atomic_write(f.real, transmute([]u8)f.content, "agent"); problem != "" {
		f.code, f.problem = INTERNAL_ERROR, problem
		return
	}
	f.result = strings.clone("{}")
}
