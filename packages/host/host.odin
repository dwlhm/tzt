package host

// Runs an editor in the terminal this process was started from.

import "core:encoding/base64"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "term:pty"
import "tzt:editor"
import "tzt:keys"

// ESCAPE_MS is how long the rest of an escape sequence may take to arrive
// before a lone ESC counts as the Escape key.
@(private)
ESCAPE_MS :: 25

// ANSWER_MS is the same while the terminal answers, which it may do slowly and
// in parts from far away.
@(private)
ANSWER_MS :: 250

// INITIAL_WAIT_MS is how long startup waits for what it opens before
// drawing an empty frame first, avoiding a redundant double redraw on fast disk.
@(private)
INITIAL_WAIT_MS :: 2

// Alternate screen, kitty keys (so Escape is never ambiguous), bracketed paste,
// mouse buttons reported in SGR form.
@(private)
ENTER :: "\x1b[?1049h\x1b[>1u\x1b[?2004h\x1b[?1000h\x1b[?1006h"
@(private)
LEAVE :: "\x1b[?1006l\x1b[?1000l\x1b[?2004l\x1b[<u\x1b[0 q\x1b[?25h\x1b[?1049l"

@(private)
IN :: posix.FD(0)
@(private)
OUT :: posix.FD(1)

// Signals reach the loop through a pipe; the terminal is given back even
// when the process is about to die.
@(private)
signals: [2]posix.FD
@(private)
saved: pty.Tty_Saved

Exit :: enum {
	Done,
	No_Terminal,
	Hung_Up, // the terminal went away or the process was told to end
}

run :: proc(e: ^editor.Editor) -> Exit {
	if !posix.isatty(IN) || !posix.isatty(OUT) || posix.pipe(&signals) != .OK do return .No_Terminal
	for fd in signals do posix.fcntl(fd, .SETFL, posix.O_Flags{.NONBLOCK})
	if !pty.tty_raw_enter(IN, &saved) do return .No_Terminal
	defer _leave()
	_catch_signals()
	_send(transmute([]u8)string(ENTER))
	_measure(e)
	// A session takes several jobs, one after the other.
	begin := time.tick_now()
	for e.hold.active {
		left := INITIAL_WAIT_MS - i32(time.duration_milliseconds(time.tick_since(begin)))
		wake := posix.pollfd{fd = e.jobs.wake[0], events = {.IN}}
		if left <= 0 || posix.poll(&wake, 1, left) <= 0 do break
		editor.collect(e)
	}

	decoder: keys.Decoder
	defer keys.destroy(&decoder)
	pictures: Pictures
	empty_reads := 0
	for !e.quit {
		_send(editor.draw(e))
		_send_clipboard(e)
		_ask(&pictures, e, &decoder)
		_send_pictures(&pictures, e)
		free_all(context.temp_allocator)
		if e.quit do break

		polls := [3]posix.pollfd {
			{fd = IN, events = {.IN}},
			{fd = e.jobs.wake[0], events = {.IN}},
			{fd = signals[0], events = {.IN}},
		}
		timeout := i32(-1)
		if keys.waiting(&decoder) do timeout = ANSWER_MS if decoder.asked else ESCAPE_MS
		if t := editor.timeout_ms(e); t >= 0 && (timeout < 0 || t < timeout) {
			timeout = t
		}
		if len(e.graphics.queue) > 0 && !keys.waiting(&decoder) do timeout = 0
		ready := posix.poll(&polls[0], len(polls), timeout)
		if ready < 0 do continue // a signal; it is in the pipe

		if .IN in polls[2].revents {
			received: [16]u8
			n := posix.read(signals[0], &received[0], len(received))
			for signal in received[:max(n, 0)] do if posix.Signal(signal) != SIGWINCH do return .Hung_Up
			_measure(e)
		}
		if .IN in polls[0].revents {
			bytes: [64 * 1024]u8 = ---
			n := posix.read(IN, &bytes[0], len(bytes))
			// One empty read may be input that was flushed; a terminal that is
			// gone keeps answering like that.
			empty_reads = empty_reads + 1 if n == 0 else 0
			if empty_reads > 1 do return .Hung_Up
			if n > 0 do keys.feed(&decoder, bytes[:n])
		} else if polls[0].revents != {} {
			return .Hung_Up
		}
		for !e.quit {
			key := keys.next(&decoder, settle = ready == 0) or_break
			if key.name == .Reply do _answered(&pictures, e, &decoder, key.text)
			else do editor.press(e, key)
		}
		if .IN in polls[1].revents do editor.collect(e)
		editor.tick(e)
	}
	return .Done
}

@(private)
_measure :: proc(e: ^editor.Editor) {
	columns, rows, width, height, ok := pty.tty_size(OUT)
	if !ok do columns, rows = 80, 24
	editor.set_size(e, int(rows), int(columns))
	editor.set_cell(e, int(width / columns), int(height / rows))
}

@(private)
_send :: proc(bytes: []u8) {
	for rest := bytes; len(rest) > 0; {
		n := posix.write(OUT, raw_data(rest), len(rest))
		if n >= 0 {
			rest = rest[n:]
			continue
		}
		#partial switch posix.errno() {
		case .EINTR:
		case .EAGAIN:
			poll := posix.pollfd{fd = OUT, events = {.OUT}}
			posix.poll(&poll, 1, -1)
		case:
			return // the terminal is gone; reading will say so
		}
	}
}

@(private)
_send_clipboard :: proc(e: ^editor.Editor) {
	if len(e.clipboard) == 0 do return
	encoded, _ := base64.encode(e.clipboard[:], allocator = context.temp_allocator)
	_send(transmute([]u8)strings.concatenate({"\x1b]52;c;", encoded, "\x1b\\"}, context.temp_allocator))
	clear(&e.clipboard)
}

@(private)
_leave :: proc "contextless" () {
	if !saved.active do return
	_forget_pictures()
	posix.write(OUT, raw_data(string(LEAVE)), len(LEAVE))
	posix.tcsetattr(IN, .TCSAFLUSH, &saved.termios)
	saved.active = false
}

@(private)
SIGWINCH :: posix.Signal(28)

@(private)
_catch_signals :: proc() {
	ignore := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigaction(.SIGPIPE, &ignore, nil)

	notice := posix.sigaction_t {
		sa_handler = proc "c" (signal: posix.Signal) {
			byte := [1]u8{u8(signal)}
			posix.write(signals[1], &byte[0], 1)
		},
	}
	for signal in ([]posix.Signal{SIGWINCH, .SIGTERM, .SIGHUP, .SIGINT}) do posix.sigaction(signal, &notice, nil)

	crash := posix.sigaction_t {
		sa_flags = {.RESETHAND},
		sa_handler = proc "c" (signal: posix.Signal) {
			_leave()
			posix.raise(signal)
		},
	}
	for signal in ([]posix.Signal{.SIGTRAP, .SIGSEGV, .SIGBUS, .SIGILL, .SIGABRT, .SIGFPE}) do posix.sigaction(signal, &crash, nil)
}
