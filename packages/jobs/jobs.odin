package jobs

// Work that may wait (disk, long scans, other processes) runs on a thread of
// its own, so one stuck job never holds up another. What it posts while it
// runs, and its end, come back on the owner's thread, in order.

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:thread"

// POST_LIMIT is how many messages of one job may wait to be collected.
POST_LIMIT :: 64

// TEMP_BLOCK is how much memory for context.temp_allocator a job gets at a time.
// Odin's 4 MB have to be cleared for each thread, which takes most of a
// millisecond, longer than many jobs do.
@(private)
TEMP_BLOCK :: 64 * 1024

Queue :: struct {
	mutex:       sync.Mutex,
	first, last: ^Event, // what waits for collect, oldest first
	pushed:      u64, // how many events there have been
	taken:       u64, // how many of them left the list; the rest is between first and last
	signalled:   bool, // one byte is in the wake pipe
	running:     int, // jobs without sleeps; owner's thread only
	jobs:        ^Job, // all of them; owner's thread only
	wake:        [2]posix.FD, // readable while something waits for collect
}

Task :: struct {
	data:    rawptr,
	work:    proc(job: ^Job, data: rawptr), // on its own thread
	// Gets what work posted, on the owner's thread. It owns message.
	receive: proc(data: rawptr, message: rawptr),
	done:    proc(data: rawptr), // on the owner's thread, after the last receive
	// Called once by cancel, on the owner's thread, when work may be waiting
	// for something else than post. It must make that wait end.
	stop:    proc(data: rawptr),
	limit:   int, // messages that may wait; 0: POST_LIMIT
	// The job has no end of its own and sleeps until something outside
	// happens, so it does not count as running.
	sleeps:  bool,
}

Job :: struct {
	using task:     Task,
	queue:          ^Queue,
	thread:         ^thread.Thread,
	allocator:      mem.Allocator,
	cancelled:      bool, // atomic
	posted:         int, // its messages that wait; under the queue's mutex
	room:           sync.Cond, // posted went down, or the job was cancelled
	end:            Event,
	previous, next: ^Job,
}

@(private)
Event :: struct {
	job:     ^Job,
	message: rawptr,
	next:    ^Event,
}

init :: proc(q: ^Queue) -> bool {
	q^ = {}
	return posix.pipe(&q.wake) == .OK
}

// destroy must not run while there are jobs: see finish.
destroy :: proc(q: ^Queue) {
	assert(q.jobs == nil, "jobs: destroyed while running")
	posix.close(q.wake[0])
	posix.close(q.wake[1])
}

// start runs work on a thread of its own and then done on the owner's.
start :: proc(q: ^Queue, data: rawptr, work, done: proc(data: rawptr)) {
	Plain :: struct {
		data:       rawptr,
		work, done: proc(data: rawptr),
	}
	start_task(q, {
		data = new_clone(Plain{data, work, done}),
		work = proc(_: ^Job, data: rawptr) {
			plain := (^Plain)(data)
			plain.work(plain.data)
		},
		done = proc(data: rawptr) {
			plain := (^Plain)(data)
			defer free(plain)
			plain.done(plain.data)
		},
	})
}

// start_task is start for work that posts, can be stopped or never ends.
// The job returned is valid until done returns.
start_task :: proc(q: ^Queue, task: Task) -> ^Job {
	assert(task.work != nil, "jobs: a task needs work")
	job := new(Job)
	job.task = task
	job.queue = q
	job.allocator = context.allocator
	job.end.job = job
	if job.limit <= 0 do job.limit = POST_LIMIT
	job.next = q.jobs
	if q.jobs != nil do q.jobs.previous = job
	q.jobs = job
	if !job.sleeps do q.running += 1
	job.thread = thread.create(_run)
	job.thread.data = job
	thread.start(job.thread)
	return job
}

// post hands message to the task's receive, from the job's own thread. While
// too many wait it blocks. It returns false once the job is cancelled; the
// message is then still the caller's.
post :: proc(job: ^Job, message: rawptr) -> bool {
	assert(job.receive != nil, "jobs: nobody receives what is posted")
	q := job.queue
	event := new(Event)
	event^ = {job = job, message = message}
	sync.lock(&q.mutex)
	defer sync.unlock(&q.mutex)
	for job.posted >= job.limit && !cancelled(job) do sync.cond_wait(&job.room, &q.mutex)
	if cancelled(job) {
		free(event)
		return false
	}
	job.posted += 1
	_push(q, event)
	return true
}

