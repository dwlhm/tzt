package process

// The child's own thread: it starts the program, sleeps until one of the
// pipes, the program's end or the owner needs it, and reaps it.

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"
import "tzt:disk"
import "tzt:events"
import "tzt:jobs"

foreign import libc "system:System.framework"

// Opaque pointers on macOS.
@(private)
Attributes :: distinct rawptr
@(private)
Actions :: distinct rawptr

@(private, default_calling_convention = "c")
foreign libc {
	posix_spawnattr_init :: proc(a: ^Attributes) -> posix.Errno ---
	posix_spawnattr_destroy :: proc(a: ^Attributes) -> posix.Errno ---
	posix_spawnattr_setflags :: proc(a: ^Attributes, flags: c.short) -> posix.Errno ---
	posix_spawnattr_setsigdefault :: proc(a: ^Attributes, signals: ^posix.sigset_t) -> posix.Errno ---
	posix_spawn_file_actions_init :: proc(a: ^Actions) -> posix.Errno ---
	posix_spawn_file_actions_destroy :: proc(a: ^Actions) -> posix.Errno ---
	posix_spawn_file_actions_adddup2 :: proc(a: ^Actions, from, to: posix.FD) -> posix.Errno ---
	posix_spawn_file_actions_addchdir_np :: proc(a: ^Actions, path: cstring) -> posix.Errno ---
}

@(private)
SPAWN_SETSIGDEF :: 0x0004
// The child leads a session and a group of its own. In that session there is no
// terminal, so it can neither write over the screen nor wait for keys.
@(private)
SPAWN_SETSID :: 0x0400
// Every descriptor is closed in the child but those the actions name.
@(private)
SPAWN_CLOEXEC_DEFAULT :: 0x4000

@(private)
READ_SIZE :: 64 * 1024

// AFTER_END is how much is still read once the program is gone: more than a
// pipe holds, so all of its own output, but not what a survivor keeps writing.
@(private)
AFTER_END :: 1024 * 1024

@(private)
Child :: struct {
	p:       ^Process,
	pid:     posix.pid_t,
	input:   posix.FD, // -1 when closed
	outputs: [Stream]posix.FD, // -1 when ended
	taken:   [dynamic]u8, // input being written, up to sent
	sent:    int,
	kill_at: time.Tick,
	asked:   bool, // it knows that it should end, kill_at counts
	killed:  bool,
	gone:    bool,
	buffer:  []u8,
}

@(private)
_work :: proc(job: ^jobs.Job, data: rawptr) {
	p := (^Process)(data)
	p.job = job // start may not have come so far yet
	if p.end.problem != "" do return
	child := Child{p = p, input = -1, outputs = {.Out = -1, .Err = -1}}
	defer {
		_close(&child.input)
		for &fd in child.outputs do _close(&fd)
		delete(child.taken)
		delete(child.buffer)
	}
	sync.lock(&p.mutex)
	stopped := p.stopping
	sync.unlock(&p.mutex)
	problem := strings.clone("stopped before it started") if stopped else _spawn(&child)
	if problem != "" {
		p.end = {.Not_Started, 0, problem}
		_lose_input(&child)
		return
	}
	child.buffer = make([]u8, READ_SIZE)
	_post(p, {kind = .Started})
	_watch(&child)
	for !child.gone {
		_wait(&child)
		free_all(context.temp_allocator)
	}
	for stream in Stream {
		for left := AFTER_END; left > 0 && child.outputs[stream] >= 0; {
			got := _read(&child, stream)
			if got == 0 do break
			left -= got
		}
		// A survivor may keep the pipe open; for the reader it ends here.
		if reader := p.handlers.reader; child.outputs[stream] >= 0 && reader.read != nil do reader.read(p, reader.state, stream, nil)
	}
	// What the program started may outlive it, but not when it was stopped.
	// The group is still its own until the program is reaped.
	sync.lock(&p.mutex)
	p.pid = 0
	if p.stopping do posix.kill(-child.pid, .SIGKILL)
	sync.unlock(&p.mutex)
	status: c.int
	for posix.waitpid(child.pid, &status, {}) < 0 && posix.errno() == .EINTR {}
	if posix.WIFSIGNALED(status) {
		p.end = {how = .Killed, code = int(posix.WTERMSIG(status))}
	} else {
		p.end = {how = .Exited, code = int(posix.WEXITSTATUS(status))}
	}
	_lose_input(&child)
}

