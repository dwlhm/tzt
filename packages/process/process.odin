package process

// Other programs that live as long as they like: text goes in without
// blocking the owner, text comes out as it is written, and every one of them
// is stopped and reaped by its own thread.
//
// Everything here is called on the thread that owns the jobs.Queue, except
// Reader.read and post, which belong to the child's thread.

import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"
import "tzt:events"
import "tzt:jobs"

// GRACE_MS is how long a program may take to end when it is asked to.
GRACE_MS :: 2000

Stream :: enum {
	Out,
	Err,
}

How :: enum {
	Exited,      // End.code is its exit code
	Killed,      // End.code is the signal
	Not_Started, // End.problem says why
}

End :: struct {
	how:     How,
	code:    int,
	problem: string, // valid during the call
}

Handlers :: struct {
	data:    rawptr,
	started: proc(p: ^Process, data: rawptr),
	output:  proc(p: ^Process, data: rawptr, stream: Stream, bytes: []u8), // bytes: valid during the call
	drained: proc(p: ^Process, data: rawptr), // everything written so far is with the program, or lost with it
	ended:   proc(p: ^Process, data: rawptr, end: End), // the last call; p is freed after it
	reader:  Reader,
}

// Reader turns output into messages on the child's thread, so that splitting
// and parsing it costs the owner nothing. With read set, output is not called.
Reader :: struct {
	state:   rawptr, // touched by read alone
	read:    proc(p: ^Process, state: rawptr, stream: Stream, bytes: []u8), // no bytes: the stream has ended
	message: proc(p: ^Process, data: rawptr, message: rawptr), // on the owner's thread; it owns message
	discard: proc(message: rawptr), // frees a message nobody waits for any more; on either thread
	forget:  proc(state: rawptr), // on the owner's thread, after the last read
}

Process :: struct {
	handlers:  Handlers,
	job:       ^jobs.Job,
	argv:      []string,
	added:     []string, // NAME=value, to the environment
	cwd:       string,
	end:      End,
	abandoned: bool, // owner's thread only
	queue:     events.Queue,

	mutex:     sync.Mutex, // for all below
	pid:       posix.pid_t, // of the program and its group; 0 before it starts and once it is over
	input:     [dynamic]u8, // not taken by the child's thread yet
	unsent:    int, // bytes of write that the program has not got
	closing:   bool, // close its input once all is written
	closed:    bool, // its input takes no more
	stopping:  bool,
	grace:     time.Duration,
}

@(private)
Message :: struct {
	kind:   enum {
		Started,
		Output,
		Drained,
		Custom,
	},
	stream: Stream,
	bytes:  []u8,
	custom: rawptr,
}

// start runs argv (found in PATH, without a shell) in cwd; "" is the working
// directory. Problems are reported to ended, never here. The process returned
// is valid until ended returns. Its environment is that of this process, with
// what is in added, each NAME=value.
start :: proc(q: ^jobs.Queue, argv: []string, cwd: string, handlers: Handlers, added: []string = nil) -> ^Process {
	assert(len(argv) > 0, "process: nothing to run")
	p := new(Process)
	p.handlers = handlers
	p.cwd = strings.clone(cwd)
	p.argv = make([]string, len(argv))
	for argument, i in argv do p.argv[i] = strings.clone(argument)
	p.added = make([]string, len(added))
	for variable, i in added do p.added[i] = strings.clone(variable)
	problem: posix.Errno
	p.queue, problem = events.open()
	if problem != nil do p.end = {.Not_Started, 0, strings.clone_from(posix.strerror(problem))}
	p.job = jobs.start_task(q, {data = p, work = _work, receive = _receive, done = _done, stop = proc(data: rawptr) {stop((^Process)(data))}})
	return p
}

// write queues a copy of bytes for the program's input and returns at once.
// It returns false when the input is closed.
write :: proc(p: ^Process, bytes: []u8) -> bool {
	sync.lock(&p.mutex)
	defer sync.unlock(&p.mutex)
	if p.closing || p.closed do return false
	append(&p.input, ..bytes)
	p.unsent += len(bytes)
	events.wake(p.queue)
	return true
}

// unsent tells how many bytes given to write are still waiting, for owners
// that should slow down when the program does.
unsent :: proc(p: ^Process) -> int {
	sync.lock(&p.mutex)
	defer sync.unlock(&p.mutex)
	return p.unsent
}

// close_input lets the program see the end of its input after all of it.
close_input :: proc(p: ^Process) {
	sync.lock(&p.mutex)
	defer sync.unlock(&p.mutex)
	p.closing = true
	events.wake(p.queue)
}

// stop asks the program and what it started to end, and ends them by force
// after grace_ms. Output until then still arrives, and so does ended.
stop :: proc(p: ^Process, grace_ms := GRACE_MS) {
	sync.lock(&p.mutex)
	defer sync.unlock(&p.mutex)
	if p.stopping do return
	p.stopping = true
	p.grace = time.Duration(max(grace_ms, 0)) * time.Millisecond
	// Asked from here, so that it is done even if this process exits next.
	if p.pid > 0 do posix.kill(-p.pid, .SIGTERM)
	events.wake(p.queue)
}

// abandon is stop for an owner that goes away: from here on no handler is
// called but Reader.discard and Reader.forget, and p must not be used again.
abandon :: proc(p: ^Process, grace_ms := GRACE_MS) {
	p.abandoned = true
	stop(p, grace_ms)
	jobs.cancel(p.job)
}

// post hands message to Reader.message, from inside Reader.read. It waits
// while the owner is behind.
post :: proc(p: ^Process, message: rawptr) {
	if !_post(p, {kind = .Custom, custom = message}) do p.handlers.reader.discard(message)
}

@(private)
_post :: proc(p: ^Process, message: Message) -> bool {
	sent := new_clone(message)
	if jobs.post(p.job, sent) do return true
	free(sent)
	return false
}

@(private)
_receive :: proc(data, message: rawptr) {
	p, m := (^Process)(data), (^Message)(message)
	defer {
		delete(m.bytes)
		free(m)
	}
	h := &p.handlers
	if p.abandoned {
		if m.kind == .Custom do h.reader.discard(m.custom)
		return
	}
	switch m.kind {
	case .Started:
		if h.started != nil do h.started(p, h.data)
	case .Output:
		if h.output != nil do h.output(p, h.data, m.stream, m.bytes)
	case .Drained:
		if h.drained != nil do h.drained(p, h.data)
	case .Custom:
		h.reader.message(p, h.data, m.custom)
	}
}

@(private)
_done :: proc(data: rawptr) {
	p := (^Process)(data)
	h := &p.handlers
	if h.reader.forget != nil do h.reader.forget(h.reader.state)
	if !p.abandoned && h.ended != nil do h.ended(p, h.data, p.end)
	events.close(p.queue)
	for argument in p.argv do delete(argument)
	delete(p.argv)
	for variable in p.added do delete(variable)
	delete(p.added)
	delete(p.cwd)
	delete(p.end.problem)
	delete(p.input)
	free(p)
}
