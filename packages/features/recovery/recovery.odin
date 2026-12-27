package recovery

// Saves unsaved buffers when the terminal hangs up, and provides :recover
// to browse the recovery directory.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

add :: proc(e: ^editor.Editor) {
	editor.add_command(e, "recover", {run = _cmd_recover})
}

// save_modified writes a 0600 recovery file for every modified document in e
// under $XDG_STATE_HOME/tzt/recovery and returns how many were saved.
save_modified :: proc(e: ^editor.Editor) -> int {
	dir := disk.state_dir("recovery")
	saved := 0
	made_dir := false
	now: posix.timespec
	posix.clock_gettime(.REALTIME, &now)
	pid := posix.getpid()

	for d, idx in e.documents {
		if !editor.modified(d) do continue
		if !made_dir {
			if os.make_directory_all(dir) != nil do return saved
			posix.chmod(disk.c_path(dir), {.IRUSR, .IWUSR, .IXUSR})
			made_dir = true
		}
		path := fmt.tprintf("%s/%d-%d-%d-%d.tzt", dir, i64(now.tv_sec), now.tv_nsec, pid, idx)
		if _write_doc(path, d) do saved += 1
	}
	return saved
}

@(private)
_write_doc :: proc(path: string, d: ^editor.Document) -> bool {
	c_dst := disk.c_path(path)
	fd := posix.open(c_dst, {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 do return false

	label := d.path if d.path != "" else "[unnamed]"
	header := fmt.tprintf("# tzt-recovery %s\n", label)
	ok := disk.write_all(fd, transmute([]u8)header)
	size := rope.length(d.text)
	for at := 0; ok && at < size; {
		chunk, start := rope.chunk_at(d.text, at)
		if len(chunk) == 0 do break
		ok = disk.write_all(fd, chunk[at - start:])
		at = start + len(chunk)
	}
	if ok do ok = disk.sync(fd)
	posix.close(fd)
	if !ok do posix.unlink(c_dst)
	return ok
}

@(private)
_cmd_recover :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	editor.open(e, disk.state_dir("recovery"))
}
