package agent

// Subagents. The agent announces them and gives them their work; the person
// can watch one, answer what it asks, and stop it if the agent says that it can
// be stopped. Each has a document of its own, which never opens by itself: a
// line in the conversation leads there. It is a Talk without prompts, so that
// all that is said and done in it is shown, asked and refused as anywhere else.

import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import "tzt:editor"
import "tzt:markup"
import "tzt:rope"
import "tzt:rpc"

// SUBAGENT stands before the number of one, where a line leads to it.
@(private)
SUBAGENT :: "subagent "

@(private)
Child :: struct {
	root:     ^Talk, // the conversation of the person
	parent:   ^Talk, // root, or another child of it
	number:   int, // of all that there have been
	title:    string,
	about:    string,
	state:    string, // as the agent wrote it; "": it said nothing
	reason:   string, // why it is idle, or ""
	can_stop: bool,
	stopping: bool, // it was asked to, and has said nothing since
	told:     bool, // the parent has a line about it
	part:     int, // where that is, or -1
}

// The states of the protocol. Any other is shown as it is.
@(private)
RUNNING :: "running"
@(private)
WAITS :: "requires_action"
@(private)
IDLE :: "idle"
@(private)
UNKNOWN :: "unknown"

// The reasons to be idle that stand for something else than being done.
@(private)
STOPPED :: "cancelled"
@(private)
FAILED :: "error"

@(private)
_root :: proc(t: ^Talk) -> ^Talk {
	return t.child.root if t.child != nil else t
}

// _with_session returns t or the child of it that has this session, or nil.
@(private)
_with_session :: proc(t: ^Talk, session: string) -> ^Talk {
	if session == "" do return nil
	if t.session == session do return t
	for child in t.children do if child.session == session do return child
	return nil
}

// _shown_in returns the conversation or the child that d shows, or nil.
@(private)
_shown_in :: proc(a: ^Agent, d: ^editor.Document) -> ^Talk {
	for t in a.talks {
		if t.document == d.id do return t
		for child in t.children do if child.document == d.id do return child
	}
	return nil
}

@(private)
_runs :: proc(child: ^Talk) -> bool {
	return child.child.state == RUNNING || child.child.state == WAITS
}

@(private)
_running_children :: proc(t: ^Talk) -> (count: int) {
	for child in t.children do if _runs(child) do count += 1
	return
}

// _left_running says what t has started that is still at work, or "".
@(private)
_left_running :: proc(t: ^Talk) -> string {
	if count := _running_children(t); count > 0 do return fmt.tprintf("%d %s at work", count, "subagent" if count == 1 else "subagents")
	if count := _running_terminals(t); count > 0 do return fmt.tprintf("%d %s running", count, "command" if count == 1 else "commands")
	return ""
}

// _at_work tells whether what t asks for now can be part of what it was told to
// do. Between turns an agent has something to do while children work, and for a
// while with what they found.
@(private)
_at_work :: proc(t: ^Talk) -> bool {
	if t.child != nil {
		root := t.child.root
		return !t.child.stopping && root.state == .Ready && (t.child.state != IDLE || _at_work(root))
	}
	turn := _turn(t)
	if turn != nil && turn.phase == .Running do return true
	if t.state != .Ready || t.refused do return false
	if _running_children(t) > 0 do return true
	at, any := t.rested.?
	return any && time.tick_since(at) < time.Duration(t.a.after_ms) * time.Millisecond
}

