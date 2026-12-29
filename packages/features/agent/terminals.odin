package agent

// Commands that the agent runs through tzt. The person is asked before each of
// them, with all that it is given, and it starts only in a directory of the
// session. What it writes is kept for the agent up to a limit; the person can
// watch it in a document of its own, which never opens by itself.

import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:unicode"
import "core:unicode/utf8"
import "tzt:buffer"
import "tzt:disk"
import "tzt:editor"
import "tzt:process"
import "tzt:rope"
import "tzt:rpc"

// TERMINAL stands before the number of one, where a line leads to it.
@(private)
TERMINAL :: "terminal "

// TERMINAL_ID is TERMINAL for the agent.
@(private)
TERMINAL_ID :: "terminal-"

// OUTPUT_MAX is the most that is kept of what a command writes, and what the
// document of one shows. KEPT_MAX is what is left of it once the agent has
// released the terminal.
@(private)
OUTPUT_MAX :: 1024 * 1024
@(private)
KEPT_MAX :: 64 * 1024

// RUNNING_MAX is how many commands may run or wait at once.
@(private)
RUNNING_MAX :: 32

// TERMINAL_LINES is how much of its end the result of a tool shows.
@(private)
TERMINAL_LINES :: 20

@(private)
SHELL :: "/bin/sh"

@(private)
Terminal :: struct {
	a:           ^Agent,
	talk:        ^Talk, // who asked for it; nil: its session is over
	number:      int,
	asked:       string, // JSON, of the request that made it, until that is answered
	title:       string,
	command:     []string,
	environment: []string, // NAME=value
	cwd:         string, // as asked for
	limit:       int,
	end:         process.End, // once it is over; without problem
	process:     ^process.Process, // nil: it does not run
	over:        bool,
	stopped:     bool, // by the person
	out:         [dynamic]u8,
	cut:         bool, // out has lost its start
	waiting:     [dynamic]string, // JSON, of the requests that wait for its end
	released:    bool, // the agent cannot name it any more
	part:        int, // where the conversation tells of it, or -1
	document:    u64, // 0: nobody has looked at it
	plain:       Plain, // of what document shows
}

