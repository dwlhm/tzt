package directory

// A directory as text, one name per line. Changing a name renames, copying a
// line copies, removing one moves the entry to tzt's trash, and a new line
// creates. A hidden mark at the start of each line, "/<listing>-<number><tab>",
// says which entry it is, and of which listing: a line may be pasted anywhere.

import "core:fmt"
import "core:math/rand"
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
	using file: File,
	directory: bool,
	present:   bool, // in the last listing
}

@(private)
File :: struct {
	device: posix.dev_t,
	inode:  posix.ino_t,
}

// State numbers entries from 1 in the order they were first seen. Numbers are
// never reused, so older text (undo) still means the same entries. That is also
// why a listing that is loaded again goes on with a copy of the state.
@(private)
State :: struct {
	listing: u32, // by chance, so that no other has it, also in another tzt
	entries: [dynamic]Entry,
	stamp:   u64, // of the directory, from before it was listed
}

add :: proc(e: ^editor.Editor) {
	append(&e.sources, editor.Source{
		load        = load,
		save        = save,
		forget      = forget,
		margin      = margin,
		follow      = follow,
		dismissable = true,
		stamp       = proc(state: rawptr) -> u64 {return (^State)(state).stamp},
		carry       = carry,
	})
}

@(private)
carry :: proc(raw: rawptr) -> rawptr {
	from := (^State)(raw)
	state := new_clone(State{listing = from.listing, stamp = from.stamp})
	reserve(&state.entries, len(from.entries))
	for entry in from.entries {
		copied := entry
		copied.name = strings.clone(entry.name)
		append(&state.entries, copied)
	}
	return state
}

@(private)
forget :: proc(state: rawptr) {
	s := (^State)(state)
	for entry in s.entries do delete(entry.name)
	delete(s.entries)
	free(s)
}

// margin hides the mark. No name starts with a slash.
@(private)
margin :: proc(line: []u8) -> int {
	_, _, size := _mark(line)
	return size
}

// _mark reads the mark at the start of line. size is 0 when there is none.
@(private)
_mark :: proc(line: []u8) -> (listing: u32, number, size: int) {
	LISTING :: 8 // digits
	NUMBER_MAX :: 10 // digits
	if len(line) < LISTING + 2 || line[0] != '/' || line[LISTING + 1] != '-' do return
	id, is_id := strconv.parse_u64_of_base(string(line[1:][:LISTING]), 16)
	if !is_id do return
	for c, i in line[LISTING + 2:] {
		if c == '\t' && i > 0 do return u32(id), number, LISTING + 2 + i + 1
		if c < '0' || c > '9' || i == NUMBER_MAX do break
		number = number * 10 + int(c - '0')
	}
	return 0, 0, 0
}

@(private)
follow :: proc(_: rawptr, doc_path, line: string, _: int) -> editor.Follow_Target {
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
	state := (^State)(out.before)
	out.before = nil
	if state == nil do state = new_clone(State{listing = rand.uint32()})
	hidden: int
	out.text, hidden, out.message = _list(state, path, &out.pool, replaced = out.again)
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

// _list reads the directory, updates the state and returns the text. For
// replaced see _number.
@(private)
_list :: proc(state: ^State, path: string, pool: ^rope.Pool, replaced := false) -> (text: ^rope.Node, hidden: int, problem: string) {
	own: posix.stat_t
	if posix.stat(disk.c_path(path), &own) != .OK do return nil, 0, disk.problem(path)
	dir := posix.opendir(disk.c_path(path))
	if dir == nil do return nil, 0, disk.problem(path)
	defer posix.closedir(dir)
	state.stamp = disk.stamp(disk.identity(own))

	for &entry in state.entries do entry.present = false
	entries := make([dynamic]Found, context.temp_allocator)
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
		append(&entries, Found{strings.clone(name, context.temp_allocator), {info.st_dev, info.st_ino}, posix.S_ISDIR(info.st_mode)})
	}
	shown := _number(state, entries[:], replaced)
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
		fmt.sbprintf(&b, "/%08x-%d\t%s%s\n", state.listing, i + 1, entry.name, "/" if entry.directory else "")
	}
	return rope.from_bytes(pool, b.buf[:]), hidden, ""
}

@(private)
Found :: struct {
	name:      string,
	file:      File,
	directory: bool,
}

// _number finds the place of everything found in the state: the same name and
// file, else the same file under a new name, else a new place. With replaced, a
// file that took the name of a gone one gets its place: many programs save that
// way, and for who looks at the names nothing happened.
@(private)
_number :: proc(state: ^State, found: []Found, replaced: bool) -> []int {
	places := make([]int, len(found), context.temp_allocator)
	// The entries of each file are a list: a file may have several names.
	first := make(map[File]int, context.temp_allocator)
	next := make([]int, len(state.entries), context.temp_allocator)
	by_name := make(map[string]int, context.temp_allocator)
	#reverse for entry, i in state.entries {
		next[i] = first[entry.file] or_else -1
		first[entry.file] = i
		if replaced do by_name[strings.clone(entry.name, context.temp_allocator)] = i
	}
	Way :: enum {
		Same,
		Renamed,
		Replaced,
		New,
	}
	for &place in places do place = -1
	for way in Way do for f, n in found {
		if places[n] >= 0 do continue
		at := -1
		switch way {
		case .Same, .Renamed:
			for i := first[f.file] or_else -1; i >= 0 && at < 0; i = next[i] {
				if !state.entries[i].present && (way == .Renamed || state.entries[i].name == f.name) do at = i
			}
		case .Replaced:
			if i, known := by_name[f.name]; known && !state.entries[i].present && state.entries[i].name == f.name do at = i
		case .New:
			at = len(state.entries)
			append(&state.entries, Entry{})
		}
		if at < 0 do continue
		entry := &state.entries[at]
		if entry.name != f.name {
			delete(entry.name)
			entry.name = strings.clone(f.name)
		}
		entry.file, entry.directory, entry.present = f.file, f.directory, true
		places[n] = at
	}
	return places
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
		// All of them, as one that fails may leave some of it behind.
		for step in steps do for name in ([?]string{step.from, step.to}) {
			if name != "" do editor.note_written(s, _in(s.path, name))
		}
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
		listing, number, start := _mark(transmute([]u8)line)
		name := strings.trim_suffix(line[start:], "/")
		is_directory := len(name) < len(line) - start
		if name == "" && !is_directory do continue
		if start > 0 && listing != state.listing do return steps, fmt.tprintf("%s is a line of another listing: files are copied and moved only within one", name)
		if problem = _name_problem(s.path, name); problem != "" do return
		if taken[name] do return steps, fmt.tprintf("Two lines are named %s", name)
		taken[name] = true
		if start == 0 {
			append(&steps, Step{kind = .Create_Directory if is_directory else .Create, to = name})
			continue
		}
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
	trash, err := disk.trash_directory()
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
