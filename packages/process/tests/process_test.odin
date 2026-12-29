package process_tests

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:jobs"
import "tzt:process"

@(private = "file")
Log :: struct {
	started, drained, ended: int,
	out, err:                strings.Builder,
	end:                     process.End,
	problem:                 string,
	late:                    bool, // something came after the end
	stop_after:              int, // stop once this much came out
}

@(private = "file")
handlers :: proc(log: ^Log) -> process.Handlers {
	return {
		data = log,
		started = proc(_: ^process.Process, data: rawptr) {(^Log)(data).started += 1},
		output = proc(p: ^process.Process, data: rawptr, stream: process.Stream, bytes: []u8) {
			l := (^Log)(data)
			l.late ||= l.ended > 0
			strings.write_bytes(&l.out if stream == .Out else &l.err, bytes)
			if l.stop_after > 0 && strings.builder_len(l.out) >= l.stop_after do process.stop(p)
		},
		drained = proc(_: ^process.Process, data: rawptr) {(^Log)(data).drained += 1},
		ended = proc(_: ^process.Process, data: rawptr, end: process.End) {
			l := (^Log)(data)
			l.ended += 1
			l.end = end
			l.problem = strings.clone(end.problem)
		},
	}
}

@(private = "file")
forget :: proc(log: ^Log) {
	strings.builder_destroy(&log.out)
	strings.builder_destroy(&log.err)
	delete(log.problem)
	log^ = {}
}

@(private = "file")
wait :: proc(q: ^jobs.Queue) {
	for q.running > 0 do jobs.collect(q, wait = true)
}

@(private = "file")
open_descriptors :: proc() -> (count: int) {
	for fd in 0 ..< 256 do if posix.fcntl(posix.FD(fd), .GETFD) >= 0 do count += 1
	return
}

@(private = "file")
expect_no_children :: proc(t: ^testing.T) {
	status: c.int
	testing.expect_value(t, posix.waitpid(-1, &status, {.NOHANG}), -1)
	testing.expect_value(t, posix.errno(), posix.Errno.ECHILD)
}

@(test)
both_streams_and_the_exit_code :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	before := open_descriptors()
	log: Log
	defer forget(&log)
	process.start(&q, {"/bin/sh", "-c", "pwd; echo oops >&2; exit 7"}, "/usr", handlers(&log))
	wait(&q)
	testing.expect_value(t, strings.to_string(log.out), "/usr\n")
	testing.expect_value(t, strings.to_string(log.err), "oops\n")
	testing.expect_value(t, log.end.how, process.How.Exited)
	testing.expect_value(t, log.end.code, 7)
	testing.expect(t, log.started == 1 && log.ended == 1 && !log.late)
	testing.expect_value(t, open_descriptors(), before)
	expect_no_children(t)
}

@(test)
an_environment_can_be_added_to :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	log: Log
	defer forget(&log)
	process.start(&q, {"/bin/sh", "-c", `echo "$TZT_ADDED,$HOME,${PATH:+path}"; env | grep -c ^HOME=`}, "", handlers(&log), {"TZT_ADDED=a=b c", "HOME=/else"})
	wait(&q)
	testing.expect_value(t, strings.to_string(log.out), "a=b c,/else,path\n1\n")
}

// Else it could write over the screen of the terminal that this process has.
@(test)
a_program_has_a_session_of_its_own :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	log: Log
	defer forget(&log)
	session: posix.pid_t
	watched := handlers(&log)
	watched.data = &session
	watched.output, watched.ended = nil, nil
	watched.started = proc(p: ^process.Process, data: rawptr) {
		(^posix.pid_t)(data)^ = posix.getsid(p.pid) - p.pid + 1
		process.stop(p)
	}
	process.start(&q, {"/bin/sleep", "100"}, "", watched)
	wait(&q)
	testing.expect_value(t, session, 1)
	expect_no_children(t)
}