@(private)
_ask_terminal :: proc(t: ^Talk, id: string, params: json.Object) {
	command, _ := params["command"].(json.String)
	cwd := _text_of(params, "cwd").? or_else t.cwd
	list, _ := params["args"].(json.Array)
	variables, _ := params["env"].(json.Array)
	limit := OUTPUT_MAX
	if wanted, given := params["outputByteLimit"]; given && wanted != nil do limit = clamp(rpc.integer(wanted), 0, OUTPUT_MAX)

	arguments := make([dynamic]string, context.temp_allocator)
	whole := command != "" && strings.index_byte(command, 0) < 0
	for item in list {
		text, ok := item.(json.String)
		whole &&= ok && strings.index_byte(text, 0) < 0
		append(&arguments, text)
	}
	environment := make([dynamic]string, context.temp_allocator)
	for item in variables {
		variable, _ := item.(json.Object)
		name, _ := variable["name"].(json.String)
		value, ok := variable["value"].(json.String)
		whole &&= ok && name != "" && strings.index_any(name, "=\x00") < 0 && strings.index_byte(value, 0) < 0
		append(&environment, fmt.tprintf("%s=%s", name, value))
	}
	running := 0
	for other in t.a.terminals do if other.process != nil do running += 1
	for q in t.a.questions do if q.terminal != nil do running += 1
	switch {
	case !whole:
		_refuse(t, id, INVALID_PARAMS, "a command, its arguments and its environment must be texts")
		return
	case !_at_work(t):
		_refuse(t, id, CANCELLED, "no turn is running")
		return
	case running >= RUNNING_MAX:
		_refuse(t, id, INTERNAL_ERROR, "too many commands are running already")
		return
	}
	if _, problem := _place_to_run(t, cwd); problem != "" {
		_refuse(t, id, INVALID_PARAMS, problem)
		return
	}

	term := new(Terminal)
	term.a, term.talk, term.limit, term.part = t.a, t, limit, -1
	term.asked, term.cwd = strings.clone(id), strings.clone(cwd)
	term.environment = _clone_all(environment[:])
	b := strings.builder_make(context.temp_allocator)
	// Many agents write a whole line for a shell here.
	line := len(list) == 0 && _needs_shell(command)
	if line {
		term.command = _clone_all({SHELL, "-c", command})
		_write_quoted(&b, "Command, run by " + SHELL + ":", _clone_visible(command, context.temp_allocator))
		term.title = _clone_visible(rpc.one_line(command))
	} else {
		term.command = make([]string, len(arguments) + 1)
		term.command[0] = strings.clone(command)
		for text, i in arguments do term.command[i + 1] = strings.clone(text)
		shown := strings.builder_make(context.temp_allocator)
		for text, i in term.command do fmt.sbprintf(&shown, "%s%s", " " if i > 0 else "", _as_word(text))
		term.title = _clone_visible(strings.to_string(shown))
		_write_quoted(&b, "Command:", term.title)
	}
	_write_quoted(&b, "In:", _clone_visible(cwd, context.temp_allocator))
	if len(environment) > 0 {
		given := strings.builder_make(context.temp_allocator)
		for variable in environment {
			fmt.sbprintf(&given, "%s%s\n", _clone_visible(_as_word(variable), context.temp_allocator), STEERS if _steers(variable) else "")
		}
		_write_quoted(&b, "With these in its environment:", strings.to_string(given))
	}
	q := new(Question)
	q.terminal, q.title = term, fmt.aprintf("run %s", _cut_title(term.title))
	q.text = strings.clone(strings.to_string(b))
	q.options = make([]Option, 2)
	q.options[0], q.options[1] = _option(0, RUN, "Run it", ""), _option(1, REFUSE, "Do not run it", "")
	_put_question(t, q)
}

// STEERS marks a variable for which _steers is true.
@(private)
STEERS :: "   <- this can change which programs run"

// _as_word puts quotes around what would not be seen as one word.
@(private)
_as_word :: proc(text: string) -> string {
	if text != "" && !strings.contains_any(text, "\"'\\") && strings.index_proc(text, unicode.is_space) < 0 do return text
	return fmt.tprintf(`"%s"`, rpc.escape(text))
}

@(private)
_needs_shell :: proc(command: string) -> bool {
	if !strings.contains_any(command, " \t\n|&;<>()$`\\\"'*?[]#~={}!") do return false
	info: posix.stat_t // else it may be a program with such a name
	return !strings.has_prefix(command, "/") || posix.stat(disk.c_path(command), &info) != .OK
}

// _place_to_run returns cwd without links, if a command of t may start there.
@(private)
_place_to_run :: proc(t: ^Talk, cwd: string) -> (real, problem: string) {
	if !strings.has_prefix(cwd, "/") || strings.index_byte(cwd, 0) >= 0 do return "", "cwd must be absolute"
	there: bool
	real, there = disk.real_path(cwd)
	info: posix.stat_t
	if !there || posix.stat(disk.c_path(real), &info) != .OK || !posix.S_ISDIR(info.st_mode) do return "", "cwd is no directory"
	for root in _root(t).roots {
		if real == root do return
		if _, inside := _within(root, real); inside do return
	}
	return "", "cwd is outside of the directories of the session"
}

