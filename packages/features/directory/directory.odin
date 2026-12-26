package directory

// A directory as text, one name per line. Changing a name renames, copying a
// line copies, removing one moves the entry to tzt's trash, and a new line
// creates. A hidden number at the start of each line says which entry it is.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

@(private)
Entry :: struct {
	name:      string,
	device:    posix.dev_t,
	inode:     posix.ino_t,
	directory: bool,
	present:   bool, // in the last listing
}

// State numbers entries from 1 in the order they were first seen. Numbers are
// never reused, so older text (undo) still means the same entries.
@(private)
State :: struct {
	entries: [dynamic]Entry,
}

add :: proc(e: ^editor.Editor) {
	append(&e.sources, editor.Source{load, save, forget, margin, follow})
}

@(private)
forget :: proc(state: rawptr) {
	s := (^State)(state)
	for entry in s.entries do delete(entry.name)
	delete(s.entries)
	free(s)
}

// margin hides "/12<tab>". No name starts with a slash.
@(private)
margin :: proc(line: []u8) -> int {
	if len(line) == 0 || line[0] != '/' do return 0
	for c, i in line[1:] {
		if c == '\t' && i > 0 do return i + 2
		if c < '0' || c > '9' do return 0
	}
	return 0
}

@(private)
follow :: proc(_: rawptr, doc_path, line: string) -> editor.Follow_Target {
	name := strings.trim_suffix(line[margin(transmute([]u8)line):], "/")
	if name == "" do return {}
	path, err := filepath.join({doc_path, name}, context.temp_allocator)
	if err != .None do return {}
	return {path = path, line = -1}
}

@(private)
load :: proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
	info: posix.stat_t
	if posix.stat(disk.c_path(path), &info) != .OK || !posix.S_ISDIR(info.st_mode) do return .Not_Mine
	state := new(State)
	hidden: int
	out.text, hidden, out.message = _list(state, path, &out.pool)
	if out.message != "" {
		forget(state)
		return .Failed
	}
	out.state = state
	out.message = _listed(path, hidden)
	return .Loaded
}

@(private)
_listed :: proc(path: string, hidden: int) -> string {
	if hidden > 0 do return fmt.aprintf("%s: %d entries with a line break in their name are not shown", path, hidden)
	return strings.clone(path)
}

// _list reads the directory, updates the state and returns the text.
@(private)
_list :: proc(state: ^State, path: string, pool: ^rope.Pool) -> (text: ^rope.Node, hidden: int, problem: string) {
	dir := posix.opendir(disk.c_path(path))
	if dir == nil do return nil, 0, disk.problem(path)
	defer posix.closedir(dir)

	for &entry in state.entries do entry.present = false
	shown := make([dynamic]int, context.temp_allocator)
	for {
		posix.errno(posix.Errno(0))
		found := posix.readdir(dir)
		if found == nil {
			if posix.errno() != posix.Errno(0) do return nil, 0, disk.problem(path)
			break
		}
		name := string(cstring(&found.d_name[0]))
		if name == "." || name == ".." do continue
		if strings.contains_any(name, "\n") {
			hidden += 1
			continue
		}
		info := disk.look(_in(path, name)) or_continue // gone meanwhile
		append(&shown, _number(state, name, info))
	}
	context.user_ptr = state
	slice.sort_by(shown[:], proc(a, b: int) -> bool {
		entries := (^State)(context.user_ptr).entries
		x, y := entries[a], entries[b]
		if x.directory != y.directory do return x.directory
		return x.name < y.name
	})
	b := strings.builder_make(context.temp_allocator)
	for i in shown {
		entry := state.entries[i]
		fmt.sbprintf(&b, "/%d\t%s%s\n", i + 1, entry.name, "/" if entry.directory else "")
	}
	return rope.from_bytes(pool, b.buf[:]), hidden, ""
}

// _number finds the entry's place in the state: the same name and file, else
// the same file under a new name, else a new one.
@(private)
_number :: proc(state: ^State, name: string, info: posix.stat_t) -> int {
	renamed := -1
	for &entry, i in state.entries {
		if entry.present || entry.inode != info.st_ino || entry.device != info.st_dev do continue
		if entry.name == name {
			entry.present = true
			return i
		}
		if renamed < 0 do renamed = i
	}
	if renamed < 0 {
		append(&state.entries, Entry{device = info.st_dev, inode = info.st_ino, directory = posix.S_ISDIR(info.st_mode)})
		renamed = len(state.entries) - 1
	}
	entry := &state.entries[renamed]
	delete(entry.name)
	entry.name = strings.clone(name)
	entry.present = true
	return renamed
}

