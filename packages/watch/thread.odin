package watch

// The watching thread. A file that is replaced or removed takes its events
// with it, so the directory of every path is watched as well: it tells when a
// name appears. While that directory is missing, the nearest one above it is
// watched instead.

import "core:c"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"
import "tzt:disk"
import "tzt:events"
import "tzt:jobs"

// Changes are reported once nothing has happened for QUIET, but no later than
// LATEST after the first of them.
@(private)
QUIET :: 30 * time.Millisecond
@(private)
LATEST :: 300 * time.Millisecond

// Node is what a file system event points at.
@(private)
Node :: struct {
	fd:    posix.FD, // -1: none
	dirty: bool,
	moved: bool, // fd is no longer what the path names
}

@(private)
Entry :: struct {
	using node:  Node,
	path:        string,
	ticket:      u64,
	look:        Look,
	told:        bool, // look was reported
	directories: [2]^Directory, // of the path, and of the file when the path is a link
}

@(private)
Directory :: struct {
	using node: Node,
	path:       string,
	users:      int,
}

@(private)
Thread :: struct {
	core:        ^Core,
	entries:     map[string]^Entry, // keyed by the entry's own path
	directories: map[string]^Directory,
	waiting:     bool, // something is dirty
	quiet_at:    time.Tick,
	latest:      time.Tick,
}

@(private)
_work :: proc(job: ^jobs.Job, data: rawptr) {
	t := Thread{core = (^Core)(data)}
	defer {
		for _, entry in t.entries do _drop_entry(&t, entry)
		delete(t.entries)
		delete(t.directories)
	}
	for !jobs.cancelled(job) {
		_wait(&t)
		_obey(&t)
		if t.waiting && time.tick_diff(time.tick_now(), t.quiet_at) <= 0 do _look_again(&t)
		free_all(context.temp_allocator)
	}
}

// _wait sleeps until something changes, and only marks what did.
@(private)
_wait :: proc(t: ^Thread) {
	until: Maybe(time.Tick)
	if t.waiting do until = t.quiet_at
	buffer: [32]events.Event
	for event in events.wait(t.core.queue, buffer[:], until) {
		if event.filter != .VNode do continue
		node := (^Node)(event.udata)
		node.dirty = true
		if event.fflags.vnode & {.Delete, .Rename, .Revoke} != {} do node.moved = true
		now := time.tick_now()
		if !t.waiting do t.latest = time.tick_add(now, LATEST)
		t.waiting = true
		t.quiet_at = time.tick_add(now, QUIET)
		if time.tick_diff(t.latest, t.quiet_at) > 0 do t.quiet_at = t.latest
	}
}

@(private)
_obey :: proc(t: ^Thread) {
	sync.lock(&t.core.mutex)
	orders := t.core.orders
	t.core.orders = nil
	sync.unlock(&t.core.mutex)
	defer delete(orders)
	for order in orders {
		defer delete(order.path)
		if old := t.entries[order.path]; old != nil {
			delete_key(&t.entries, order.path)
			_drop_entry(t, old)
		}
		if order.ticket == 0 do continue
		entry := new(Entry)
		entry.fd = -1
		entry.path, entry.ticket = strings.clone(order.path), order.ticket
		t.entries[entry.path] = entry
		_look(t, entry)
	}
}

@(private)
_look_again :: proc(t: ^Thread) {
	t.waiting = false
	for _, entry in t.entries {
		for directory in entry.directories do if directory != nil && directory.dirty do entry.dirty = true
	}
	for _, directory in t.directories do directory.dirty = false
	for _, entry in t.entries do if entry.dirty do _look(t, entry)
}

// _look makes sure that the next change of entry will be noticed, and reports
// how it is when that is news. Watching comes before looking: what happens in
// between is seen, or an event is waiting.
@(private)
_look :: proc(t: ^Thread, entry: ^Entry) {
	entry.dirty = false
	_move_to(t, &entry.directories[0], _nearest(t, entry.path))
	link: posix.stat_t
	if posix.lstat(disk.c_path(entry.path), &link) == .OK {
		real := ""
		if posix.S_ISLNK(link.st_mode) {
			if resolved := posix.realpath(disk.c_path(entry.path)); resolved != nil {
				real = strings.clone_from(resolved, context.temp_allocator)
				posix.free(rawptr(resolved))
			}
		}
		// A link to nothing keeps the directory its file was in.
		if real != "" do _move_to(t, &entry.directories[1], _nearest(t, real))
		else if !posix.S_ISLNK(link.st_mode) do _move_to(t, &entry.directories[1], nil)
	}

	look := _open(t, entry)
	if entry.told && look == entry.look do return
	entry.look, entry.told = look, true
	report := new_clone(Report{strings.clone(entry.path), entry.ticket, look})
	if !jobs.post(t.core.job, report) do _free_report(report)
}