@(private)
_terminal_answered :: proc(t: ^Talk, term: ^Terminal, yes: bool) {
	real, problem := _place_to_run(t, term.cwd) // it may be another one by now
	if !yes do problem = "the person does not allow it"
	if problem != "" {
		_refuse(t, term.asked, INTERNAL_ERROR, problem)
		_free_terminal(term)
		return
	}
	t.a.started += 1
	term.number = t.a.started
	append(&t.a.terminals, term)
	term.process = process.start(&t.a.e.jobs, term.command, real, {
		data = term,
		started = proc(_: ^process.Process, data: rawptr) {
			term := (^Terminal)(data)
			t := term.talk
			if t == nil do return
			_reply(t, term.asked, fmt.tprintf(`{{"terminalId":"%s%d"}}`, TERMINAL_ID, term.number))
			_answer_asked(term)
			_speak(t, .Work)
			t.fresh = true
			_put_line(t, "* %s%d: %s", TERMINAL, term.number, term.title)
			if _hears(t) do term.part = _newest(t)
			t.fresh = true
			_tell(t)
		},
		output = proc(_: ^process.Process, data: rawptr, _: process.Stream, bytes: []u8) {
			_terminal_says((^Terminal)(data), bytes)
		},
		ended = _terminal_ended,
	}, term.environment)
	process.close_input(term.process) // nobody could type there
}

@(private)
_answer_asked :: proc(term: ^Terminal) {
	delete(term.asked)
	term.asked = ""
}

@(private)
_terminal_says :: proc(term: ^Terminal, bytes: []u8) {
	append(&term.out, ..bytes)
	// Only now and then, so that not all of it is moved each time.
	if len(term.out) > 2 * term.limit do _cut_output(term, term.limit)
	d := editor.document_of_id(term.a.e, term.document)
	if d == nil do return
	b := strings.builder_make(context.temp_allocator)
	erase := _write_plain(&term.plain, &b, bytes)
	_show_output(term, d, strings.to_string(b), erase)
}

// _cut_output keeps the end of what was written, from the start of a character.
@(private)
_cut_output :: proc(term: ^Terminal, limit: int) {
	at := _tail_start(term.out[:], limit)
	if at == 0 do return
	remove_range(&term.out, 0, at)
	term.cut = true
}

@(private)
_tail_start :: proc(bytes: []u8, limit: int) -> int {
	at := max(len(bytes) - limit, 0)
	if at == 0 do return 0
	for skipped := 0; skipped < utf8.UTF_MAX - 1 && at < len(bytes) && !utf8.rune_start(bytes[at]); skipped += 1 do at += 1
	return at
}

// _show_output adds to the document. erase: its last line was written over.
@(private)
_show_output :: proc(term: ^Terminal, d: ^editor.Document, text: string, erase: bool) {
	e := term.a.e
	if size := rope.length(d.text); erase {
		start := rope.line_start(d.text, rope.line_count(d.text) - 1)
		if start < size do editor.change_document(e, d, {{start, size, nil}})
	}
	editor.append_text(e, d, text, follow = true)
	if size := rope.length(d.text); size > 2 * OUTPUT_MAX {
		at := size - OUTPUT_MAX
		start := rope.line_start(d.text, rope.line_of(d.text, at))
		if at - start > OUTPUT_MAX / 2 { // a line without end is cut inside
			start = at
			next: [utf8.UTF_MAX - 1]u8
			for c in rope.read(d.text, at, next[:]) {
				if utf8.rune_start(c) do break
				start += 1
			}
		}
		editor.change_document(e, d, {{0, start, nil}})
	}
	buffer.forget_steps(&d.buffer) // nobody made them
	d.saved = d.state
}

