package jobs

// Work that may wait (disk, long scans) runs on a thread of its own, so one
// stuck job never holds up another. Results come back on the owner's thread.

import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:thread"

Queue :: struct {
	mutex:    sync.Mutex,
	finished: ^Job,
	running:  int, // owner's thread only
	wake:     [2]posix.FD, // readable when a job has finished
}

Job :: struct {
	queue:     ^Queue,
	work:      proc(data: rawptr), // on its own thread
	done:      proc(data: rawptr), // on the owner's thread, in collect
	data:      rawptr,
	thread:    ^thread.Thread,
	allocator: mem.Allocator,
	next:      ^Job,
}

init :: proc(q: ^Queue) -> bool {
	q^ = {}
	return posix.pipe(&q.wake) == .OK
}

// destroy must not run while jobs are running.
destroy :: proc(q: ^Queue) {
	assert(q.running == 0, "jobs: destroyed while running")
	posix.close(q.wake[0])
	posix.close(q.wake[1])
}

start :: proc(q: ^Queue, data: rawptr, work, done: proc(data: rawptr)) {
	job := new(Job)
	job^ = {q, work, done, data, thread.create(_run), context.allocator, nil}
	job.thread.data = job
	q.running += 1
	thread.start(job.thread)
}

// collect hands over every finished job. With wait it blocks until one is.
collect :: proc(q: ^Queue, wait := false) {
	if !wait {
		poll := posix.pollfd{fd = q.wake[0], events = {.IN}}
		if posix.poll(&poll, 1, 0) <= 0 do return
	}
	drained: [64]u8
	posix.read(q.wake[0], &drained[0], len(drained))

	sync.lock(&q.mutex)
	job := q.finished
	q.finished = nil
	sync.unlock(&q.mutex)
	for job != nil {
		next := job.next
		q.running -= 1
		thread.destroy(job.thread) // it has nothing left to do but end
		job.done(job.data)
		free(job)
		job = next
	}
}

@(private)
_run :: proc(t: ^thread.Thread) {
	job := (^Job)(t.data)
	context.allocator = job.allocator
	job.work(job.data)

	q := job.queue
	sync.lock(&q.mutex)
	job.next = q.finished
	q.finished = job
	sync.unlock(&q.mutex)
	signal := [1]u8{1}
	posix.write(q.wake[1], &signal[0], 1)
}
