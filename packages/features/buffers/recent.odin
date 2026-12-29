package buffers

// The files that were open last (:recent), also in other sessions. They are
// kept one per line, the newest first, in a file that every tzt adds to.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"

@(private)
RECENT_NAME :: "[recent]"

@(private)
RECENT_MAX :: 200

// Recent does one thing at a time, so that what is opened stays in order.
@(private)
Recent :: struct {
	opened:     [dynamic]string, // not written yet, the oldest first
	busy:       bool, // a job runs
	wanted:     bool, // the list is to be shown
	ticket:     u64,
	cancelled:  bool, // atomic
	complained: bool, // that nothing can be written, once
}

@(private)
Recent_Job :: struct {
	e:       ^editor.Editor,
	buffers: ^Buffers, // nil once the feature is gone
	file:    string, // where they are kept
	opened:  [dynamic]string,
	list:    bool,
	files:   [dynamic]string, // the newest first, those that still exist
	problem: string,
}

@(private)
_opened :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	// Only a path has a line of its own; whether it is a file is seen later.
	if !filepath.is_abs(d.path) || strings.contains(d.path, "\n") do return
	b := (^Buffers)(data)
	append(&b.recent.opened, strings.clone(d.path))
	_work_on_recent(e, b)
}

@(private)
_cmd_recent :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	b := (^Buffers)(data)
	r := &b.recent
	if e.hold.active || r.wanted {
		editor.fail(e, "Busy")
		return
	}
	r.wanted = true
	sync.atomic_store(&r.cancelled, false)
	r.ticket = editor.hold(e, &r.cancelled)
	_work_on_recent(e, b)
}

@(private)
_work_on_recent :: proc(e: ^editor.Editor, b: ^Buffers) {
	r := &b.recent
	if r.busy || len(r.opened) == 0 && !r.wanted do return
	job := new(Recent_Job)
	job^ = {
		e       = e,
		buffers = b,
		file    = disk.state_dir("recent", context.allocator),
		opened  = r.opened,
		list    = r.wanted,
	}
	r.opened = {}
	r.busy = true
	b.job = job
	jobs.start(&e.jobs, job, _keep_recent, _recent_kept)
}

@(private)
_keep_recent :: proc(data: rawptr) {
	job := (^Recent_Job)(data)
	for i := len(job.opened) - 1; i >= 0; i -= 1 do if !_is_file(job.opened[i]) {
		delete(job.opened[i])
		ordered_remove(&job.opened, i)
	}
	if len(job.opened) > 0 do _add_recent(job)
	if !job.list || job.problem != "" do return
	kept: []string
	kept, job.problem = _read_recent(job.file)
	for path in kept do if _is_file(path) do append(&job.files, strings.clone(path))
}

// _add_recent puts what was opened first. Nobody else writes meanwhile, and
// who reads sees the file before or after it, never a part.
@(private)
_add_recent :: proc(job: ^Recent_Job) {
	directory := filepath.dir(job.file)
	if err := os.make_directory_all(directory); err != nil && !os.is_dir(directory) {
		job.problem = fmt.aprintf("%s: %v", directory, err)
		return
	}
	held: posix.FD
	held, job.problem = disk.lock(fmt.tprintf("%s.lock", job.file))
	if job.problem != "" do return
	defer disk.unlock(held)
	kept: []string
	if kept, job.problem = _read_recent(job.file); job.problem != "" do return

	paths := make([dynamic]string, context.temp_allocator)
	#reverse for path in job.opened do if !slice.contains(paths[:], path) do append(&paths, path)
	for path in kept do if len(paths) < RECENT_MAX && !slice.contains(paths[:], path) do append(&paths, path)
	if slice.equal(paths[:], kept) do return
	text := strings.concatenate({strings.join(paths[:], "\n", context.temp_allocator), "\n"}, context.temp_allocator)
	_, there := disk.look(job.file)
	if job.problem = disk.atomic_write(job.file, transmute([]u8)text, "recent"); job.problem != "" do return
	if !there do posix.chmod(disk.c_path(job.file), {.IRUSR, .IWUSR}) // nobody else's business
}

// _read_recent returns the paths in file. Lines that are none are left out.
// The result is temporary, problem is not.
@(private)
_read_recent :: proc(file: string) -> (paths: []string, problem: string) {
	if _, there := disk.look(file); !there do return
	data, err := os.read_entire_file(file, context.temp_allocator)
	if err != nil do return nil, fmt.aprintf("%s: %v", file, err)
	found := make([dynamic]string, context.temp_allocator)
	rest := string(data)
	for line in strings.split_iterator(&rest, "\n") {
		if filepath.is_abs(line) && len(found) < RECENT_MAX do append(&found, line)
	}
	return found[:], ""
}

@(private)
_is_file :: proc(path: string) -> bool {
	info: posix.stat_t
	return posix.stat(disk.c_path(path), &info) == .OK && posix.S_ISREG(info.st_mode)
}

@(private)
_recent_kept :: proc(data: rawptr) {
	job := (^Recent_Job)(data)
	defer {
		delete(job.file)
		_free_paths(&job.opened)
		_free_paths(&job.files)
		delete(job.problem)
		free(job)
	}
	if job.buffers == nil do return
	e, b := job.e, job.buffers
	r := &b.recent
	r.busy = false
	b.job = nil
	defer _work_on_recent(e, b)
	if !job.list {
		if job.problem != "" && !r.complained {
			r.complained = true
			editor.fail(e, "Recent files are not remembered: %s", job.problem)
		}
		return
	}
	r.wanted = false
	if !editor.unhold(e, r.ticket) do return
	if job.problem != "" {
		editor.fail(e, "%s", job.problem)
		return
	}
	if len(job.files) == 0 {
		editor.fail(e, "No recent files yet")
		return
	}
	source := editor.Source {
		dismissable = true,
		follow      = proc(_: rawptr, _, line: string, _: int) -> editor.Follow_Target {
			return {path = line, line = -1}
		},
	}
	text := strings.join(job.files[:], "\n", context.temp_allocator)
	editor.new_scratch(e, RECENT_NAME, source, nil, transmute([]u8)text, draft = editor.READOUT)
}

@(private)
_free_paths :: proc(paths: ^[dynamic]string) {
	for path in paths do delete(path)
	delete(paths^)
}