@(private)
_terminal_ended :: proc(_: ^process.Process, data: rawptr, end: process.End) {
	term := (^Terminal)(data)
	term.process, term.over = nil, true
	term.end = {end.how, end.code, ""}
	t := term.talk
	if t == nil {
		_forget_terminal(term)
		return
	}
	defer _tell(t)
	if end.how == .Not_Started {
		_refuse(t, term.asked, INTERNAL_ERROR, end.problem)
		_speak(t, .Work)
		_put_line(t, "* failed: %s: %s", term.title, _clone_visible(end.problem, context.temp_allocator))
		_forget_terminal(term)
		return
	}
	for id in term.waiting {
		_reply(t, id, _exit_status(term))
		delete(id)
	}
	clear(&term.waiting)
	_set_outcome(t, term.part, .Stopped if term.stopped else .Good if end.how == .Exited && end.code == 0 else .Bad)
	if d := editor.document_of_id(term.a.e, term.document); d != nil {
		_show_output(term, d, fmt.tprintf("\n%s\n", _exit_words(term)), false)
		editor.set_notice(d, "over")
		d.growing = false
	}
	_block_reviews(t.a)
	if term.released do _shorten_released(t)
}

@(private)
_exit_status :: proc(term: ^Terminal) -> string {
	if term.end.how == .Killed do return fmt.tprintf(`{{"exitCode":null,"signal":"%v"}}`, posix.Signal(term.end.code))
	return fmt.tprintf(`{{"exitCode":%d,"signal":null}}`, term.end.code)
}

@(private)
_exit_words :: proc(term: ^Terminal) -> string {
	switch {
	case !term.over: return "[still running]"
	case term.end.how == .Killed: return fmt.tprintf("[ended by %v]", posix.Signal(term.end.code))
	}
	return fmt.tprintf("[exit code %d]", term.end.code)
}

// _use_terminal does what the agent wants of one that it has.
@(private)
_use_terminal :: proc(t: ^Talk, id, method: string, params: json.Object) {
	term := _terminal_named(t, _text_of(params, "terminalId").? or_else "")
	if term == nil {
		_refuse(t, id, NOT_FOUND, "no such terminal")
		return
	}
	switch method {
	case "terminal/output":
		out := term.out[_tail_start(term.out[:], term.limit):]
		_reply(t, id, fmt.tprintf(
			`{{"output":"%s","truncated":%v%s%s}}`, rpc.escape(string(out)), term.cut || len(out) < len(term.out),
			`,"exitStatus":` if term.over else "", _exit_status(term) if term.over else "",
		))
	case "terminal/wait_for_exit":
		if term.over do _reply(t, id, _exit_status(term))
		else do append(&term.waiting, strings.clone(id))
	case "terminal/kill":
		if term.process != nil do process.stop(term.process)
		_reply(t, id, "{}")
	case "terminal/release":
		if term.process != nil do process.stop(term.process)
		for waiter in term.waiting {
			_refuse(t, waiter, NOT_FOUND, "the terminal was released")
			delete(waiter)
		}
		clear(&term.waiting)
		term.released = true
		_reply(t, id, "{}")
		if term.over do _shorten_released(t)
	}
}

// _terminal_named returns the one that the agent of t calls id, or nil.
@(private)
_terminal_named :: proc(t: ^Talk, id: string) -> ^Terminal {
	if !strings.has_prefix(id, TERMINAL_ID) do return nil
	number, ok := strconv.parse_int(id[len(TERMINAL_ID):], 10)
	term := _terminal(t.a, number) if ok else nil
	if term == nil || term.released || term.talk == nil || _root(term.talk) != _root(t) do return nil
	return term
}

// _shorten_released keeps little of those that only the person can still see,
// and nothing of the oldest of many.
@(private)
_shorten_released :: proc(t: ^Talk) {
	MANY :: 20
	kept := 0
	#reverse for term in t.a.terminals {
		if term.talk == nil || !term.released || !term.over || _root(term.talk) != _root(t) do continue
		kept += 1
		if kept > MANY {
			_forget_terminal(term)
			continue
		}
		_cut_output(term, KEPT_MAX)
		shrink(&term.out)
	}
}

@(private)
_running_terminals :: proc(t: ^Talk) -> (count: int) {
	for term in t.a.terminals do if term.process != nil && term.talk != nil && (term.talk == t || _root(term.talk) == t) do count += 1
	return
}

