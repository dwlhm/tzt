package file

// Regular files as documents. Saving never leaves a half-written file: the
// text goes to a new file next to the old one, which then takes its name.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sys/darwin"
import "core:sys/posix"
import "tzt:diff"
import "tzt:disk"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

@(private)
READ_SIZE :: 64 * 1024

@(private)
State :: struct {
	exists:         bool,
	identity:       disk.Identity,
	no_final_break: bool, // the file was read without a final newline
}

// READ_TRIES is how often a file that changes under the reader is read before
// it is shown as it is.
@(private)
READ_TRIES :: 3

add :: proc(e: ^editor.Editor) -> ^Files {
	append(&e.sources, editor.Source{load = load, save = save, forget = forget, stamp = stamp})
	return _add_outside(e)
}

@(private)
stamp :: proc(raw: rawptr) -> u64 {
	state := (^State)(raw)
	return disk.stamp(state.identity) if state != nil && state.exists else 0
}

@(private)
forget :: proc(state: rawptr) {
	free((^State)(state))
}

@(private)
load :: proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
	// O_NONBLOCK: opening a pipe must not wait for a writer.
	fd := posix.open(disk.c_path(path), {.NONBLOCK, .CLOEXEC})
	if fd < 0 {
		if posix.errno() == .ENOENT {
			out.state = new(State)
			out.absent = true
			out.message = fmt.aprintf("%s: new file", filepath.base(path))
			return .Loaded
		}
		out.message = disk.problem(filepath.base(path))
		return .Failed
	}
	defer posix.close(fd)

	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK {
		out.message = disk.problem(filepath.base(path))
		return .Failed
	}
	if !posix.S_ISREG(info.st_mode) {
		out.message = fmt.aprintf("%s: not a regular file", path)
		return .Failed
	}
	text: ^rope.Node
	for try := 1; ; try += 1 {
		ok: bool
		text, ok = _read(fd, &out.pool)
		after: posix.stat_t
		if ok do ok = posix.fstat(fd, &after) == .OK
		if !ok {
			out.message = disk.problem(filepath.base(path))
			rope.release(&out.pool, text)
			return .Failed
		}
		if disk.identity(after) == disk.identity(info) do break
		// It was written meanwhile, so this may be half of the old text and half
		// of the new one.
		if out.again {
			out.message = fmt.aprintf("%s is still being written", filepath.base(path))
			rope.release(&out.pool, text)
			return .Failed
		}
		// Something that never stops growing can still be opened. It keeps the
		// identity from before, so saving it is refused until it is read again.
		if try == READ_TRIES do break
		rope.release(&out.pool, text)
		info = after
		if posix.lseek(fd, 0, .SET) != 0 {
			out.message = disk.problem(filepath.base(path))
			return .Failed
		}
	}
	out.text = text
	out.state = new_clone(State{exists = true, identity = disk.identity(info), no_final_break = diff.lacks_final_break(text)})
	out.message = _summary(path, out.text)
	return .Loaded
}

// _read returns everything from fd to its end. It goes into the rope piece by
// piece, so a large file is never in memory twice. On failure errno tells why.
@(private)
_read :: proc(fd: posix.FD, pool: ^rope.Pool) -> (text: ^rope.Node, ok: bool) {
	piece := make([]u8, READ_SIZE)
	defer delete(piece)
	b: rope.Builder
	rope.builder_init(&b, pool)
	for {
		got := posix.read(fd, raw_data(piece), len(piece))
		if got == 0 do return rope.builder_finish(&b), true
		if got < 0 {
			problem := posix.errno()
			if problem == .EINTR do continue
			rope.release(pool, rope.builder_finish(&b))
			posix.errno(problem)
			return nil, false
		}
		rope.builder_append(&b, piece[:got])
	}
}

