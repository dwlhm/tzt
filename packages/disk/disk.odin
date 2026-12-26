package disk

// What every source needs from the file system beyond core:sys/posix.

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/darwin"
import "core:sys/posix"

foreign import libc "system:System.framework"

@(default_calling_convention = "c")
foreign libc {
	renamex_np :: proc(from, to: cstring, flags: c.uint) -> c.int ---
}

@(private)
RENAME_EXCL :: 0x4

// Identity tells whether a file is still the one that was read.
Identity :: struct {
	device:   posix.dev_t,
	inode:    posix.ino_t,
	size:     posix.off_t,
	modified: posix.timespec,
}

identity :: proc(s: posix.stat_t) -> Identity {
	return {s.st_dev, s.st_ino, s.st_size, s.st_mtim}
}

// rename_exclusive never replaces what is at to.
rename_exclusive :: proc(from, to: string) -> bool {
	return renamex_np(c_path(from), c_path(to), RENAME_EXCL) == 0
}

// copy_exclusive copies a file, link or whole directory with its metadata, and
// never replaces what is at to.
copy_exclusive :: proc(from, to: string) -> bool {
	flags := darwin.COPYFILE_ALL + {.RECURSIVE, .EXCL, .NOFOLLOW_SRC}
	return darwin.copyfile(c_path(from), c_path(to), nil, flags) == 0
}

@(private)
F_FULLFSYNC :: posix.FCNTL_Cmd(51)

// sync returns once the file is on the disk itself. Plain fsync leaves it in
// the drive's own cache on macOS; some file systems only have that one.
sync :: proc(fd: posix.FD) -> bool {
	return posix.fcntl(fd, F_FULLFSYNC) != -1 || posix.fsync(fd) == .OK
}

// look returns what is at path itself, without following a link.
look :: proc(path: string) -> (info: posix.stat_t, ok: bool) {
	ok = posix.lstat(c_path(path), &info) == .OK
	return
}

// c_path is valid until the thread's temporary memory is freed.
c_path :: proc(path: string) -> cstring {
	return strings.clone_to_cstring(path, context.temp_allocator)
}

// problem describes the last failed call, allocated with context.allocator.
problem :: proc(doing: string) -> string {
	return fmt.aprintf("%s: %s", doing, posix.strerror(posix.errno()))
}

// atomic_write replaces path via a temporary sibling file, fsync, and rename.
// Returns "" on success, or an allocated error description.
atomic_write :: proc(path: string, bytes: []u8, tag: string) -> string {
	tmp := fmt.tprintf("%s/.tzt-%s-%d", filepath.dir(path), tag, posix.getpid())
	c_tmp := c_path(tmp)
	fd := posix.open(c_tmp, {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IROTH})
	if fd < 0 do return problem(filepath.base(path))
	ok := true
	rest := bytes
	for len(rest) > 0 {
		n := posix.write(fd, raw_data(rest), len(rest))
		if n < 0 {
			if posix.errno() == .EINTR do continue
			ok = false
			break
		}
		if n == 0 {
			ok = false
			break
		}
		rest = rest[n:]
	}
	if ok do ok = sync(fd)
	posix.close(fd)
	if !ok || posix.rename(c_tmp, c_path(path)) != 0 {
		posix.unlink(c_tmp)
		return problem(filepath.base(path))
	}
	return ""
}

// trash_directory creates a unique directory under XDG_STATE_HOME/tzt/trash
// for items removed by a save.
trash_directory :: proc() -> (path, err_msg: string) {
	state := os.get_env("XDG_STATE_HOME", context.temp_allocator)
	if state == "" {
		home := strings.trim_suffix(os.get_env("HOME", context.temp_allocator), "/")
		state = fmt.tprintf("%s/.local/state", home)
	}
	now: posix.timespec
	posix.clock_gettime(.REALTIME, &now)
	path = fmt.tprintf("%s/tzt/trash/%d-%d", strings.trim_suffix(state, "/"), i64(now.tv_sec), now.tv_nsec)
	if err := os.make_directory_all(path); err != nil do return "", fmt.aprintf("%s: %v", path, err)
	return path, ""
}

Process_Result :: struct {
	stdout:    []u8,
	stderr:    []u8,
	exit_code: int,
	ok:        bool,
}

free_process_result :: proc(r: ^Process_Result) {
	delete(r.stdout)
	delete(r.stderr)
}

// run_command executes argv directly (no shell), optionally feeds stdin_data,
// and captures stdout and stderr.
run_command :: proc(argv: []string, cwd := "", stdin_data := "") -> Process_Result {
	if len(argv) == 0 do return {}

	in_r, in_w: ^os.File
	if len(stdin_data) > 0 {
		err: os.Error
		in_r, in_w, err = os.pipe()
		if err != nil do return {}
	}
	out_r, out_w, err_out := os.pipe()
	if err_out != nil {
		if in_r != nil { os.close(in_r); os.close(in_w) }
		return {}
	}
	err_r, err_w, err_err := os.pipe()
	if err_err != nil {
		if in_r != nil { os.close(in_r); os.close(in_w) }
		os.close(out_r); os.close(out_w)
		return {}
	}

	proc_h, start_err := os.process_start({
		working_dir = cwd,
		command     = argv,
		stdin       = in_r,
		stdout      = out_w,
		stderr      = err_w,
	})
	if in_r != nil do os.close(in_r)
	os.close(out_w)
	os.close(err_w)
	if start_err != nil {
		if in_w != nil do os.close(in_w)
		os.close(out_r)
		os.close(err_r)
		return {}
	}

	if in_w != nil {
		rest := transmute([]u8)stdin_data
		for len(rest) > 0 {
			n, werr := os.write(in_w, rest)
			if werr != nil || n <= 0 do break
			rest = rest[n:]
		}
		os.close(in_w)
	}

	stdout_buf := _read_pipe(out_r)
	os.close(out_r)
	stderr_buf := _read_pipe(err_r)
	os.close(err_r)

	pstate, werr := os.process_wait(proc_h)
	if werr != nil {
		delete(stdout_buf)
		delete(stderr_buf)
		return {}
	}
	return {stdout = stdout_buf, stderr = stderr_buf, exit_code = pstate.exit_code, ok = true}
}

@(private)
_read_pipe :: proc(f: ^os.File) -> []u8 {
	out := make([dynamic]u8)
	chunk: [4096]u8 = ---
	for {
		n, err := os.read(f, chunk[:])
		if n > 0 do append(&out, ..chunk[:n])
		if err != nil || n == 0 do break
	}
	return out[:]
}
