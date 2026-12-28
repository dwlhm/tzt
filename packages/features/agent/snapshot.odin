package agent

// What the files of a repository were before a turn and after it, kept as git
// objects. They are put together in an index of our own: the index, HEAD, refs,
// stash and files of the person are only read.
//
// The bytes are taken as they are. `git add` would send them through filters
// and change line breaks, and then a file could not be put back as it was.
//
// All of this runs on a job's thread.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"

// FILE_MAX is the largest file that is kept.
@(private)
FILE_MAX :: 64 * 1024 * 1024

// TRIES is how often a snapshot starts over because files came and went.
@(private)
TRIES :: 3

@(private)
IGNORED :: "it is ignored"

@(private)
Stamp :: struct {
	identity: disk.Identity,
	changed:  posix.timespec, // cannot be set back, unlike the time of the text
	mode:     posix.mode_t,
}

@(private)
Entry :: struct {
	stamp: Stamp,
	oid:   string,
}

// Snapshot is the newest one of a repository. It knows every file, so that the
// next one reads only what changed.
@(private)
Snapshot :: struct {
	root:      string,
	tree:      string,
	files:     map[string]Entry, // by path from the root
	uncovered: map[string]string, // paths that are there but not in it, and why; "x/": all of x
}

// Side is a file before or after a turn. oid "": there was none.
@(private)
Side :: struct {
	oid:  string,
	mode: posix.mode_t,
}

@(private)
Change :: struct {
	path:   string,
	before: Side,
	after:  Side,
}

@(private)
_free_snapshot :: proc(s: ^Snapshot) {
	delete(s.root)
	delete(s.tree)
	for path, entry in s.files {
		delete(path)
		delete(entry.oid)
	}
	delete(s.files)
	for path in s.uncovered do delete(path)
	delete(s.uncovered)
	s^ = {}
}

@(private)
_free_changes :: proc(changes: []Change) {
	for change in changes {
		delete(change.path)
		delete(change.before.oid)
		delete(change.after.oid)
	}
	delete(changes)
}

@(private)
_stamp :: proc(info: posix.stat_t) -> Stamp {
	return {disk.identity(info), info.st_ctim, info.st_mode}
}

// File_Id is the same for all names of a file, whatever is written to it.
@(private)
File_Id :: struct {
	device: posix.dev_t,
	inode:  posix.ino_t,
}

@(private)
_file_id :: proc(info: posix.stat_t) -> File_Id {
	return {info.st_dev, info.st_ino}
}

@(private)
_mode_bits :: proc(mode: posix.mode_t) -> posix.mode_t {
	return mode & posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH, .ISUID, .ISGID, .ISVXT}
}

@(private)
_is_link :: proc(mode: posix.mode_t) -> bool {
	return posix.S_ISLNK(mode)
}

// _git runs git without hooks, and without what the environment says about
// another repository. index "": the person's own, which nothing here writes.
@(private)
_git :: proc(root, index: string, arguments: []string, input := "") -> disk.Process_Result {
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, "env", "-u", "GIT_DIR", "-u", "GIT_WORK_TREE", "-u", "GIT_PREFIX", "-u", "GIT_OBJECT_DIRECTORY", "-u", "GIT_INDEX_FILE")
	append(&argv, "GIT_OPTIONAL_LOCKS=0")
	if index != "" do append(&argv, fmt.tprintf("GIT_INDEX_FILE=%s", index))
	append(&argv, "git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.splitIndex=false")
	append(&argv, "-c", "core.quotePath=false", "-c", "diff.suppressBlankEmpty=false")
	append(&argv, ..arguments)
	return disk.run_command(argv[:], root, input)
}

// _git_text returns what git writes, temporary, or the problem, allocated.
@(private)
_git_text :: proc(root, index: string, arguments: []string, input := "") -> (text: string, problem: string) {
	result := _git(root, index, arguments, input)
	defer disk.free_process_result(&result)
	if !result.ok do return "", strings.clone("git could not be run")
	if result.exit_code != 0 {
		first, _, _ := strings.partition(strings.trim_space(string(result.stderr)), "\n")
		return "", strings.clone(first) if first != "" else fmt.aprintf("git %s ended with exit code %d", arguments[0], result.exit_code)
	}
	return strings.clone(string(result.stdout), context.temp_allocator), ""
}

