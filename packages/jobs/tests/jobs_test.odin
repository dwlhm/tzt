package jobs_tests

import "base:runtime"
import "core:sync"
import "core:testing"
import "tzt:jobs"

@(private = "file")
Job :: struct {
	gate:   ^sync.Sema, // nil: finishes at once
	worked: bool,
	done:   bool,
}

@(private = "file")
work :: proc(data: rawptr) {
	job := (^Job)(data)
	if job.gate != nil do sync.wait(job.gate)
	job.worked = true
}

@(private = "file")
done :: proc(data: rawptr) {
	(^Job)(data).done = (^Job)(data).worked
}

@(private = "file")
Temporary :: struct {
	small, large: uint, // how much the job's thread had for it
	kept:         bool, // what was written first is still there
	given_back:   bool, // by the guard that Odin's own packages use
}

// Clearing 4 MB for each job took most of a millisecond.
@(test)
a_job_gets_only_the_temporary_memory_it_needs :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	seen: Temporary
	jobs.start(&q, &seen, proc(data: rawptr) {
		LARGE :: 1 << 20
		seen := (^Temporary)(data)
		arena := &runtime.global_default_temp_allocator_data.arena
		first := make([]u8, 100, context.temp_allocator)
		first[99] = 7
		seen.small = arena.total_capacity
		{
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			more := make([]u8, LARGE, context.temp_allocator)
			more[LARGE - 1] = 1
			seen.large = arena.total_capacity
		}
		seen.kept = first[99] == 7
		seen.given_back = arena.total_capacity == seen.small
	}, proc(_: rawptr) {})
	for q.running > 0 do jobs.collect(&q, wait = true)
	testing.expect(t, seen.small > 0 && seen.small <= 128 * 1024)
	testing.expect(t, seen.large >= 1 << 20)
	testing.expect(t, seen.kept && seen.given_back)
	jobs.destroy(&q)
}

@(test)
a_stuck_job_holds_up_nothing :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	gate: sync.Sema
	stuck := Job{gate = &gate}
	jobs.start(&q, &stuck, work, done)
	jobs.collect(&q)
	testing.expect(t, !stuck.done)

	quick: [200]Job // more than one read of the wake pipe takes
	for &job in quick do jobs.start(&q, &job, work, done)
	for q.running > 1 do jobs.collect(&q, wait = true)
	for job in quick do testing.expect(t, job.done)
	testing.expect(t, !stuck.done)

	sync.post(&gate)
	jobs.collect(&q, wait = true)
	for q.running > 0 do jobs.collect(&q, wait = true)
	testing.expect(t, stuck.done)
	jobs.destroy(&q)
}
