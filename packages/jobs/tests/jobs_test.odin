package jobs_tests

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