// _spawn starts the program with three pipes and returns the problem, or "".
@(private)
_spawn :: proc(child: ^Child) -> string {
	p := child.p
	name := p.argv[0]
	pipes: [3][2]posix.FD = -1
	defer {
		_close(&pipes[0][0])
		_close(&pipes[1][1])
		_close(&pipes[2][1])
	}
	for &pipe, i in pipes {
		if posix.pipe(&pipe) != .OK do return disk.problem(name)
		ours := pipe[1] if i == 0 else pipe[0]
		if i == 0 do child.input = ours
		else do child.outputs[Stream(i - 1)] = ours
		for fd in pipe do posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC))
		posix.fcntl(ours, .SETFL, posix.O_Flags{.NONBLOCK})
	}
	posix.fcntl(child.input, disk.F_SETNOSIGPIPE, c.int(1))

	if p.cwd != "" {
		info: posix.stat_t
		if posix.stat(disk.c_path(p.cwd), &info) != .OK do return disk.problem(p.cwd)
		if !posix.S_ISDIR(info.st_mode) do return fmt.aprintf("%s: not a directory", p.cwd)
	}

	attributes: Attributes
	actions: Actions
	posix_spawnattr_init(&attributes)
	defer posix_spawnattr_destroy(&attributes)
	posix_spawn_file_actions_init(&actions)
	defer posix_spawn_file_actions_destroy(&actions)
	posix_spawnattr_setflags(&attributes, SPAWN_SETSID | SPAWN_SETSIGDEF | SPAWN_CLOEXEC_DEFAULT)
	// An ignored signal stays ignored in a new program unless it is reset.
	signals: posix.sigset_t
	posix.sigemptyset(&signals)
	posix.sigaddset(&signals, .SIGPIPE)
	posix_spawnattr_setsigdefault(&attributes, &signals)
	posix_spawn_file_actions_adddup2(&actions, pipes[0][0], 0)
	posix_spawn_file_actions_adddup2(&actions, pipes[1][1], 1)
	posix_spawn_file_actions_adddup2(&actions, pipes[2][1], 2)
	if p.cwd != "" do posix_spawn_file_actions_addchdir_np(&actions, disk.c_path(p.cwd))

	arguments := make([]cstring, len(p.argv) + 1, context.temp_allocator)
	for argument, i in p.argv do arguments[i] = disk.c_path(argument)
	problem := posix.posix_spawnp(&child.pid, arguments[0], &actions, &attributes, raw_data(arguments), _environment(p.added))
	if problem != .NONE do return fmt.aprintf("%s: %s", name, posix.strerror(problem))
	sync.lock(&p.mutex)
	p.pid = child.pid
	if p.stopping do posix.kill(-p.pid, .SIGTERM) // stop came before there was a pid
	sync.unlock(&p.mutex)
	return ""
}

// _environment returns that of this process with added, which wins.
@(private)
_environment :: proc(added: []string) -> [^]cstring {
	if len(added) == 0 do return posix.environ
	all := make([dynamic]cstring, context.temp_allocator)
	outer: for i := 0; posix.environ[i] != nil; i += 1 {
		name, _, _ := strings.partition(string(posix.environ[i]), "=")
		for variable in added {
			other, _, _ := strings.partition(variable, "=")
			if other == name do continue outer
		}
		append(&all, posix.environ[i])
	}
	for variable in added do append(&all, strings.clone_to_cstring(variable, context.temp_allocator))
	append(&all, nil)
	return raw_data(all)
}

@(private)
_watch :: proc(child: ^Child) {
	p := child.p
	for fd in child.outputs do events.add(p.queue, {ident = uintptr(fd), filter = .Read, flags = {.Add}})
	exit := events.Event{ident = uintptr(child.pid), filter = .Proc, flags = {.Add, .One_Shot}}
	exit.fflags.fproc = {.Exit}
	problem := events.add(p.queue, exit)
	if problem == nil do return
	// Already over, or else it must be: nothing would tell when it is.
	child.gone = true
	if problem != .ESRCH do posix.kill(-child.pid, .SIGKILL)
}