@(test)
what_cannot_start_says_why :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	before := open_descriptors()
	Case :: struct {
		program, cwd, problem: string,
	}
	for c in ([]Case {
		{"tzt-no-such-program", "", "tzt-no-such-program: No such file or directory"},
		{"/etc/hosts", "", "/etc/hosts: Permission denied"},
		{"true", "/nonexistent/here", "/nonexistent/here: No such file or directory"},
		{"true", "/etc/hosts", "/etc/hosts: not a directory"},
	}) {
		log: Log
		defer forget(&log)
		p := process.start(&q, {c.program}, c.cwd, handlers(&log))
		process.write(p, transmute([]u8)string("lost"))
		wait(&q)
		testing.expect_value(t, log.end.how, process.How.Not_Started)
		testing.expect_value(t, log.problem, c.problem)
		testing.expect(t, log.started == 0 && log.ended == 1)
	}
	testing.expect_value(t, open_descriptors(), before)
	expect_no_children(t)
}

// More than any pipe holds, both ways, while the program is not reading yet.
@(test)
writing_never_blocks :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	log: Log
	defer forget(&log)
	size := 8 * 1024 * 1024
	text := make([]u8, size)
	defer delete(text)
	for &b, i in text do b = u8('a' + i % 26)
	p := process.start(&q, {"/bin/sh", "-c", "sleep 0.1; exec cat"}, "", handlers(&log))
	begin := time.tick_now()
	testing.expect(t, process.write(p, text[:size / 2]))
	testing.expect(t, process.write(p, text[size / 2:]))
	took := time.tick_since(begin)
	testing.expectf(t, took < 90 * time.Millisecond, "write took %v", took)
	testing.expect_value(t, process.unsent(p), size)
	process.close_input(p)
	testing.expect(t, !process.write(p, text[:1]), "closed input takes no more")
	wait(&q)
	testing.expect_value(t, strings.builder_len(log.out), size)
	testing.expect(t, strings.to_string(log.out) == string(text), "it comes back as it was")
	testing.expect(t, log.drained >= 1)
	testing.expect_value(t, log.end.code, 0)
}

@(test)
a_program_that_does_not_read :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	log: Log
	defer forget(&log)
	// SIGPIPE would end this test.
	p := process.start(&q, {"/bin/sh", "-c", "exec <&-; echo closed; sleep 0.1; exit 3"}, "", handlers(&log))
	for strings.builder_len(log.out) == 0 do jobs.collect(&q, wait = true)
	big := make([]u8, 1024 * 1024)
	defer delete(big)
	testing.expect(t, process.write(p, big))
	for log.drained == 0 do jobs.collect(&q, wait = true)
	testing.expect_value(t, process.unsent(p), 0)
	testing.expect(t, !process.write(p, big), "it is known to be closed now")
	wait(&q)
	testing.expect_value(t, log.end.code, 3)
}

@(test)
stopping_asks_and_then_insists :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	TERM, KILL := int(posix.Signal.SIGTERM), int(posix.Signal.SIGKILL)

	{ // It may say goodbye.
		log := Log{stop_after = 1}
		defer forget(&log)
		process.start(&q, {"/bin/sh", "-c", "trap 'echo bye; exit 4' TERM; echo up; while :; do sleep 0.01; done"}, "", handlers(&log))
		wait(&q)
		testing.expect_value(t, strings.to_string(log.out), "up\nbye\n")
		testing.expect(t, log.end.how == .Exited && log.end.code == 4)
	}
	{ // Without a handler the signal ends it.
		log: Log
		defer forget(&log)
		p := process.start(&q, {"sleep", "100"}, "", handlers(&log))
		for log.started == 0 do jobs.collect(&q, wait = true)
		process.stop(p)
		process.stop(p)
		wait(&q)
		testing.expectf(t, log.end.how == .Killed && log.end.code == TERM, "%v", log.end)
	}
	{ // It ignores the signal, and what it started keeps the output open.
		log: Log
		defer forget(&log)
		begin := time.tick_now()
		p := process.start(&q, {"/bin/sh", "-c", "trap '' TERM; sleep 100 & echo up; while :; do sleep 0.01; done"}, "", handlers(&log))
		for strings.builder_len(log.out) == 0 do jobs.collect(&q, wait = true)
		process.stop(p, grace_ms = 50)
		wait(&q)
		testing.expectf(t, log.end.how == .Killed && log.end.code == KILL, "%v", log.end)
		testing.expect(t, time.tick_since(begin) < 5 * time.Second)
	}
	{ // Before it had the chance to start.
		log: Log
		defer forget(&log)
		process.stop(process.start(&q, {"sleep", "100"}, "", handlers(&log)))
		wait(&q)
		testing.expect_value(t, log.ended, 1)
	}
	expect_no_children(t)
}