@(private)
_in :: proc(dir, name: string) -> string {
	return fmt.tprintf("%s/%s", strings.trim_suffix(dir, "/"), name)
}

@(private)
save :: proc(s: ^editor.Save) -> editor.Save_Status {
	state := (^State)(s.state)
	steps, problem := _plan(s, state)
	if problem != "" {
		s.message = strings.clone(problem)
		return .Failed
	}
	if len(steps) > 0 {
		plan := _describe(steps)
		if plan != s.agreed {
			s.plan = plan
			return .Needs_Consent
		}
		delete(plan)
		if s.message = _carry_out(s.path, steps); s.message != "" do return .Failed
	}
	hidden: int
	s.fresh, hidden, s.message = _list(state, s.path, &s.pool)
	if s.message != "" do return .Failed
	s.renewed = true
	s.message = _listed(s.path, hidden) if hidden > 0 || len(steps) == 0 else fmt.aprintf("%d changes made", len(steps))
	return .Saved
}

@(private)
Kind :: enum {
	Copy,
	Rename,
	Trash,
	Create,
	Create_Directory,
}

@(private)
Step :: struct {
	kind:     Kind,
	from, to: string,
	file:     posix.ino_t, // of from
}

// _plan compares the text with the entries and with the disk as it is now.
@(private)
_plan :: proc(s: ^editor.Save, state: ^State) -> (steps: [dynamic]Step, problem: string) {
	context.allocator = context.temp_allocator
	text := string(rope.read(s.text, 0, make([]u8, rope.length(s.text))))
	names := make([][dynamic]string, len(state.entries)) // wanted names per entry
	taken: map[string]bool
	steps = make([dynamic]Step)

	for line in strings.split_lines_iterator(&text) {
		start := margin(transmute([]u8)line)
		name := strings.trim_suffix(line[start:], "/")
		is_directory := len(name) < len(line) - start
		if name == "" && !is_directory do continue
		if problem = _name_problem(s.path, name); problem != "" do return
		if taken[name] do return steps, fmt.tprintf("Two lines are named %s", name)
		taken[name] = true
		if start == 0 {
			append(&steps, Step{kind = .Create_Directory if is_directory else .Create, to = name})
			continue
		}
		number, _ := strconv.parse_int(line[1:start - 1], 10)
		if number < 1 || number > len(names) do return steps, fmt.tprintf("%s: unknown entry number", name)
		if is_directory && !state.entries[number - 1].directory do return steps, fmt.tprintf("%s is not a directory", name)
		append(&names[number - 1], name)
	}
	for entry, i in state.entries {
		wanted := names[i][:]
		if len(wanted) == 0 && !entry.present do continue
		if len(wanted) == 1 && wanted[0] == entry.name && entry.present do continue
		if info, ok := disk.look(_in(s.path, entry.name)); !ok || info.st_ino != entry.inode {
			return steps, fmt.tprintf("%s was changed outside the editor (:e! lists again)", entry.name)
		}
		keeps := slice.contains(wanted, entry.name)
		for name, n in wanted do if name != entry.name {
			last := !keeps && n == len(wanted) - 1
			append(&steps, Step{.Rename if last else .Copy, entry.name, name, entry.inode})
		}
		if len(wanted) == 0 do append(&steps, Step{.Trash, entry.name, "", entry.inode})
	}
	for step in steps do if step.to != "" {
		there := disk.look(_in(s.path, step.to)) or_continue
		if !_leaves(steps[:], there.st_ino) do return steps, fmt.tprintf("%s already exists", step.to)
	}
	return steps, ""
}

// _leaves tells whether file gives up its name. It asks for the file and not
// the name, because the disk may take "A" and "a" for the same name.
@(private)
_leaves :: proc(steps: []Step, file: posix.ino_t) -> bool {
	for step in steps do if step.file == file && (step.kind == .Rename || step.kind == .Trash) do return true
	return false
}

