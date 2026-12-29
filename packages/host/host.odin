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
// mouse buttons, and moves while one is down, reported in SGR form.
@(private)
ENTER :: "\x1b[?1049h\x1b[>1u\x1b[?2004h\x1b[?1002h\x1b[?1006h"
@(private)
LEAVE :: "\x1b[?1006l\x1b[?1002l\x1b[?2004l\x1b[<u\x1b[0 q\x1b[?25h\x1b[?1049l"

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
	fed := time.tick_now() // when the last input came
	for !e.quit {
		if !_run_outside(e) do return .Hung_Up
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
		pause := i32(ANSWER_MS if decoder.asked || editor.reads_clipboard(e) else ESCAPE_MS)
		if keys.waiting(&decoder) do timeout = pause
		if t := editor.timeout_ms(e); t >= 0 && (timeout < 0 || t < timeout) {
			timeout = t
		}
		if len(e.graphics.queue) > 0 && !keys.waiting(&decoder) do timeout = 0
		ready := posix.poll(&polls[0], len(polls), timeout)
		if ready < 0 do continue // a signal; it is in the pipe

		if .IN in polls[2].revents {
			if _told_to_end() do return .Hung_Up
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
			fed = time.tick_now()
		} else if polls[0].revents != {} {
			return .Hung_Up
		}
		// The wait may have ended for a timer, long before the pause was over.
		settled := ready == 0 && time.tick_since(fed) >= time.Duration(pause) * time.Millisecond
		for !e.quit {
			key := keys.next(&decoder, settled) or_break
			switch {
			case key.name != .Reply:
				editor.press(e, key)
			case strings.has_prefix(key.text, keys.REPLY_CLIPBOARD):
				_take_clipboard(e, key.text[len(keys.REPLY_CLIPBOARD):])
			case:
				_answered(&pictures, e, &decoder, key.text)
			}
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
ASK_CLIPBOARD :: "\x1b]52;c;?\x1b\\"

// _take_clipboard takes the answer to ASK_CLIPBOARD: "c;" and base64. One that
// nobody asked for counts for nothing.
@(private)
_take_clipboard :: proc(e: ^editor.Editor, answer: string) {
	if !editor.reads_clipboard(e) do return
	_, _, encoded := strings.partition(answer, ";")
	// The decoder does not survive an answer that is all padding.
	text, err := base64.decode(strings.trim_right(encoded, "="), allocator = context.temp_allocator)
	editor.clipboard_came(e, string(text) if err == nil else "")
}

@(private)
_send_clipboard :: proc(e: ^editor.Editor) {
	if len(e.clipboard) > 0 {
		encoded, _ := base64.encode(e.clipboard[:], allocator = context.temp_allocator)
		_send(transmute([]u8)strings.concatenate({"\x1b]52;c;", encoded, "\x1b\\"}, context.temp_allocator))
		clear(&e.clipboard)
	}
	// Keys wait after a question, so what was copied was copied before it.
	if e.clipboard_read.wanted {
		e.clipboard_read.wanted = false
		_send(transmute([]u8)string(ASK_CLIPBOARD))
	}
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
_notice :: proc "c" (signal: posix.Signal) {
	byte := [1]u8{u8(signal)}
	posix.write(signals[1], &byte[0], 1)
}

// _told_to_end takes the signals out of the pipe. The others only wake.
@(private)
_told_to_end :: proc() -> (told: bool) {
	received: [16]u8
	n := posix.read(signals[0], &received[0], len(received))
	for signal in received[:max(n, 0)] do told ||= posix.Signal(signal) != SIGWINCH && posix.Signal(signal) != .SIGCHLD
	return
}

@(private)
_catch_signals :: proc() {
	ignore := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigaction(.SIGPIPE, &ignore, nil)

	notice := posix.sigaction_t{sa_handler = _notice}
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
