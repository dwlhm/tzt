package recovery

// Saves unsaved buffers when the terminal hangs up, and provides :recover
// to browse the recovery directory.

import "core:encoding/endian"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "tzt:buffer"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:rope"

@(private)
UNDO_MAGIC :: "TZTU"

@(private)
UNDO_VERSION :: u32(1)

@(private)
UNDO_MAX_ENTRIES :: 64

@(private)
UNDO_MAX_DOC_BYTES :: 1024 * 1024

@(private)
UNDO_MAX_FILE_BYTES :: 4 * 1024 * 1024

add :: proc(e: ^editor.Editor) {
	editor.add_command(e, "recover", {run = _cmd_recover, description = "unsaved changes kept from when the terminal went away"})
	editor.add_hook(e, {on_open = _on_open_undo, on_save = _on_save_undo})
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

@(private)
_is_real_file :: proc(path: string) -> bool {
	if path == "" || strings.has_prefix(path, "[") || strings.contains(path, "://") do return false
	if strings.has_suffix(path, "/") do return false
	return true
}

@(private)
_undo_path :: proc(path: string) -> string {
	dir := disk.state_dir("undo")
	h := hash.fnv64a(transmute([]u8)path)
	return fmt.aprintf("%s/%016x.undo", dir, h)
}

@(private)
_rope_hash :: proc(text: ^rope.Node) -> u64 {
	h: u64 = 0xcbf29ce484222325
	size := rope.length(text)
	for at := 0; at < size; {
		chunk, start := rope.chunk_at(text, at)
		if len(chunk) == 0 do break
		for b in chunk[at - start:] {
			h ~= u64(b)
			h *= 0x100000001b3
		}
		at = start + len(chunk)
	}
	return h
}

@(private)
Undo_Save_Job :: struct {
	e:         ^editor.Editor,
	undo_dir:  string,
	undo_path: string,
	current:   ^rope.Node,
	entries:   [dynamic]buffer.Undo_Entry,
}

@(private)
_on_save_undo :: proc(e: ^editor.Editor, _: rawptr, d: ^editor.Document) {
	if !_is_real_file(d.path) do return
	count := buffer.undo_len(&d.buffer)
	if count == 0 || rope.length(d.text) > UNDO_MAX_DOC_BYTES do return

	job := new(Undo_Save_Job)
	job.e = e
	job.undo_dir = strings.clone(disk.state_dir("undo"))
	job.undo_path = _undo_path(d.path)
	job.current = rope.retain(d.text)
	start := max(count - UNDO_MAX_ENTRIES, 0)
	for i in start ..< count {
		entry := buffer.undo_entry(&d.buffer, i)
		append(&job.entries, buffer.Undo_Entry{rope.retain(entry.text), entry.at})
	}
	jobs.start(&e.jobs, job, _undo_save_work, _undo_save_done)
}

@(private)
_undo_save_work :: proc(data: rawptr) {
	job := (^Undo_Save_Job)(data)
	if os.make_directory_all(job.undo_dir) != nil do return
	posix.chmod(disk.c_path(job.undo_dir), {.IRUSR, .IWUSR, .IXUSR})

	// Determine how many tail entries fit within UNDO_MAX_FILE_BYTES.
	total := 20
	first := len(job.entries)
	for i := len(job.entries) - 1; i >= 0; i -= 1 {
		sz := 12 + rope.length(job.entries[i].text)
		if total + sz > UNDO_MAX_FILE_BYTES do break
		total += sz
		first = i
	}
	if first >= len(job.entries) do return

	buf := make([dynamic]u8, 0, total)
	defer delete(buf)
	append(&buf, ..transmute([]u8)string(UNDO_MAGIC))
	tmp8: [8]u8
	endian.put_u32(tmp8[:4], .Little, UNDO_VERSION)
	append(&buf, ..tmp8[:4])
	endian.put_u64(tmp8[:], .Little, _rope_hash(job.current))
	append(&buf, ..tmp8[:])
	endian.put_u32(tmp8[:4], .Little, u32(len(job.entries) - first))
	append(&buf, ..tmp8[:4])

	for i in first ..< len(job.entries) {
		entry := job.entries[i]
		size := rope.length(entry.text)
		endian.put_u64(tmp8[:], .Little, u64(entry.at))
		append(&buf, ..tmp8[:])
		endian.put_u32(tmp8[:4], .Little, u32(size))
		append(&buf, ..tmp8[:4])
		base := len(buf)
		resize(&buf, base + size)
		rope.read(entry.text, 0, buf[base:])
	}
	disk.atomic_write(job.undo_path, buf[:], "undo")
}

@(private)
_undo_save_done :: proc(data: rawptr) {
	job := (^Undo_Save_Job)(data)
	rope.release(&job.e.pool, job.current)
	for entry in job.entries do rope.release(&job.e.pool, entry.text)
	delete(job.entries)
	delete(job.undo_dir)
	delete(job.undo_path)
	free(job)
}

@(private)
Raw_Undo_Entry :: struct {
	bytes: []u8,
	at:    int,
}

@(private)
Undo_Load_Job :: struct {
	e:             ^editor.Editor,
	document:      u64, // its id: another one may have its address or path by then
	version:       u64,
	expected_hash: u64,
	undo_path:     string,
	current:       ^rope.Node,
	entries:       [dynamic]Raw_Undo_Entry,
}

@(private)
_on_open_undo :: proc(e: ^editor.Editor, _: rawptr, d: ^editor.Document) {
	if !_is_real_file(d.path) || buffer.undo_len(&d.buffer) > 0 do return
	if rope.length(d.text) > UNDO_MAX_DOC_BYTES do return

	job := new(Undo_Load_Job)
	job.e = e
	job.document = d.id
	job.version = d.version
	job.undo_path = _undo_path(d.path)
	job.current = rope.retain(d.text)
	jobs.start(&e.jobs, job, _undo_load_work, _undo_load_done)
}

@(private)
_undo_load_work :: proc(data: rawptr) {
	job := (^Undo_Load_Job)(data)
	raw, err := os.read_entire_file(job.undo_path, context.allocator)
	if err != nil do return
	defer delete(raw)
	if len(raw) < 20 || len(raw) > UNDO_MAX_FILE_BYTES do return
	if string(raw[:4]) != UNDO_MAGIC do return
	ver, ok_v := endian.get_u32(raw[4:8], .Little)
	stored_hash, ok_h := endian.get_u64(raw[8:16], .Little)
	count, ok_c := endian.get_u32(raw[16:20], .Little)
	if !ok_v || !ok_h || !ok_c || ver != UNDO_VERSION || count == 0 || count > UNDO_MAX_ENTRIES do return
	if stored_hash != _rope_hash(job.current) do return

	pos := 20
	for _ in 0 ..< count {
		if pos + 12 > len(raw) do return
		at_u, ok_a := endian.get_u64(raw[pos:pos + 8], .Little)
		sz_u, ok_s := endian.get_u32(raw[pos + 8:pos + 12], .Little)
		pos += 12
		sz := int(sz_u)
		if !ok_a || !ok_s || sz < 0 || pos + sz > len(raw) {
			for e in job.entries do delete(e.bytes)
			clear(&job.entries)
			return
		}
		buf := make([]u8, sz)
		copy(buf, raw[pos:pos + sz])
		append(&job.entries, Raw_Undo_Entry{buf, int(at_u)})
		pos += sz
	}
}

@(private)
_undo_load_done :: proc(data: rawptr) {
	job := (^Undo_Load_Job)(data)
	defer {
		rope.release(&job.e.pool, job.current)
		for entry in job.entries do delete(entry.bytes)
		delete(job.entries)
		delete(job.undo_path)
		free(job)
	}
	if len(job.entries) == 0 do return
	e := job.e
	d := editor.document_of_id(e, job.document)
	if d == nil || d.version != job.version || buffer.undo_len(&d.buffer) > 0 do return

	restored := make([]buffer.Undo_Entry, len(job.entries), context.temp_allocator)
	for entry, i in job.entries {
		restored[i] = {rope.from_bytes(&e.pool, entry.bytes), entry.at}
	}
	buffer.restore_undo(&d.buffer, restored)
	d.saved = d.state
}
