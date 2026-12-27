package disk

// What every source needs from the file system beyond core:sys/posix.

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import csync "core:sync"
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

@(private)
F_SETNOSIGPIPE :: posix.FCNTL_Cmd(73)

@(private)
tmp_seq: u64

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

// write_all writes every byte to fd, retrying on EINTR.
write_all :: proc(fd: posix.FD, bytes: []u8) -> bool {
	for rest := bytes; len(rest) > 0; {
		n := posix.write(fd, raw_data(rest), len(rest))
		if n < 0 {
			if posix.errno() == .EINTR do continue
			return false
		}
		if n == 0 do return false
		rest = rest[n:]
	}
	return true
}

// atomic_write replaces path via a temporary sibling file, fsync, and rename.
// Preserves existing file permissions/metadata when path already exists.
// Returns "" on success, or an allocated error description.
atomic_write :: proc(path: string, bytes: []u8, tag: string) -> string {
	seq := csync.atomic_add(&tmp_seq, 1)
	tmp := fmt.tprintf("%s/.tzt-%s-%d-%d", filepath.dir(path), tag, posix.getpid(), seq)
	c_tmp := c_path(tmp)
	c_dst := c_path(path)

	existing: posix.stat_t
	exists := posix.lstat(c_dst, &existing) == .OK
	if !exists && posix.errno() != .ENOENT do return problem(filepath.base(path))

	mode := posix.mode_t{.IRUSR, .IWUSR} if exists else posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH}
	fd := posix.open(c_tmp, {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, mode)
	if fd < 0 do return problem(filepath.base(path))
	ok := true
	if exists && darwin.copyfile(c_dst, c_tmp, nil, darwin.COPYFILE_METADATA) != 0 {
		ok = false
	}
	if ok do ok = write_all(fd, bytes)
	if ok do ok = sync(fd)
	posix.close(fd)
	if !ok || posix.rename(c_tmp, c_dst) != 0 {
		posix.unlink(c_tmp)
		return problem(filepath.base(path))
	}
	return ""
}

// state_dir returns XDG_STATE_HOME/tzt/<sub> (falling back to ~/.local/state).
state_dir :: proc(sub: string, allocator := context.temp_allocator) -> string {
	state := os.get_env("XDG_STATE_HOME", context.temp_allocator)
	if state == "" {
		home := strings.trim_suffix(os.get_env("HOME", context.temp_allocator), "/")
		state = fmt.tprintf("%s/.local/state", home)
	}
	return fmt.aprintf("%s/tzt/%s", strings.trim_suffix(state, "/"), sub, allocator = allocator)
}

// config_path resolves env_var if set, otherwise XDG_CONFIG_HOME/tzt/rel or
// HOME/.config/tzt/rel.
config_path :: proc(env_var, rel: string, allocator := context.temp_allocator) -> (string, bool) {
	if env_var != "" {
		if v := os.get_env(env_var, context.temp_allocator); v != "" {
			return strings.clone(v, allocator), true
		}
	}
	if xdg := os.get_env("XDG_CONFIG_HOME", context.temp_allocator); xdg != "" {
		return fmt.aprintf("%s/tzt/%s", strings.trim_suffix(xdg, "/"), rel, allocator = allocator), true
	}
	if home := os.get_env("HOME", context.temp_allocator); home != "" {
		return fmt.aprintf("%s/.config/tzt/%s", strings.trim_suffix(home, "/"), rel, allocator = allocator), true
	}
	return "", false
}

// trash_directory creates a unique directory under XDG_STATE_HOME/tzt/trash
// for items removed by a save.
trash_directory :: proc() -> (path, err_msg: string) {
	now: posix.timespec
	posix.clock_gettime(.REALTIME, &now)
	path = fmt.tprintf("%s/%d-%d", state_dir("trash"), i64(now.tv_sec), now.tv_nsec)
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
		in_fd := posix.FD(os.fd(in_w))
		posix.fcntl(in_fd, .SETFL, posix.O_Flags{.NONBLOCK})
		posix.fcntl(in_fd, F_SETNOSIGPIPE, c.int(1))
	}
	posix.fcntl(posix.FD(os.fd(out_r)), .SETFL, posix.O_Flags{.NONBLOCK})
	posix.fcntl(posix.FD(os.fd(err_r)), .SETFL, posix.O_Flags{.NONBLOCK})

	stdout_buf := make([dynamic]u8)
	stderr_buf := make([dynamic]u8)
	rest := transmute([]u8)stdin_data

	for in_w != nil || out_r != nil || err_r != nil {
		polls: [3]posix.pollfd
		kinds: [3]u8
		count := 0
		if in_w != nil {
			polls[count] = {fd = posix.FD(os.fd(in_w)), events = {.OUT}}
			kinds[count] = 'i'
			count += 1
		}
		if out_r != nil {
			polls[count] = {fd = posix.FD(os.fd(out_r)), events = {.IN}}
			kinds[count] = 'o'
			count += 1
		}
		if err_r != nil {
			polls[count] = {fd = posix.FD(os.fd(err_r)), events = {.IN}}
			kinds[count] = 'e'
			count += 1
		}
		ready := posix.poll(&polls[0], posix.nfds_t(count), -1)
		if ready < 0 {
			if posix.errno() == .EINTR do continue
			break
		}
		for i in 0 ..< count {
			if polls[i].revents == {} do continue
			switch kinds[i] {
			case 'i':
				if _drain_stdin(polls[i].fd, &rest) {
					os.close(in_w)
					in_w = nil
				}
			case 'o':
				if _drain_read(polls[i].fd, &stdout_buf) {
					os.close(out_r)
					out_r = nil
				}
			case 'e':
				if _drain_read(polls[i].fd, &stderr_buf) {
					os.close(err_r)
					err_r = nil
				}
			}
		}
	}
	if in_w != nil do os.close(in_w)
	if out_r != nil do os.close(out_r)
	if err_r != nil do os.close(err_r)

	pstate, werr := os.process_wait(proc_h)
	if werr != nil {
		delete(stdout_buf)
		delete(stderr_buf)
		return {}
	}
	return {stdout = stdout_buf[:], stderr = stderr_buf[:], exit_code = pstate.exit_code, ok = true}
}

@(private)
_drain_stdin :: proc(fd: posix.FD, rest: ^[]u8) -> (done: bool) {
	for len(rest^) > 0 {
		n := posix.write(fd, raw_data(rest^), len(rest^))
		if n > 0 {
			rest^ = rest^[n:]
			continue
		}
		if n < 0 {
			e := posix.errno()
			if e == .EINTR do continue
			if e == .EAGAIN || e == .EWOULDBLOCK do return false
		}
		return true
	}
	return true
}

@(private)
_drain_read :: proc(fd: posix.FD, out: ^[dynamic]u8) -> (done: bool) {
	chunk: [4096]u8 = ---
	for {
		n := posix.read(fd, &chunk[0], len(chunk))
		if n > 0 {
			append(out, ..chunk[:n])
			continue
		}
		if n == 0 do return true
		e := posix.errno()
		if e == .EINTR do continue
		if e == .EAGAIN || e == .EWOULDBLOCK do return false
		return true
	}
}
