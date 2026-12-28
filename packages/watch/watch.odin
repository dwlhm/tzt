package watch

// Tells when what is at a path changes: written in place, replaced by a
// rename, removed, or back again, also when its directory does not exist yet.
// One thread per Watcher sleeps in the kernel until then; nothing polls.
//
// Everything here is called on the thread that owns the jobs.Queue.

import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"
import "tzt:events"
import "tzt:jobs"

// Look is how a path was when it was last looked at. Links are followed.
Look :: struct {
	exists:   bool,
	identity: disk.Identity, // when it exists
	readable: bool, // by us; other permissions are no news
	// Not nil: the path cannot be watched well, for instance because it may not
	// be read or too many files are open. Later changes may be missed.
	problem:  posix.Errno,
}

Watcher :: struct {
	queue:   ^jobs.Queue,
	data:    rawptr,
	changed: proc(data: rawptr, path: string, look: Look), // path: valid during the call
	wanted:  map[string]u64, // the ticket of each path, to tell old reports from new
	tickets: u64,
	core:    ^Core, // nil until something is added
}

// Core is shared with the watching thread and outlives a stopped Watcher.
@(private)
Core :: struct {
	watcher: ^Watcher, // owner's thread only; nil once it is stopped
	job:     ^jobs.Job,
	queue:   events.Queue,
	mutex:   sync.Mutex,
	orders:  [dynamic]Order, // under the mutex
}

@(private)
Order :: struct {
	path:   string, // owned
	ticket: u64, // 0: stop watching path
}

@(private)
Report :: struct {
	path:   string,
	ticket: u64,
	look:   Look,
}

// init only takes notes; the thread starts with the first path.
init :: proc(w: ^Watcher, q: ^jobs.Queue, data: rawptr, changed: proc(data: rawptr, path: string, look: Look)) {
	w^ = {queue = q, data = data, changed = changed}
}

// add watches an absolute path until remove. changed is called once with how
// the path looks when watching begins, and then each time that is different.
// So compare the first look with what you have: a change just before it is
// not reported otherwise. Changes in quick succession are reported once.
// It returns false when path is relative or watching is not possible at all.
add :: proc(w: ^Watcher, path: string) -> bool {
	if !filepath.is_abs(path) do return false
	if path in w.wanted do return true
	if w.core == nil && !_begin(w) do return false
	w.tickets += 1
	w.wanted[strings.clone(path)] = w.tickets
	_order(w.core, path, w.tickets)
	return true
}

// remove: from here on changed is not called for path.
remove :: proc(w: ^Watcher, path: string) {
	if path not_in w.wanted do return
	key, _ := delete_key(&w.wanted, path)
	delete(key)
	_order(w.core, path, 0)
}

// stop forgets every path and never waits. changed is not called any more, so
// what it uses may go away; the Watcher can be used again after init.
stop :: proc(w: ^Watcher) {
	for path in w.wanted do delete(path)
	delete(w.wanted)
	w.wanted = nil
	if w.core == nil do return
	w.core.watcher = nil
	jobs.cancel(w.core.job)
	w.core = nil
}

@(private)
_begin :: proc(w: ^Watcher) -> bool {
	queue, problem := events.open()
	if problem != nil do return false
	w.core = new(Core)
	w.core.watcher, w.core.queue = w, queue
	w.core.job = jobs.start_task(w.queue, {
		data    = w.core,
		work    = _work,
		receive = _receive,
		done    = _done,
		stop    = proc(data: rawptr) {events.wake((^Core)(data).queue)},
		sleeps  = true,
	})
	return true
}

@(private)
_order :: proc(core: ^Core, path: string, ticket: u64) {
	sync.lock(&core.mutex)
	append(&core.orders, Order{strings.clone(path), ticket})
	sync.unlock(&core.mutex)
	events.wake(core.queue)
}

@(private)
_receive :: proc(data, message: rawptr) {
	w, report := (^Core)(data).watcher, (^Report)(message)
	defer _free_report(report)
	if w != nil && w.wanted[report.path] == report.ticket do w.changed(w.data, report.path, report.look)
}

@(private)
_free_report :: proc(report: ^Report) {
	delete(report.path)
	free(report)
}

@(private)
_done :: proc(data: rawptr) {
	core := (^Core)(data)
	// The queue may have ended the job while the Watcher still has it.
	if core.watcher != nil do core.watcher.core = nil
	for order in core.orders do delete(order.path)
	delete(core.orders)
	events.close(core.queue)
	free(core)
}
