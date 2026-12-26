package disk

// What every source needs from the file system beyond core:sys/posix.

import "core:c"
import "core:fmt"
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
