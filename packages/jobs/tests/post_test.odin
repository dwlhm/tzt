package jobs_tests

import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "tzt:jobs"

@(private = "file")
Counting :: struct {
	q:        ^jobs.Queue,
	count:    int, // how many numbers work posts; 0: until it is cancelled
	posted:   int, // atomic
	refused:  bool, // atomic: post said no
	gate:     sync.Sema, // what a job with stop sleeps on
	received: int,
	disorder: bool,
	stops:    int,
	done:     bool,
	nested:   bool, // receive collects again
}

@(private = "file")
count :: proc(job: ^jobs.Job, data: rawptr) {
	c := (^Counting)(data)
	for i := 1; c.count == 0 || i <= c.count; i += 1 {
		if !jobs.post(job, rawptr(uintptr(i))) {
			sync.atomic_store(&c.refused, true)
			return
		}
		sync.atomic_store(&c.posted, i)
	}
}

@(private = "file")
receive :: proc(data: rawptr, message: rawptr) {
	c := (^Counting)(data)
	if int(uintptr(message)) != c.received + 1 || c.done do c.disorder = true
	c.received += 1
	if c.nested do jobs.collect(c.q)
}

@(private = "file")
finished :: proc(data: rawptr) {
	(^Counting)(data).done = true
}

@(test)
messages_arrive_in_order_and_before_the_end :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)

	// Several at once, one of them with room for a single message and one
	// whose receiver collects itself.
	all: [6]Counting
	for &c, i in all {
		c = {q = &q, count = 5000, nested = i == 2}
		jobs.start_task(&q, {data = &c, work = count, receive = receive, done = finished, limit = 1 if i == 0 else 0})
	}
	testing.expect_value(t, q.running, len(all))
	for q.running > 0 do jobs.collect(&q, wait = true)
	for c in all {
		testing.expect_value(t, c.received, 5000)
		testing.expect(t, c.done && !c.disorder && !c.refused)
	}
	poll := posix.pollfd{fd = q.wake[0], events = {.IN}}
	testing.expect_value(t, posix.poll(&poll, 1, 0), 0)
}

@(private = "file")
readable :: proc(q: ^jobs.Queue) -> bool {
	poll := posix.pollfd{fd = q.wake[0], events = {.IN}}
	return posix.poll(&poll, 1, 0) == 1
}

// The pipe is readable exactly while something waits, whatever is posted
// around a receiver that collects itself.
@(test)
a_receiver_that_collects_leaves_no_wakeup_behind :: proc(t: ^testing.T) {
	Steps :: struct {
		q:             ^jobs.Queue,
		posted, go_on: sync.Sema,
		received:      int,
		done:          bool,
	}
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	s := Steps{q = &q}
	jobs.start_task(&q, {
		data = &s,
		work = proc(job: ^jobs.Job, data: rawptr) {
			s := (^Steps)(data)
			jobs.post(job, nil)
			jobs.post(job, nil)
			sync.post(&s.posted)
			sync.wait(&s.go_on)
			jobs.post(job, nil)
			sync.post(&s.posted)
			sync.wait(&s.go_on)
		},
		receive = proc(data, _: rawptr) {
			s := (^Steps)(data)
			s.received += 1
			if s.received != 1 do return
			jobs.collect(s.q) // takes the second message from the collect around it
			sync.post(&s.go_on)
			sync.wait(&s.posted) // the third is there before that one goes on
		},
		done = proc(data: rawptr) {(^Steps)(data).done = true},
	})
	sync.wait(&s.posted)
	testing.expect(t, readable(&q))
	jobs.collect(&q)
	testing.expect_value(t, s.received, 2) // the third came too late for it
	testing.expect(t, readable(&q), "a message waits without a wakeup")
	jobs.collect(&q)
	testing.expect_value(t, s.received, 3)
	testing.expect(t, !readable(&q), "a wakeup is left with nothing waiting")

	sync.post(&s.go_on)
	for !s.done do jobs.collect(&q, wait = true)
	testing.expect(t, !readable(&q))
}

@(test)
a_full_queue_blocks_until_there_is_room :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	c := Counting{q = &q, count = 100}
	jobs.start_task(&q, {data = &c, work = count, receive = receive, done = finished, limit = 8})
	for sync.atomic_load(&c.posted) < 8 do thread.yield()
	time.sleep(20 * time.Millisecond)
	testing.expect_value(t, sync.atomic_load(&c.posted), 8)

	// One collect takes no more than was there: a busy job cannot hold it.
	jobs.collect(&q)
	testing.expect(t, c.received >= 8 && !c.done)
	for q.running > 0 do jobs.collect(&q, wait = true)
	testing.expect_value(t, c.received, 100)
	testing.expect(t, !c.disorder)
}

@(test)
cancelling_wakes_a_blocked_post :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	for _ in 0 ..< 50 {
		c := Counting{q = &q} // never ends by itself
		job := jobs.start_task(&q, {data = &c, work = count, receive = receive, done = finished, limit = 3})
		for sync.atomic_load(&c.posted) < 3 do thread.yield()
		testing.expect(t, !jobs.cancelled(job))
		jobs.cancel(job)
		jobs.cancel(job)
		for !c.done do jobs.collect(&q, wait = true)
		testing.expect(t, sync.atomic_load(&c.refused))
		// What post accepted was delivered, or it would leak.
		testing.expect_value(t, c.received, sync.atomic_load(&c.posted))
	}
}

@(test)
finish_stops_what_sleeps_and_waits_for_the_rest :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	sleeper: Counting
	jobs.start_task(&q, {
		data = &sleeper,
		work = proc(_: ^jobs.Job, data: rawptr) {sync.wait(&(^Counting)(data).gate)},
		done = finished,
		stop = proc(data: rawptr) {
			c := (^Counting)(data)
			c.stops += 1
			sync.post(&c.gate)
		},
		sleeps = true,
	})
	testing.expect_value(t, q.running, 0)
	jobs.collect(&q)
	testing.expect(t, !sleeper.done)

	busy := Counting{q = &q, count = 1000}
	jobs.start_task(&q, {data = &busy, work = count, receive = receive, done = finished})
	jobs.finish(&q)
	testing.expect(t, sleeper.done && busy.done)
	testing.expect_value(t, sleeper.stops, 1)
	testing.expect_value(t, busy.received, 1000)
	jobs.destroy(&q)
}