// The program ends while something it started still has its output open.
@(test)
a_survivor_does_not_delay_the_end :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	log: Log
	defer forget(&log)
	begin := time.tick_now()
	process.start(&q, {"/bin/sh", "-c", "sleep 2 & echo done"}, "", handlers(&log))
	wait(&q)
	testing.expect_value(t, strings.to_string(log.out), "done\n")
	testing.expect(t, time.tick_since(begin) < 1500 * time.Millisecond)
}

@(private = "file")
Lines :: struct {
	rest:      [dynamic]u8, // the child's thread only
	ends:      int, // atomic
	discarded: int, // atomic
	forgotten: int,
	got:       int,
	last:      string,
}

@(private = "file")
lines: Lines

@(private = "file")
line_reader :: process.Reader {
	read = proc(p: ^process.Process, _: rawptr, stream: process.Stream, bytes: []u8) {
		if len(bytes) == 0 do sync.atomic_add(&lines.ends, 1)
		for b in bytes {
			if b != '\n' {
				append(&lines.rest, b)
				continue
			}
			line := new(string)
			line^ = strings.clone(string(lines.rest[:]))
			clear(&lines.rest)
			process.post(p, line)
		}
	},
	message = proc(_: ^process.Process, _: rawptr, message: rawptr) {
		line := (^string)(message)
		lines.got += 1
		delete(lines.last)
		lines.last = line^
		free(line)
	},
	discard = proc(message: rawptr) {
		sync.atomic_add(&lines.discarded, 1)
		delete((^string)(message)^)
		free(message)
	},
	forget = proc(_: rawptr) {
		lines.forgotten += 1
		delete(lines.rest)
		lines.rest = nil
	},
}

@(test)
a_reader_splits_on_the_childs_thread :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	lines = {}
	log: Log
	defer forget(&log)
	h := handlers(&log)
	h.reader = line_reader
	process.start(&q, {"/usr/bin/seq", "1", "20000"}, "", h)
	wait(&q)
	testing.expect_value(t, lines.got, 20000)
	testing.expect_value(t, lines.last, "20000")
	testing.expect_value(t, lines.ends, 2)
	testing.expect_value(t, lines.forgotten, 1)
	testing.expect_value(t, strings.builder_len(log.out), 0)
	delete(lines.last)

	// An owner that goes away hears nothing more, and nothing leaks.
	lines = {}
	gone := new(Log)
	h = handlers(gone)
	h.reader = line_reader
	p := process.start(&q, {"/usr/bin/yes"}, "", h)
	for lines.got == 0 do jobs.collect(&q, wait = true)
	time.sleep(20 * time.Millisecond) // it is blocked: the queue is full
	got := lines.got
	process.abandon(p)
	free(gone)
	wait(&q)
	testing.expect_value(t, lines.got, got)
	testing.expect(t, lines.discarded > 0)
	testing.expect_value(t, lines.forgotten, 1)
	delete(lines.last)
	expect_no_children(t)
}

// Many at once, each stopped at a random moment: nothing hangs or is left.
@(test)
no_descriptor_or_child_is_left_behind :: proc(t: ^testing.T) {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	before := open_descriptors()
	logs: [24]Log
	for &log, i in logs {
		script := fmt.tprintf("echo %d; read x; echo $x", i)
		p := process.start(&q, {"/bin/sh", "-c", script}, "", handlers(&log))
		process.write(p, transmute([]u8)string("hello\n"))
		switch i % 4 {
		case 0:
			process.stop(p)
		case 1:
			jobs.collect(&q)
			process.stop(p, 0)
		}
	}
	jobs.finish(&q)
	for &log in logs {
		testing.expect_value(t, log.ended, 1)
		testing.expect(t, !log.late)
		forget(&log)
	}
	testing.expect_value(t, open_descriptors(), before)
	expect_no_children(t)
	jobs.destroy(&q)
}