// _find_root returns the repository that directory is in.
@(private)
_find_root :: proc(directory: string) -> (root: string, problem: string) {
	text: string
	text, problem = _git_text(directory, "", {"rev-parse", "--show-toplevel"})
	if problem != "" do return
	real, ok := disk.real_path(strings.trim_suffix(text, "\n"))
	if text == "" || !ok do return "", strings.clone("this is not a git working tree")
	return strings.clone(real), ""
}

@(private)
Compared :: struct {
	changes: []Change, // in the order of their names
	unknown: []string, // what cannot be told, as lines for people
}

// _take makes a new snapshot in place of the old one, which stays when there
// is a problem. compared, if not nil, gets what differs between the two.
@(private)
_take :: proc(old: ^Snapshot, directory: string, cancelled: ^bool, compared: ^Compared) -> (problem: string) {
	root := old.root
	if root == "" {
		root, problem = _find_root(directory)
		if problem != "" do return
		old.root = root
	}
	place: string
	place, problem = _own_directory()
	if problem != "" do return
	defer os.remove_all(place)
	for try := 1; ; try += 1 {
		if sync.atomic_load(cancelled) do return strings.clone("cancelled")
		new: Snapshot
		again: bool
		problem, again = _fill(&new, old, root, place, cancelled)
		if problem == "" {
			if compared != nil do compared.changes, compared.unknown = _compare(old, &new)
			_free_snapshot(old)
			old^ = new
			return
		}
		_free_snapshot(&new)
		if !again || try == TRIES do return
		delete(problem)
	}
}

@(private)
Wanted :: struct {
	path: string, // as in Snapshot.files
	file: string, // what git is to read
}

// _fill reads the files into new. place is an empty directory of our own.
@(private)
_fill :: proc(new, old: ^Snapshot, root, place: string, cancelled: ^bool) -> (problem: string, again: bool) {
	names, ignored: string
	names, problem = _git_text(root, "", {"ls-files", "-z", "--cached", "--others", "--exclude-standard"})
	if problem != "" do return
	ignored, problem = _git_text(root, "", {"ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"})
	if problem != "" do return

	wanted := make([dynamic]Wanted, context.temp_allocator)
	directories := make(map[string]bool, context.temp_allocator)
	_leave_out_ignored(new, ignored)
	seen := make(map[File_Id]string, context.temp_allocator)
	for path in strings.split_iterator(&names, "\x00") {
		if !_reached(root, path, &directories) do continue
		problem = _look_at(new, old, root, path, place, &wanted, &seen)
		if problem != "" do return
	}
	// What was in the last one still is, even if it is ignored by now.
	for path in old.files {
		if !_reached(root, path, &directories) do continue
		problem = _look_at(new, old, root, path, place, &wanted, &seen)
		if problem != "" do return
	}
	if sync.atomic_load(cancelled) do return strings.clone("cancelled"), false

	if len(wanted) > 0 {
		list := strings.builder_make(context.temp_allocator)
		for entry in wanted do fmt.sbprintf(&list, "%s\n", entry.file)
		oids: string
		oids, problem = _git_text(root, "", {"hash-object", "-w", "--no-filters", "--stdin-paths"}, strings.to_string(list))
		if problem != "" do return problem, true // a file is gone since
		count := 0
		for oid in strings.split_lines_iterator(&oids) {
			if count == len(wanted) do break
			entry := &new.files[wanted[count].path]
			entry.oid = strings.clone(oid)
			count += 1
		}
		if count != len(wanted) do return strings.clone("git did not read every file"), true
	}
	if sync.atomic_load(cancelled) do return strings.clone("cancelled"), false

	index := fmt.tprintf("%s/index", place)
	list := strings.builder_make(context.temp_allocator)
	for path, entry in new.files do fmt.sbprintf(&list, "%s %s\t%s\x00", _git_mode(entry.stamp.mode), entry.oid, path)
	_, problem = _git_text(root, index, {"update-index", "-z", "--index-info"}, strings.to_string(list))
	if problem != "" do return
	tree: string
	tree, problem = _git_text(root, index, {"write-tree"})
	if problem != "" do return
	new.tree = strings.clone(strings.trim_space(tree))
	new.root = strings.clone(root)
	return
}

// _reached tells whether path is really below root: git goes on naming what it
// knew in a directory that has become a link.
@(private)
_reached :: proc(root, path: string, known: ^map[string]bool) -> bool {
	at := strings.last_index_byte(strings.trim_suffix(path, "/"), '/')
	if at < 0 do return true
	directory := path[:at]
	if reached, ok := known[directory]; ok do return reached
	info, there := disk.look(_full(root, directory))
	reached := (!there || posix.S_ISDIR(info.st_mode)) && _reached(root, directory, known)
	known[directory] = reached
	return reached
}