@(private)
_name_problem :: proc(dir, name: string) -> string {
	rest := name
	for part in strings.split_iterator(&rest, "/") {
		if part == "" || part == "." || part == ".." do return fmt.tprintf("%q is not a name", name)
	}
	parent := filepath.dir(name)
	if parent == "." || parent == "" do return ""
	info: posix.stat_t
	if posix.stat(disk.c_path(_in(dir, parent)), &info) == .OK && posix.S_ISDIR(info.st_mode) do return ""
	return fmt.tprintf("%s: there is no directory %s", name, parent)
}

@(private)
_describe :: proc(steps: [dynamic]Step) -> string {
	b := strings.builder_make()
	for step in steps do switch step.kind {
	case .Copy:
		fmt.sbprintfln(&b, "copy    %s  ->  %s", step.from, step.to)
	case .Rename:
		fmt.sbprintfln(&b, "rename  %s  ->  %s", step.from, step.to)
	case .Trash:
		fmt.sbprintfln(&b, "trash   %s", step.from)
	case .Create:
		fmt.sbprintfln(&b, "create  %s", step.to)
	case .Create_Directory:
		fmt.sbprintfln(&b, "create  %s/", step.to)
	}
	return strings.to_string(b)
}

// Done is one finished action: undone by moving what is at now back to
// before, or into the trash when it did not exist before.
@(private)
Done :: struct {
	now, before: string,
}

// _carry_out does all steps or, when one fails, takes the earlier ones back.
// Everything first moves out of the way, so names can be swapped.
@(private)
_carry_out :: proc(dir: string, steps: [dynamic]Step) -> string {
	trash, err := _trash_directory()
	if err != "" do return err
	journal := make([dynamic]Done, context.temp_allocator)
	aside := make([]string, len(steps), context.temp_allocator)
	for &path, i in aside do path = _in(dir, fmt.tprintf(".tzt-%d-%d", posix.getpid(), i))

	for step, i in steps do if step.kind == .Copy {
		ok := disk.copy_exclusive(_in(dir, step.from), aside[i])
		if !ok {
			failed := disk.problem(step.from)
			append(&journal, Done{aside[i], ""}) // part of it may be there
			return _take_back(journal[:], trash, failed)
		}
		append(&journal, Done{aside[i], ""})
	}
	for step, i in steps {
		from, to := _in(dir, step.from), aside[i]
		#partial switch step.kind {
		case .Trash:
			to = _in(trash, fmt.tprintf("%d-%s", i, step.from))
		case .Rename:
		case:
			continue
		}
		if !disk.rename_exclusive(from, to) do return _take_back(journal[:], trash, disk.problem(step.from))
		append(&journal, Done{to, from})
	}
	for step, i in steps {
		to := _in(dir, step.to)
		ok := true
		before := aside[i]
		switch step.kind {
		case .Trash:
			continue
		case .Copy, .Rename:
			ok = disk.rename_exclusive(aside[i], to)
		case .Create:
			fd := posix.open(disk.c_path(to), {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IROTH})
			ok = fd >= 0
			if ok do posix.close(fd)
			before = ""
		case .Create_Directory:
			ok = posix.mkdir(disk.c_path(to), posix.S_IRWXU + {.IRGRP, .IXGRP, .IROTH, .IXOTH}) == .OK
			before = ""
		}
		if !ok do return _take_back(journal[:], trash, disk.problem(step.to))
		append(&journal, Done{to, before})
	}
	return ""
}

// _take_back undoes the journal and returns problem, with what could not be
// undone added to it.
@(private)
_take_back :: proc(journal: []Done, trash, problem: string) -> string {
	problem := problem
	#reverse for done, i in journal {
		back := done.before if done.before != "" else _in(trash, fmt.tprintf("undone-%d", i))
		if _, there := disk.look(done.now); !there do continue
		if disk.rename_exclusive(done.now, back) do continue
		longer := fmt.aprintf("%s; %s is left at %s", problem, back, done.now)
		delete(problem)
		problem = longer
	}
	return problem
}

// _trash_directory makes a new directory for what this save removes.
@(private)
_trash_directory :: proc() -> (path, problem: string) {
	state := os.get_env("XDG_STATE_HOME", context.temp_allocator)
	if state == "" do state = _in(os.get_env("HOME", context.temp_allocator), ".local/state")
	now: posix.timespec
	posix.clock_gettime(.REALTIME, &now)
	path = _in(state, fmt.tprintf("tzt/trash/%d-%d", i64(now.tv_sec), now.tv_nsec))
	if err := os.make_directory_all(path); err != nil do return "", fmt.aprintf("%s: %v", path, err)
	return path, ""
}
