package events

// A kqueue that one thread sleeps on and any other can wake.

import "core:sys/kqueue"
import "core:sys/posix"
import "core:time"

Queue :: distinct kqueue.KQ

Event :: kqueue.KEvent

@(private)
WAKE :: 1

// NONE is a queue that could not be made; closing it does nothing.
NONE :: Queue(-1)

open :: proc() -> (q: Queue, problem: posix.Errno) {
	made: kqueue.KQ
	made, problem = kqueue.kqueue()
	if problem != nil do return NONE, problem
	problem = add(Queue(made), {ident = WAKE, filter = .User, flags = {.Add, .Clear}})
	if problem == nil do return Queue(made), nil
	close(Queue(made))
	return NONE, problem
}

close :: proc(q: Queue) {
	if q != NONE do posix.close(posix.FD(q))
}

// wake makes the current or the next wait return, with an event of the filter
// .User. Several before it count as one.
wake :: proc(q: Queue) {
	event := Event{ident = WAKE, filter = .User}
	event.fflags.user = {.Trigger}
	add(q, event)
}

add :: proc(q: Queue, event: Event) -> posix.Errno {
	change := [1]Event{event}
	_, problem := kqueue.kevent(kqueue.KQ(q), change[:], nil, nil)
	return problem
}

// wait sleeps until something happens, at most until the given time, and
// returns the part of buffer that it filled.
wait :: proc(q: Queue, buffer: []Event, until: Maybe(time.Tick)) -> []Event {
	left: posix.timespec
	timeout: ^posix.timespec
	if tick, ok := until.?; ok {
		remaining := max(time.tick_diff(time.tick_now(), tick), 0)
		left = {tv_sec = posix.time_t(remaining / time.Second), tv_nsec = i64(remaining % time.Second)}
		timeout = &left
	}
	count, _ := kqueue.kevent(kqueue.KQ(q), nil, buffer, timeout)
	return buffer[:max(count, 0)]
}
