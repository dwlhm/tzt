package host

// Lends the terminal to another program, such as a login that asks for things.

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "term:pty"
import "tzt:editor"

// LEND undoes ENTER, but stays on the alternate screen, where the pictures are.
@(private)
LEND :: "\x1b[?1006l\x1b[?1002l\x1b[?2004l\x1b[<u\x1b[0 q\x1b[0m\x1b[?25h\x1b[2J\x1b[H"

// GRACE_MS is how long the program may take to end when tzt itself has to.
@(private)
GRACE_MS :: 2000

// _run_outside runs what waits for the terminal. It is not ok when the terminal
// cannot be taken back, or tzt was told to end meanwhile.
@(private)
_run_outside :: proc(e: ^editor.Editor) -> bool {
	if len(e.outside.command) == 0 do return true
	// Its keys may send signals to both, as long as they are not raw. Caught ones
	// are not caught in the program, but ignored ones would be ignored there, too.
	caught := posix.sigaction_t{sa_handler = proc "c" (_: posix.Signal) {}}
	usual := posix.sigaction_t{sa_handler = auto_cast posix.SIG_DFL}
	noticed := posix.sigaction_t{sa_handler = _notice, sa_flags = {.RESTART}}
	old: [4]posix.sigaction_t
	posix.sigaction(.SIGCHLD, &noticed, &old[3])
	posix.sigaction(.SIGINT, &caught, &old[0])
	posix.sigaction(.SIGQUIT, &caught, &old[1])
	posix.sigaction(.SIGPIPE, &usual, &old[2])
	_send(transmute([]u8)string(LEND))
	posix.tcsetattr(IN, .TCSAFLUSH, &saved.termios)
	saved.active = false
	problem, told := _run(e.outside)
	// It may have left the terminal in any state, which is not the one to go back
	// to at the end.
	posix.tcsetattr(IN, .TCSAFLUSH, &saved.termios)
	back := pty.tty_raw_enter(IN, &saved)
	posix.sigaction(.SIGINT, &old[0], nil)
	posix.sigaction(.SIGQUIT, &old[1], nil)
	posix.sigaction(.SIGPIPE, &old[2], nil)
	posix.sigaction(.SIGCHLD, &old[3], nil)

	if !back do return false
	_send(transmute([]u8)string(ENTER))
	if told do return false
	_measure(e)
	editor.outside_over(e, problem)
	return true
}

// _run returns why the program did not do its work, or "", and whether tzt was
// told to end before that.
@(private)
_run :: proc(o: editor.Outside) -> (problem: string, told: bool) {
	own, _ := os.environ(context.temp_allocator)
	environment := make([dynamic]string, context.temp_allocator)
	name_of :: proc(variable: string) -> string {
		name, _, _ := strings.partition(variable, "=")
		return name
	}
	outer: for variable in own {
		for other in o.environment do if name_of(other) == name_of(variable) do continue outer
		append(&environment, variable)
	}
	append(&environment, ..o.environment)
	program, err := os.process_start({
		working_dir = o.directory, command = o.command, env = environment[:],
		stdin = os.stdin, stdout = os.stdout, stderr = os.stderr,
	})
	if err != nil do return fmt.tprintf("it could not be started: %s", os.error_string(err)), false
	status: c.int
	status, problem, told = _await(posix.pid_t(program.pid))
	switch {
	case problem != "":
	case posix.WIFSIGNALED(status): problem = fmt.tprintf("it was ended by signal %d", int(posix.WTERMSIG(status)))
	case posix.WEXITSTATUS(status) != 0: problem = fmt.tprintf("it ended with exit code %d", posix.WEXITSTATUS(status))
	}
	return
}

// _await sleeps until the program is over: SIGCHLD comes through the pipe of
// the signals, too. When tzt is told to end, so is the program, by force once
// its time is up.
@(private)
_await :: proc(pid: posix.pid_t) -> (status: c.int, problem: string, told: bool) {
	asked: time.Tick
	killed := false
	for {
		switch posix.waitpid(pid, &status, {.NOHANG}) {
		case pid: return
		case -1:
			if errno := posix.errno(); errno != .EINTR do return 0, fmt.tprintf("it cannot be waited for: %s", posix.strerror(errno)), told
		}
		left := i32(-1)
		if told && !killed {
			left = max(GRACE_MS - i32(time.duration_milliseconds(time.tick_since(asked))), 0)
			if left == 0 {
				posix.kill(pid, .SIGKILL)
				killed, left = true, -1
			}
		}
		poll := posix.pollfd{fd = signals[0], events = {.IN}}
		if posix.poll(&poll, 1, left) > 0 && _told_to_end() && !told {
			told, asked = true, time.tick_now()
			posix.kill(pid, .SIGTERM)
		}
	}
}