@(private)
save :: proc(s: ^editor.Save) -> editor.Save_Status {
	state := (^State)(s.state)
	if state == nil {
		state = new(State)
		s.state = state
	}
	// Write through a symbolic link to the file it names.
	path := s.path
	if resolved := posix.realpath(disk.c_path(path)); resolved != nil {
		path = strings.clone(string(resolved), context.temp_allocator)
		posix.free(rawptr(resolved))
	}

	info: posix.stat_t
	exists := posix.stat(disk.c_path(path), &info) == .OK
	if !exists && posix.errno() != .ENOENT {
		s.message = disk.problem(filepath.base(path))
		return .Failed
	}
	if exists && !posix.S_ISREG(info.st_mode) {
		s.message = fmt.aprintf("%s: not a regular file", path)
		return .Failed
	}
	if refusal := _refusal(state, exists, info); refusal != "" && !s.force {
		s.message = fmt.aprintf("%s %s (:w! saves anyway)", filepath.base(path), refusal)
		return .Failed
	}

	if s.message = _replace(s, state, path, exists, &info); s.message != "" do return .Failed
	state.exists = true
	state.identity = disk.identity(info)
	s.message = _summary(path, s.text)
	return .Saved
}

@(private)
_refusal :: proc(state: ^State, exists: bool, now: posix.stat_t) -> string {
	switch {
	case exists && !state.exists:
		return "already exists"
	case !exists && state.exists:
		return "was removed outside the editor"
	case exists && disk.identity(now) != state.identity:
		return "was changed outside the editor"
	case exists && now.st_nlink > 1:
		return "has other hard links, which would keep the old text"
	}
	return ""
}

// _replace puts the text at path and returns the problem, or "". info
// becomes the new file's.
@(private)
_replace :: proc(s: ^editor.Save, state: ^State, path: string, exists: bool, info: ^posix.stat_t) -> string {
	dir := filepath.dir(path)
	temporary := fmt.tprintf("%s/.tzt-%d-%x", dir, posix.getpid(), uintptr(s))
	c_temporary := disk.c_path(temporary)
	fd := posix.open(c_temporary, {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH})
	if fd < 0 do return disk.problem(filepath.base(dir))
	placed := false
	defer {
		posix.close(fd)
		if !placed do posix.unlink(c_temporary)
	}

	if exists && darwin.copyfile(disk.c_path(path), c_temporary, nil, darwin.COPYFILE_METADATA) != 0 && !s.force {
		return disk.problem("Keeping permissions (:w! saves without)")
	}
	size := rope.length(s.text)
	for at := 0; at < size; {
		chunk, start := rope.chunk_at(s.text, at)
		if !disk.write_all(fd, chunk[at - start:]) do return disk.problem(filepath.base(path))
		at = start + len(chunk)
	}
	if !state.no_final_break && diff.lacks_final_break(s.text) {
		if !disk.write_all(fd, {'\n'}) do return disk.problem(filepath.base(path))
	}
	if !disk.sync(fd) do return disk.problem(filepath.base(path))
	// Writing and syncing took a while: look again before the old file goes.
	if !s.force {
		now: posix.stat_t
		still := posix.stat(disk.c_path(path), &now) == .OK
		if refusal := _refusal(state, still, now); refusal != "" {
			return fmt.aprintf("%s %s (:w! saves anyway)", filepath.base(path), refusal)
		}
	}
	if posix.rename(c_temporary, disk.c_path(path)) != 0 do return disk.problem(filepath.base(path))
	placed = true
	if posix.fstat(fd, info) != .OK do return disk.problem(filepath.base(path))

	// The rename itself must survive a power cut too.
	if dir_fd := posix.open(disk.c_path(dir), {.CLOEXEC}); dir_fd >= 0 {
		disk.sync(dir_fd)
		posix.close(dir_fd)
	}
	return ""
}

@(private)
_summary :: proc(path: string, text: ^rope.Node) -> string {
	return fmt.aprintf("%s: %d lines, %d bytes", filepath.base(path), layout.last_line(text) + 1, rope.length(text))
}