// _wait sleeps until something happens and handles it.
@(private)
_wait :: proc(child: ^Child) {
	until: Maybe(time.Tick)
	if child.asked && !child.killed do until = child.kill_at
	buffer: [8]events.Event
	for event in events.wait(child.p.queue, buffer[:], until) {
		#partial switch event.filter {
		case .Read:
			for fd, stream in child.outputs do if fd >= 0 && uintptr(fd) == event.ident do _read(child, stream)
		case .Write, .User:
			_send(child)
		case .Proc:
			child.gone = true
		}
	}
	_obey(child)
}

// _obey ends the program by force when it was asked to end and its time is up.
@(private)
_obey :: proc(child: ^Child) {
	p := child.p
	sync.lock(&p.mutex)
	stopping, grace := p.stopping, p.grace
	sync.unlock(&p.mutex)
	if !stopping || child.gone do return
	if !child.asked {
		child.asked = true
		child.kill_at = time.tick_add(time.tick_now(), grace)
	}
	if !child.killed && time.tick_diff(time.tick_now(), child.kill_at) <= 0 {
		child.killed = true
		posix.kill(-child.pid, .SIGKILL)
	}
}

// _read passes on one piece of stream and returns its size, 0 when nothing is
// there now.
@(private)
_read :: proc(child: ^Child, stream: Stream) -> int {
	fd := &child.outputs[stream]
	got := posix.read(fd^, raw_data(child.buffer), len(child.buffer))
	if got < 0 {
		#partial switch posix.errno() {
		case .EINTR, .EAGAIN:
			return 0
		}
	}
	if got <= 0 do _close(fd)
	piece := child.buffer[:max(got, 0)]
	reader := &child.p.handlers.reader
	switch {
	case reader.read != nil:
		reader.read(child.p, reader.state, stream, piece)
	case len(piece) > 0:
		bytes := make([]u8, len(piece))
		copy(bytes, piece)
		if !_post(child.p, {kind = .Output, stream = stream, bytes = bytes}) do delete(bytes)
	}
	return len(piece)
}

// _send writes what the program takes without waiting. When its pipe is full
// it asks to be told once there is room.
@(private)
_send :: proc(child: ^Child) {
	p := child.p
	if child.input < 0 {
		_lose_input(child)
		return
	}
	for {
		if child.sent == len(child.taken) && !_take(child) do return
		rest := child.taken[child.sent:]
		n := posix.write(child.input, raw_data(rest), len(rest))
		if n >= 0 {
			child.sent += n
			sync.lock(&p.mutex)
			p.unsent -= n
			empty := p.unsent == 0
			sync.unlock(&p.mutex)
			if empty do _post(p, {kind = .Drained})
			continue
		}
		#partial switch posix.errno() {
		case .EINTR:
		case .EAGAIN:
			events.add(p.queue, {ident = uintptr(child.input), filter = .Write, flags = {.Add, .One_Shot}})
			return
		case: // nobody reads it any more
			_close(&child.input)
			_lose_input(child)
			return
		}
	}
}

// _take swaps in the next input. Without any it closes the pipe if the owner
// is finished with it, and returns false.
@(private)
_take :: proc(child: ^Child) -> bool {
	p := child.p
	clear(&child.taken)
	child.sent = 0
	sync.lock(&p.mutex)
	defer sync.unlock(&p.mutex)
	child.taken, p.input = p.input, child.taken
	if len(child.taken) > 0 do return true
	if p.closing {
		p.closed = true
		_close(&child.input)
	}
	return false
}

// _lose_input drops what can no longer be written, so that the owner does not
// wait for it.
@(private)
_lose_input :: proc(child: ^Child) {
	p := child.p
	sync.lock(&p.mutex)
	p.closed = true
	lost := p.unsent > 0
	p.unsent = 0
	clear(&p.input)
	sync.unlock(&p.mutex)
	clear(&child.taken)
	child.sent = 0
	if lost do _post(p, {kind = .Drained})
}

@(private)
_close :: proc(fd: ^posix.FD) {
	if fd^ >= 0 do posix.close(fd^)
	fd^ = -1
}