// _learn_child takes what the owner tells about a child, the first time also
// that there is one.
@(private)
_learn_child :: proc(owner: ^Talk, update: json.Object) {
	root := _root(owner)
	id := _text_of(update, "sessionId").? or_else ""
	t := _with_session(root, id)
	switch {
	case id == "" || t != nil && t.child == nil: return
	case t != nil && t.child.parent != owner: return // it cannot move
	}
	first := t == nil
	if first {
		t = new(Talk)
		t.child = new(Child)
		t.a, t.state, t.letter = root.a, .Ready, -1
		root.a.born += 1
		t.child.root, t.child.parent, t.child.number, t.child.part = root, owner, root.a.born, -1
		t.agent, t.session = strings.clone(root.agent), strings.clone(id)
		// What the agent says about where it works gives it no more files.
		t.cwd = strings.clone(root.cwd)
		t.path = fmt.aprintf("%s/subagent/%d", root.path, t.child.number)
		append(&root.children, t)
	}
	c := t.child
	take :: proc(update: json.Object, name: string, old: ^string) {
		if name not_in update do return
		delete(old^)
		old^ = _read_line(update, name)
	}
	take(update, "title", &c.title)
	take(update, "description", &c.about)
	delete(t.name)
	t.name = fmt.aprintf("%s: %s", root.name, c.title) if c.title != "" else fmt.aprintf("%s: %s%d", root.name, SUBAGENT, c.number)
	if first do _open_child(t)
	if "cwd" in update && t.area != nil {
		path := _text_of(update, "cwd").? or_else ""
		if !strings.has_prefix(path, "/") do path = _parent_cwd(t) // it is taken back
		delete(t.area.cwd)
		t.area.cwd = strings.clone(path)
	}
	// What the conversation shows already is not told again: only what goes on.
	if !c.told && !_told_already(root) {
		c.told = true
		_speak(owner, .Work)
		owner.fresh = true
		_put_line(owner, "* %s%d: %s", SUBAGENT, c.number, c.title if c.title != "" else c.about)
		if _hears(owner) do c.part = _newest(owner)
		owner.fresh = true
	}
	// What is told again says how it was, not how it is.
	if !_is_history(root) {
		if able, told := update["capabilities"]; told {
			can, _ := able.(json.Object)
			_, c.can_stop = can["cancel"].(json.Object)
		}
		if state, told := update["state"]; told {
			now, _ := state.(json.Object)
			_child_is(t, now)
		}
	}
	_tell(t)
}

@(private)
_child_is :: proc(t: ^Talk, now: json.Object) {
	c := t.child
	delete(c.state)
	delete(c.reason)
	c.state, c.reason = _read_line(now, "state"), _read_line(now, "stopReason")
	c.stopping = false
	defer _block_reviews(t.a)
	outcome := Outcome.Open
	if c.state == IDLE {
		c.root.rested = time.tick_now()
		outcome = .Stopped if c.reason == STOPPED else .Bad if c.reason == FAILED else .Good
		if c.reason == STOPPED {
			_stop_tools(t)
			_end_questions(t, "it was stopped")
			_put_note(t, .Stop, "\n[stopped]")
		}
		if c.reason == FAILED {
			problem, _ := now["error"].(json.Object)
			why := _read_line(problem, "message")
			defer delete(why)
			_put_note(t, .Trouble, "\n[error: %s]", why if why != "" else "it gave no reason")
		}
		for i := 0; i < len(t.tools); { // those that are done are of no use any more
			if t.tools[i].status == TOLD {
				_free_tool(t.tools[i])
				ordered_remove(&t.tools, i)
			} else do i += 1
		}
	}
	_set_outcome(c.parent, c.part, outcome)
}

// _set_outcome shows at a part of t how what it tells of has ended. -1: it was
// never told.
@(private)
_set_outcome :: proc(t: ^Talk, part: int, outcome: Outcome) {
	if t.area == nil || part < 0 || part >= len(t.area.page.parts) do return
	t.area.page.parts[part].outcome = outcome
	_repaint(&t.area.page, part)
	if d := _document(t); d != nil do _show_page(t, d)
}

@(private)
_child_state :: proc(t: ^Talk) -> string {
	c := t.child
	switch {
	case c.stopping: return "stopping"
	case c.state == RUNNING: return "running"
	case c.state == WAITS: return "waits for you"
	case c.state == UNKNOWN || c.state == "": return "state not known"
	case c.state != IDLE: return c.state
	case c.reason == STOPPED: return "stopped"
	case c.reason == FAILED: return "failed"
	}
	return "idle"
}

@(private)
_parent_cwd :: proc(t: ^Talk) -> string {
	parent := t.child.parent
	return parent.area.cwd if parent.area != nil else t.cwd
}