// _open follows the path to the file it names now and says how that is.
@(private)
_open :: proc(t: ^Thread, entry: ^Entry) -> (look: Look) {
	path := disk.c_path(entry.path)
	info: posix.stat_t
	if entry.fd >= 0 && !entry.moved && posix.stat(path, &info) == .OK {
		now := disk.identity(info)
		if now.device == entry.look.identity.device && now.inode == entry.look.identity.inode do return {exists = true, identity = now, readable = posix.access(path, {.R_OK}) == .OK}
	}
	if entry.fd >= 0 do posix.close(entry.fd)
	entry.moved = false
	entry.fd = _open_events(path)
	if entry.fd >= 0 {
		_register(t, entry)
		if posix.fstat(entry.fd, &info) == .OK do return {exists = true, identity = disk.identity(info), readable = posix.access(path, {.R_OK}) == .OK}
	}
	problem := posix.errno()
	if problem == .ENOENT || problem == .ENOTDIR do return {}
	look.problem = problem
	look.exists = posix.stat(path, &info) == .OK
	if look.exists do look.identity, look.readable = disk.identity(info), posix.access(path, {.R_OK}) == .OK
	return
}

@(private)
_drop_entry :: proc(t: ^Thread, entry: ^Entry) {
	for &directory in entry.directories do _move_to(t, &directory, nil)
	if entry.fd >= 0 do posix.close(entry.fd)
	delete(entry.path)
	free(entry)
}

// _nearest returns the directory of path, or the nearest one above it that
// exists, held for the caller.
@(private)
_nearest :: proc(t: ^Thread, path: string) -> ^Directory {
	TRIES :: 8 // directories may come and go as fast as they are looked for
	for _ in 0 ..< TRIES {
		missing := ""
		for at := filepath.dir(path); ; at = filepath.dir(at) {
			directory := _hold(t, at)
			if directory == nil {
				if at == "/" do return nil
				missing = at
				continue
			}
			// The one below may have been made just before this one was watched.
			info: posix.stat_t
			if missing == "" || posix.stat(disk.c_path(missing), &info) != .OK do return directory
			_move_to(t, &directory, nil)
			break
		}
	}
	return nil
}

@(private)
_hold :: proc(t: ^Thread, path: string) -> ^Directory {
	known := t.directories[path]
	if known != nil && !known.moved {
		known.users += 1
		return known
	}
	// The users of one that moved let go of it when they look again.
	if known != nil do delete_key(&t.directories, path)
	fd := _open_events(disk.c_path(path))
	if fd < 0 do return nil
	directory := new(Directory)
	directory.fd, directory.users = fd, 1
	directory.path = strings.clone(path)
	_register(t, directory)
	t.directories[directory.path] = directory
	return directory
}

// _move_to lets go of the directory in slot and puts to there.
@(private)
_move_to :: proc(t: ^Thread, slot: ^^Directory, to: ^Directory) {
	old := slot^
	slot^ = to
	if old == nil do return
	old.users -= 1
	if old.users > 0 do return
	if t.directories[old.path] == old do delete_key(&t.directories, old.path)
	posix.close(old.fd)
	delete(old.path)
	free(old)
}

@(private)
_register :: proc(t: ^Thread, node: ^Node) {
	event := events.Event{ident = uintptr(node.fd), filter = .VNode, flags = {.Add, .Clear}, udata = node}
	event.fflags.vnode = {.Delete, .Write, .Extend, .Attrib, .Rename, .Revoke}
	events.add(t.core.queue, event)
}

// _open_events opens path for its events only: that neither keeps a disk from
// being ejected nor waits for the other end of a pipe.
@(private)
_open_events :: proc(path: cstring) -> posix.FD {
	EVTONLY :: 0x8000
	flags := transmute(c.int)posix.O_Flags{.CLOEXEC, .NONBLOCK} | EVTONLY
	return posix.open(path, transmute(posix.O_Flags)flags)
}