@(private)
_git_mode :: proc(mode: posix.mode_t) -> string {
	if _is_link(mode) do return "120000"
	return "100755" if .IXUSR in mode else "100644"
}

// _own_directory makes a new directory that only we can read.
@(private)
_own_directory :: proc() -> (path: string, problem: string) {
	@(static) made: u64
	base := disk.state_dir("agent")
	if !_make_directories(base) do return "", fmt.aprintf("%s could not be made", base)
	path = fmt.tprintf("%s/%d-%d", base, posix.getpid(), sync.atomic_add(&made, 1))
	os.remove_all(path) // left behind by a process with this number
	if posix.mkdir(disk.c_path(path), {.IRUSR, .IWUSR, .IXUSR}) != .OK do return "", disk.problem(path)
	return
}

@(private)
_leave_out :: proc(s: ^Snapshot, path, why: string) {
	if path == "" || path in s.uncovered do return
	s.uncovered[strings.clone(path)] = why
}

// _leave_out_ignored takes the list of git. That names a directory in which
// all is ignored as "x/", but also one that has nothing but ignored files
// left; then the files are named too, and only they are ignored.
@(private)
_leave_out_ignored :: proc(s: ^Snapshot, list: string) {
	open := make(map[string]bool, context.temp_allocator)
	rest := list
	for path in strings.split_iterator(&rest, "\x00") {
		for i := len(path) - 2; i >= 0; i -= 1 do if path[i] == '/' {
			if path[:i + 1] in open do break
			open[path[:i + 1]] = true
		}
	}
	rest = list
	for path in strings.split_iterator(&rest, "\x00") do if path not_in open do _leave_out(s, path, IGNORED)
}

// _other_spelling tells whether path only leads to the file info is about
// because the disk takes it for first, as with a name in other case. Both may
// also be names of the file.
@(private)
_other_spelling :: proc(root, path, first: string, info: posix.stat_t) -> bool {
	if info.st_nlink == 1 do return true
	if !strings.equal_fold(path, first) do return false
	for at := len(path); at > 0; at = strings.last_index_byte(path[:at], '/') {
		full := _full(root, path[:at])
		entries, err := os.read_all_directory_by_path(filepath.dir(full), context.temp_allocator)
		if err != nil do return false
		listed := false
		for entry in entries do listed ||= entry.name == filepath.base(full)
		if !listed do return true
	}
	return false
}

// _look_at puts the file at path into new, with its object if it is the one
// that old has. The others are wanted. seen has the names of the files so far.
@(private)
_look_at :: proc(new, old: ^Snapshot, root, path, place: string, wanted: ^[dynamic]Wanted, seen: ^map[File_Id]string) -> (problem: string) {
	if path == "" || path in new.files do return
	if strings.has_suffix(path, "/") {
		_leave_out(new, path, "it is a repository of its own")
		return
	}
	full := _full(root, path)
	info, there := disk.look(full)
	if !there {
		// Only a name with nothing behind it may count as no file.
		if errno := posix.errno(); errno != .ENOENT && errno != .ENOTDIR do _leave_out(new, path, "it cannot be read")
		return
	}
	entry := Entry{stamp = _stamp(info)}
	if !posix.S_ISDIR(info.st_mode) {
		id := _file_id(info)
		if first, twice := seen[id]; twice && _other_spelling(root, path, first, info) do return
		seen[id] = path
	}
	if known, ok := old.files[path]; ok && known.stamp == entry.stamp {
		entry.oid = strings.clone(known.oid)
		new.files[strings.clone(path)] = entry
		return
	}
	file := full
	switch {
	case posix.S_ISDIR(info.st_mode):
		// git knows it as a file, so it is a submodule, or became a directory.
		if _, own := disk.look(fmt.tprintf("%s/.git", full)); own do _leave_out(new, fmt.tprintf("%s/", path), "it is a submodule")
		return
	case strings.index_any(path, "\r\n") >= 0: // git cuts both off in a list of files
		_leave_out(new, path, "its name has a line break")
		return
	case _is_link(info.st_mode):
		target, ok := _link_target(full)
		if !ok {
			_leave_out(new, path, "it cannot be read")
			return
		}
		file = fmt.tprintf("%s/link-%d", place, len(wanted))
		if err := os.write_entire_file(file, transmute([]u8)target); err != nil do return fmt.aprintf("%s: %v", file, err)
	case !posix.S_ISREG(info.st_mode):
		_leave_out(new, path, "it is no file")
		return
	case info.st_size > FILE_MAX:
		_leave_out(new, path, "it is larger than 64 MiB")
		return
	case posix.access(disk.c_path(full), {.R_OK}) != .OK:
		_leave_out(new, path, "it cannot be read")
		return
	}
	key := strings.clone(path)
	new.files[key] = entry
	append(wanted, Wanted{key, file})
	return
}