// _open_child makes the document of a child, which nobody sees yet.
@(private)
_open_child :: proc(t: ^Talk, kept := true) {
	c := t.child
	area := new(Area)
	area.name, area.at = strings.clone(c.root.name), -1
	area.cwd = strings.clone(_parent_cwd(t))
	head := fmt.tprintf(
		"%s%s%s\nIt is a subagent: it gets its work from %s and takes no prompts. :agent-cancel stops it, if it can be stopped.\n%s\n",
		t.name, "\n" if c.about != "" else "", c.about, c.parent.name, "" if kept else "What it said before is not kept.\n",
	)
	d := editor.new_scratch(t.a.e, t.path, {forget = _forget_area, parent = proc(state: rawptr, _: string) -> string {
		return (^Area)(state).cwd
	}, follow = _follow_line, block = _block}, area, transmute([]u8)head, shown = false)
	t.area, t.document = area, d.id
	d.bare, d.measure = true, MEASURE
	_start_part(&area.page, d, .Intro)
	area.page.parts[0].start = 0
	t.touched, t.at_start, t.voice, t.fresh = d.state, true, .None, false
	t.replay.any = true
	editor.move(d, rope.length(d.text))
}

// _leave_page is for a document that is gone, or somebody else's from now on.
@(private)
_leave_page :: proc(t: ^Talk) {
	t.area, t.document = nil, 0
	for &tool in t.tools do tool.told = false
	for other in _root(t).children do if other.child.parent == t do other.child.part = -1
	for term in t.a.terminals do if term.talk == t do term.part = -1
}

// _to_file is for a conversation that was saved as a file, and is one from now
// on.
@(private)
_to_file :: proc(d: ^editor.Document) {
	editor.set_notice(d, "")
	editor.set_traits(d, "", "")
	markup.hide_whole(d)
	d.bare, d.measure, d.growing, d.look = false, 0, false, {}
}

// _drop_children forgets them and all commands. The documents stay to be read,
// unless the conversation closes.
@(private)
_drop_children :: proc(t: ^Talk, close: bool) {
	e := t.a.e
	_end_terminals(t, close)
	t.rested = nil
	for len(t.children) > 0 {
		child := pop(&t.children)
		_end_terminals(child, close)
		_end_questions(child, "the session is over")
		if d := _document(child); d != nil {
			if child.child.state != IDLE do _put_note(child, .Stop, "\n[the session is over]")
			editor.set_notice(d, "over")
			d.growing = false
			_show_page(child, d)
			_leave_page(child)
			if close do editor.close_document(e, d)
		}
		_free_child(child)
	}
}

@(private)
_free_child :: proc(t: ^Talk) {
	c := t.child
	_drop_files(t)
	if t.filing != nil do t.filing.talk = nil // it frees itself
	delete(c.title)
	delete(c.about)
	delete(c.state)
	delete(c.reason)
	free(c)
	_free_talk(t)
}

@(private)
_cmd_subagent :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	number, is_number := strconv.parse_int(strings.trim_space(arguments), 10)
	if !is_number {
		editor.fail(e, "Usage: agent-subagent <number>")
		return
	}
	for t in a.talks do for child in t.children do if child.child.number == number {
		if child.document == 0 do _open_child(child, kept = false)
		_tell(child)
		_show_settings(child)
		editor.show(e, _document(child))
		return
	}
	editor.fail(e, "There is no subagent %d any more", number)
}

// _numbered_in returns the number behind word in a line that leads to a subagent
// or a terminal, or 0.
@(private)
_numbered_in :: proc(line, word: string) -> int {
	rest := strings.trim_prefix(strings.trim_space(line), "* ")
	if !strings.has_prefix(rest, word) do return 0
	rest = rest[len(word):]
	digits, colon, _ := strings.partition(rest, ":")
	return _number(digits) if colon != "" && digits != "" && strings.trim_left(digits, "0123456789") == "" else 0
}

// _stop_child asks for the work of one child to end.
@(private)
_stop_child :: proc(t: ^Talk) {
	e, c := t.a.e, t.child
	switch {
	case c.stopping:
		editor.say(e, "%s was asked to stop already", t.name)
		return
	case !_runs(t):
		editor.fail(e, "%s is not at work", t.name)
		return
	case !c.can_stop:
		editor.fail(e, "%s cannot be stopped by itself; :agent-cancel in %s stops the whole answer", t.name, c.root.name)
		return
	}
	c.stopping = true
	_cancel_session(t)
	_tell(t)
}