// _stop_terminals is for a person who wants no more of what t does. A child that
// goes on keeps its own.
@(private)
_stop_terminals :: proc(t: ^Talk) {
	for term in t.a.terminals do if term.process != nil && term.talk == t {
		term.stopped = true
		process.stop(term.process)
	}
}

// _end_terminals is for a session that is over. What was watched stays to be
// read.
@(private)
_end_terminals :: proc(t: ^Talk, close: bool) {
	#reverse for term in t.a.terminals do if term.talk == t {
		term.talk = nil
		if d := editor.document_of_id(t.a.e, term.document); d != nil {
			editor.set_notice(d, "over")
			d.growing = false
			if close do editor.close_document(t.a.e, d)
		}
		term.document = 0
		if term.process != nil do process.stop(term.process) // its end frees it
		else do _forget_terminal(term)
	}
}

@(private)
_forget_terminal :: proc(term: ^Terminal) {
	a := term.a
	for other, i in a.terminals do if other == term {
		ordered_remove(&a.terminals, i)
		break
	}
	_free_terminal(term)
}

@(private)
_free_terminal :: proc(term: ^Terminal) {
	delete(term.asked)
	delete(term.title)
	delete(term.cwd)
	_delete_all(term.command)
	_delete_all(term.environment)
	delete(term.out)
	for id in term.waiting do delete(id)
	delete(term.waiting)
	free(term)
}

// _withdraw_wait is for a request to wait that the agent takes back.
@(private)
_withdraw_wait :: proc(t: ^Talk, id: string) {
	for term in t.a.terminals do if term.talk != nil && _root(term.talk) == t do for waiter, i in term.waiting do if waiter == id {
		_refuse(t, id, CANCELLED, "the agent took it back")
		delete(waiter)
		ordered_remove(&term.waiting, i)
		return
	}
}

@(private)
_terminal :: proc(a: ^Agent, number: int) -> ^Terminal {
	for term in a.terminals do if term.number == number do return term
	return nil
}

@(private)
_cmd_terminal :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	number, is_number := strconv.parse_int(strings.trim_space(arguments), 10)
	term := _terminal(a, number) if is_number else nil
	if term == nil || term.talk == nil {
		editor.fail(e, "Usage: agent-terminal <number>" if !is_number else "That command is not kept any more")
		return
	}
	if d := editor.document_of_id(e, term.document); d != nil {
		editor.show(e, d)
		return
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "$ %s\nIt runs in %s. :agent-cancel stops it, Esc leaves.\n\n", term.title, _clone_visible(term.cwd, context.temp_allocator))
	if term.cut do strings.write_string(&b, "[what it wrote first is not kept]\n")
	term.plain = {}
	written := strings.builder_make(context.temp_allocator)
	_ = _write_plain(&term.plain, &written, term.out[:])
	strings.write_string(&b, strings.to_string(written))
	if term.over do fmt.sbprintf(&b, "\n%s\n", _exit_words(term))
	sheet := new(Sheet)
	sheet.cwd = strings.clone(term.cwd)
	d := editor.new_scratch(e, fmt.tprintf("%s/terminal/%d", _root(term.talk).path, term.number), {
		follow = _follow_sheet, forget = _forget_sheet, dismissable = true,
		parent = proc(state: rawptr, _: string) -> string {return (^Sheet)(state).cwd},
	}, sheet, b.buf[:])
	if d == nil do return
	term.document = d.id
	d.bare, d.growing = true, !term.over
	editor.set_notice(d, "over" if term.over else "running")
	editor.move(d, rope.line_start(d.text, max(rope.line_count(d.text) - 1, 0)))
}

// _terminal_in_view returns the one whose document is in view, or nil.
@(private)
_terminal_in_view :: proc(a: ^Agent) -> ^Terminal {
	for term in a.terminals do if term.document != 0 && term.document == a.e.current.id do return term
	return nil
}