@(private)
_link_target :: proc(path: string) -> (target: string, ok: bool) {
	buffer := make([]u8, posix.PATH_MAX, context.temp_allocator)
	size := posix.readlink(disk.c_path(path), raw_data(buffer), len(buffer))
	if size < 0 do return "", false
	return string(buffer[:size]), true
}

// _why_left_out tells why path, a file or directory, is not in s although it is
// there.
@(private)
_why_left_out :: proc(s: ^Snapshot, path: string) -> (why: string, ok: bool) {
	if why, ok = s.uncovered[path]; ok do return
	return s.uncovered[fmt.tprintf("%s/", path)]
}

// _why_uncovered tells why path is not in s although it may be there.
@(private)
_why_uncovered :: proc(s: ^Snapshot, path: string) -> (why: string, ok: bool) {
	for c, i in transmute([]u8)path {
		if c != '/' do continue
		if why, ok = s.uncovered[path[:i + 1]]; ok do return
	}
	return _why_left_out(s, path)
}

// _compare returns what became of the files of before, in the order of their
// names, and what cannot be told, as lines for people.
@(private)
_compare :: proc(before, after: ^Snapshot) -> (changes: []Change, unknown: []string) {
	found := make([dynamic]Change)
	untold := make([dynamic]string)
	for path, old in before.files {
		new, there := after.files[path]
		if !there {
			// after was made by looking for each of these, so one that is not
			// left out by its own name is gone, whatever is ignored around it.
			if why, uncovered := _why_left_out(after, path); uncovered {
				append(&untold, fmt.aprintf("%s: %s now", path, why))
				continue
			}
		}
		if there && new.oid == old.oid && new.stamp.mode == old.stamp.mode do continue
		change := Change{path = strings.clone(path), before = {strings.clone(old.oid), old.stamp.mode}}
		if there do change.after = {strings.clone(new.oid), new.stamp.mode}
		append(&found, change)
	}
	for path, new in after.files {
		if path in before.files do continue
		if why, uncovered := _why_uncovered(before, path); uncovered {
			append(&untold, fmt.aprintf("%s: before the turn %s", path, why))
			continue
		}
		append(&found, Change{path = strings.clone(path), after = {strings.clone(new.oid), new.stamp.mode}})
	}
	for entry, why in after.uncovered {
		path := strings.trim_suffix(entry, "/")
		if why == IGNORED || path in before.files do continue
		if _, known := _why_uncovered(before, path); known do continue
		append(&untold, fmt.aprintf("%s: new, but %s", entry, why))
	}
	slice.sort_by(found[:], proc(a, b: Change) -> bool {return a.path < b.path})
	slice.sort(untold[:])
	return found[:], untold[:]
}

// _read_objects returns the bytes of objects, in order, temporary.
@(private)
_read_objects :: proc(root: string, oids: []string) -> (contents: [][]u8, problem: string) {
	contents = make([][]u8, len(oids), context.temp_allocator)
	if len(oids) == 0 do return
	list := strings.join(oids, "\n", context.temp_allocator)
	text: string
	text, problem = _git_text(root, "", {"cat-file", "--batch"}, fmt.tprintf("%s\n", list))
	if problem != "" do return
	for oid, i in oids {
		header, _, rest := strings.partition(text, "\n")
		fields := strings.fields(header, context.temp_allocator)
		size := -1
		if len(fields) == 3 && fields[0] == oid && fields[1] == "blob" do size = _number(fields[2])
		if size < 0 || len(rest) < size + 1 do return nil, strings.clone("the snapshot is not in the repository any more")
		contents[i] = transmute([]u8)rest[:size]
		text = rest[size + 1:]
	}
	return
}

@(private)
_number :: proc(text: string) -> int {
	n := 0
	for c in transmute([]u8)text {
		if c < '0' || c > '9' || n > 1 << 50 do return -1
		n = n * 10 + int(c - '0')
	}
	return n if text != "" else -1
}