// _cancel_session tells the agent that the person wants no more of this work.
@(private)
_cancel_session :: proc(t: ^Talk) {
	t.refused = t.child == nil
	_notify(_root(t), "session/cancel", fmt.tprintf(`{{"sessionId":"%s"}}`, rpc.escape(t.session)))
	_end_questions(t, "the turn was stopped")
	_drop_files(t)
	_stop_terminals(t)
	_stop_tools(t)
	editor.say(t.a.e, "Asked %s to stop", t.name)
}

// _name_of_session is what the person knows a session as.
@(private)
_name_of_session :: proc(t: ^Talk, session: string) -> string {
	other := _with_session(_root(t), session)
	switch {
	case other == nil: return "another session"
	case other.child == nil: return other.name
	}
	return other.child.title if other.child.title != "" else fmt.tprintf("%s%d", SUBAGENT, other.child.number)
}

// _session_lines shows the sessions that a tool is about.
@(private)
_session_lines :: proc(t: ^Talk, sessions: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for id in sessions {
		other := _with_session(_root(t), id)
		if other != nil && other.child != nil do fmt.sbprintf(&b, "%s%d: %s\n", SUBAGENT, other.child.number, other.child.title)
		else do fmt.sbprintf(&b, "[%s]\n", _name_of_session(t, id))
	}
	return strings.to_string(b)
}

// Letter is a message from one session to another, as one of them has it.
@(private)
Letter :: struct {
	id:   string,
	head: string, // whom it is from or to
	told: strings.Builder,
}

@(private)
_free_letters :: proc(t: ^Talk) {
	for &letter in t.letters {
		delete(letter.id)
		delete(letter.head)
		strings.builder_destroy(&letter.told)
	}
	clear(&t.letters)
	t.letter = -1
}

// _tell_letter shows a message between sessions, which may come in pieces and
// be corrected later. What stands there already stays.
@(private)
_tell_letter :: proc(t: ^Talk, update: json.Object, chunk: bool) {
	id := _text_of(update, "messageId").? or_else ""
	if id == "" do return
	at := -1
	for letter, i in t.letters do if letter.id == id do at = i
	if at < 0 {
		at = len(t.letters)
		append(&t.letters, Letter{id = strings.clone(id)})
	}
	letter := &t.letters[at]
	sender, _ := _text_of(update, "senderSessionId").?
	head := fmt.tprintf("from %s", _name_of_session(t, sender))
	if sender != "" && sender == t.session {
		receiver, _ := _text_of(update, "recipientSessionId").?
		head = fmt.tprintf("to %s", _name_of_session(t, receiver))
	}
	named := "senderSessionId" in update || "recipientSessionId" in update
	begun := letter.head != ""
	if !begun || named && letter.head != head {
		delete(letter.head)
		letter.head = strings.clone(head)
		if begun do _put_note(t, .Note, "[a message above is %s]", head)
	}
	text: string
	if chunk do text = _block_text(update["content"])
	else if content, told := update["content"]; told {
		blocks, _ := content.(json.Array)
		b := strings.builder_make(context.temp_allocator)
		for block in blocks do strings.write_string(&b, _block_text(block))
		text = strings.to_string(b)
		before := strings.to_string(letter.told)
		if strings.has_prefix(text, before) {
			text = text[len(before):]
		} else {
			_put_note(t, .Note, "[the message %s was changed]", letter.head)
			strings.builder_reset(&letter.told)
			t.letter = -1
		}
	}
	if text == "" && begun do return
	if t.letter != at || t.voice != .Letter {
		t.voice = .Work // so that the next one starts a paragraph
		_speak(t, .Letter)
		_put_note(t, .Note, "[%s]", letter.head)
		t.kind, t.letter = .Said, at
	}
	strings.write_string(&letter.told, text)
	_put(t, _clone_visible(text, context.temp_allocator))
}