// cancel asks a job to end soon, from the owner's thread. Messages posted
// before still reach receive, and done still follows.
cancel :: proc(job: ^Job) {
	q := job.queue
	sync.lock(&q.mutex)
	again := sync.atomic_exchange(&job.cancelled, true)
	sync.cond_broadcast(&job.room)
	sync.unlock(&q.mutex)
	if !again && job.stop != nil do job.stop(job.data)
}

// cancelled may be asked from any thread while the job is valid.
cancelled :: proc(job: ^Job) -> bool {
	return sync.atomic_load(&job.cancelled)
}

// cancel_all asks every job that has a stop to end, and waits for none.
cancel_all :: proc(q: ^Queue) {
	for job := q.jobs; job != nil; job = job.next do if job.stop != nil do cancel(job)
}

// finish lets the plain jobs end, stops the others, and collects them all.
finish :: proc(q: ^Queue) {
	for q.jobs != nil {
		cancel_all(q) // again each time: done may have started more
		collect(q, wait = true)
	}
}

// collect hands over what was posted and which jobs ended. With wait it
// blocks until there is something. What arrives meanwhile is left for the
// next time, so a busy job cannot keep the owner here.
collect :: proc(q: ^Queue, wait := false) {
	sync.lock(&q.mutex)
	for wait && q.first == nil {
		sync.unlock(&q.mutex)
		poll := posix.pollfd{fd = q.wake[0], events = {.IN}}
		posix.poll(&poll, 1, -1)
		sync.lock(&q.mutex)
	}
	if q.signalled {
		byte: [1]u8
		for posix.read(q.wake[0], &byte[0], 1) < 0 && posix.errno() == .EINTR {}
		q.signalled = false
	}
	// What is handled may collect again, so the events are taken one by one, up
	// to the last one there is now. A later one has put a byte in the pipe since:
	// taking it here would leave that behind, with nothing waiting.
	for until := q.pushed; q.taken < until; {
		event := q.first
		q.first = event.next
		if q.first == nil do q.last = nil
		q.taken += 1
		job := event.job
		ended := event == &job.end
		if !ended {
			job.posted -= 1
			sync.cond_signal(&job.room)
		}
		sync.unlock(&q.mutex)
		if ended {
			_end(job)
		} else {
			message := event.message
			free(event)
			job.receive(job.data, message)
		}
		sync.lock(&q.mutex)
	}
	if q.first != nil do _signal(q)
	sync.unlock(&q.mutex)
}

@(private)
_run :: proc(t: ^thread.Thread) {
	job := (^Job)(t.data)
	context.allocator = job.allocator
	runtime.global_default_temp_allocator_data.arena.minimum_block_size = TEMP_BLOCK
	job.work(job, job.data)

	q := job.queue
	sync.lock(&q.mutex)
	_push(q, &job.end)
	sync.unlock(&q.mutex)
}

@(private)
_end :: proc(job: ^Job) {
	q := job.queue
	thread.destroy(job.thread) // it has nothing left to do but end
	if job.next != nil do job.next.previous = job.previous
	if job.previous != nil do job.previous.next = job.next
	else do q.jobs = job.next
	if !job.sleeps do q.running -= 1
	if job.done != nil do job.done(job.data)
	free(job)
}

// _push and _signal need the queue's mutex.
@(private)
_push :: proc(q: ^Queue, event: ^Event) {
	if q.last != nil do q.last.next = event
	else do q.first = event
	q.last = event
	q.pushed += 1
	_signal(q)
}

// _signal makes the pipe readable. There is never more than one byte in it,
// so the write cannot block.
@(private)
_signal :: proc(q: ^Queue) {
	if q.signalled do return
	byte := [1]u8{1}
	for posix.write(q.wake[1], &byte[0], 1) < 0 && posix.errno() == .EINTR {}
	q.signalled = true
}