// _terminal_tail is what the result of a tool shows of a command.
@(private)
_terminal_tail :: proc(term: ^Terminal) -> string {
	plain: Plain
	written := strings.builder_make(context.temp_allocator)
	_ = _write_plain(&plain, &written, term.out[_tail_start(term.out[:], KEPT_MAX):])
	text := strings.trim_right_space(strings.to_string(written))
	at, count := len(text), 0
	for at > 0 && count < TERMINAL_LINES {
		at = max(strings.last_index_byte(text[:at], '\n'), 0)
		count += 1
	}
	b := strings.builder_make(context.temp_allocator)
	if at > 0 || term.cut do fmt.sbprintf(&b, "[only the end; Enter on \"%s%d\" above shows more]\n", TERMINAL, term.number)
	if text != "" do fmt.sbprintf(&b, "%s\n", strings.trim_prefix(text[at:], "\n"))
	if !term.over || term.end.how == .Killed || term.end.code != 0 do fmt.sbprintf(&b, "%s\n", _exit_words(term))
	return strings.to_string(b)
}

// Plain is where the output of a program is taken apart. All that would do
// something in a terminal is left out, so it can only be read.
@(private)
Plain :: struct {
	at:    enum {
		Text,
		Escape, // behind ESC
		Middle, // of an escape with more than one byte, such as a character set
		Control, // a CSI
		Words, // a text for the terminal, such as OSC
		Words_Escape, // ESC in that
	},
	back:  bool, // a carriage return came last
	half:  [utf8.UTF_MAX]u8, // the start of a character whose rest is still to come
	count: int,
}

// _write_plain adds bytes as text to b, which holds nothing else. erase: the line
// that was not finished before is written over.
@(private)
_write_plain :: proc(p: ^Plain, b: ^strings.Builder, bytes: []u8) -> (erase: bool) {
	ESC, BELL, CANCEL, SUBSTITUTE :: 0x1b, 0x07, 0x18, 0x1a
	put :: proc(p: ^Plain, b: ^strings.Builder, text: string, erase: ^bool) {
		if p.back && text != "\n" {
			line := strings.last_index_byte(strings.to_string(b^), '\n') + 1
			if line == 0 do erase^ = true
			resize(&b.buf, line)
		}
		p.back = false
		_write_visible(b, text)
	}
	for c in bytes {
		switch p.at {
		case .Escape:
			switch c {
			case '[': p.at = .Control
			case ']', 'P', 'X', '^', '_': p.at = .Words
			case 0x20 ..= 0x2f: p.at = .Middle
			case ESC:
			case: p.at = .Text
			}
			continue
		case .Middle:
			if c < 0x20 || c > 0x2f do p.at = .Text
			continue
		case .Control:
			if c >= 0x40 && c <= 0x7e || c == CANCEL || c == SUBSTITUTE do p.at = .Text
			else if c == ESC do p.at = .Escape
			continue
		case .Words:
			if c == BELL || c == CANCEL || c == SUBSTITUTE do p.at = .Text
			else if c == ESC do p.at = .Words_Escape
			continue
		case .Words_Escape:
			p.at = .Text if c == '\\' else .Words
			continue
		case .Text:
		}
		if p.count > 0 && (c < utf8.RUNE_SELF || utf8.rune_start(c)) { // it never came
			put(p, b, string(p.half[:p.count]), &erase)
			p.count = 0
		}
		switch {
		case c == ESC: p.at = .Escape
		case c == '\r': p.back = true
		case c == '\n' || c == '\t' || c >= 0x20 && c < 0x7f:
			byte := [1]u8{c}
			put(p, b, string(byte[:]), &erase)
		case c < utf8.RUNE_SELF: // it rings, or moves the cursor
		case:
			p.half[p.count] = c
			p.count += 1
			if utf8.full_rune(p.half[:p.count]) || p.count == len(p.half) {
				put(p, b, string(p.half[:p.count]), &erase)
				p.count = 0
			}
		}
	}
	return
}
