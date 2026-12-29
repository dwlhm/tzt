package agent

// All conversations at a glance: a list to go to one, start one or end one,
// and a word in the status line about the agents that are at work out of sight.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:rope"
import "tzt:rpc"

// LIST is the path of the list. No agent can have this name.
@(private)
LIST :: SCHEME + "/conversations"

// NUMBER stands between the name of an agent and the number of the conversation.
@(private)
NUMBER :: "#"

// TITLE_MAX is how many characters of a title are shown.
@(private)
TITLE_MAX :: 60

@(private)
_cmd_list :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	a := (^Agent)(data)
	if len(a.recipes) == 0 && len(a.talks) == 0 {
		_say_no_recipe(a)
		return
	}
	if _list_waits(a) do return
	_show_list(a, _file_before(e))
}

// _list_waits shows the list if lines were deleted there and not saved.
@(private)
_list_waits :: proc(a: ^Agent) -> bool {
	d := editor.find_document(a.e, LIST)
	if d == nil || !editor.modified(d) do return false
	editor.show(a.e, d)
	editor.say(a.e, "The list was changed: :w ends what was deleted, u takes it back")
	return true
}

// _show_list shows the list to a person who comes from the file from, and asks
// the agents what else there is.
@(private)
_show_list :: proc(a: ^Agent, from: u64) {
	for recipe in a.recipes do if t := _last_used(a, recipe.name); t != nil do _ask_earlier(t)
	menu := _list_talks(a)
	menu.from = from
	at := 0
	for line, i in menu.lines do if line.command != "" {
		at = i
		break
	}
	here := _talk_here(a)
	for line, i in menu.lines do if here != nil && line.talk == here.document do at = i
	_open_menu(a.e, LIST, menu, at, _save_list)
}

// _file_before returns the file that the person comes from, also by way of the
// list, or 0.
@(private)
_file_before :: proc(e: ^editor.Editor) -> u64 {
	if e.current.path == LIST do return _menu_of(e.current).from
	return e.current.id if strings.has_prefix(e.current.path, "/") else 0
}

@(private)
_cmd_new :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	name := strings.trim_space(arguments)
	if name == "" {
		if t := _talk_here(a); t != nil do name = t.agent
		else if len(a.recipes) == 1 do name = a.recipes[0].name
	}
	if name == "" {
		_cmd_list(e, a, "", false)
		return
	}
	from := _leave_list(a)
	if t := _new_talk(a, name); t != nil do _enter(t, from)
}

// _leave_list returns the file that the person comes from, or nil, and closes
// the list once the key is dealt with, unless something was deleted in it.
@(private)
_leave_list :: proc(a: ^Agent) -> ^editor.Document {
	e := a.e
	from := editor.document_of_id(e, _file_before(e))
	if e.current.path == LIST && !editor.modified(e.current) do a.closing = e.current.id
	return from
}

// _list_talks makes the list as it is now.
@(private)
_list_talks :: proc(a: ^Agent) -> ^Menu {
	theme := a.e.theme
	menu := new(Menu)
	_add_line(menu, "Enter opens a line. dd and :w end a conversation, or delete an earlier one. Esc leaves.", theme.faint)
	if len(a.talks) > 0 {
		_add_line(menu, "")
		_add_line(menu, "Active", theme.heading)
		names, states := 0, 0
		for t in a.talks do names, states = max(names, len(t.name)), max(states, len(_state_of(t)))
		for t in a.talks {
			state := _state_of(t)
			style: editor.Style
			switch {
			case _asks(t): style = theme.warn
			case _turn(t) != nil || _running_children(t) > 0: style = theme.good
			case t.link == nil: style = theme.faint
			}
			text := fmt.tprintf("  %s %-*s  %-*s  %s", "●" if t.link != nil else "○", names, t.name, states, state, _title_of(t))
			// The first of an agent has no number, and its bare name means the last used.
			address := t.name if strings.contains(t.name, NUMBER) else fmt.tprintf("%s%s1", t.name, NUMBER)
			line := _add_line(menu, strings.trim_right_space(text), style, "agent", address)
			line.talk, line.busy = t.document, _busy(t)
			for child in t.children do if _runs(child) || _asks(child) {
				c := child.child
				style = theme.warn if _asks(child) else theme.good
				state = "asks permission" if _asks(child) else _child_state(child)
				_add_line(menu, fmt.tprintf("    ↳ %s%d: %s  %s", SUBAGENT, c.number, c.title, state), style, "agent-subagent", fmt.tprintf("%d", c.number))
			}
		}
	}
	if len(a.recipes) > 0 {
		_add_line(menu, "")
		_add_line(menu, "New", theme.heading)
		for recipe in a.recipes do _add_line(menu, fmt.tprintf("  + %s", recipe.name), {}, "agent-new", recipe.name)
	}
	_list_earlier(a, menu)
	return menu
}

// _asks tells whether t or a child of it waits for an answer.
@(private)
_asks :: proc(t: ^Talk) -> bool {
	for q in t.a.questions do if q.talk == t || _root(q.talk) == t do return true
	return false
}

@(private)
_state_of :: proc(t: ^Talk) -> string {
	switch {
	case _asks(t): return "asks permission"
	case _turn(t) != nil: return "answering"
	case t.replay.id != "": return "loading"
	case t.link == nil: return "not running"
	case t.state != .Ready: return "starting" if t.state != .Connected else "no session"
	}
	left := _left_running(t)
	return left if left != "" else "ready"
}

// _busy tells what would be lost if the conversation ended now, or "".
@(private)
_busy :: proc(t: ^Talk) -> string {
	if _turn(t) != nil do return "it is answering"
	if _running_children(t) > 0 do return "its subagents are at work"
	if _running_terminals(t) > 0 do return "a command of it is running"
	if d := _document(t); d != nil && editor.modified(d) do return "its prompt was not sent"
	return ""
}

@(private)
_cmd_title :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	t := _talk_here((^Agent)(data))
	title := strings.trim_space(arguments)
	switch {
	case title == "": editor.fail(e, "Usage: agent-title <text>")
	case t == nil || t.state != .Ready: editor.fail(e, "No agent is ready here")
	case .Title not_in t.able: editor.fail(e, "%s names its conversations itself", t.name)
	case: _ask(t, .Title, "session/set_title", fmt.tprintf(`{{"sessionId":"%s","title":"%s"}}`, rpc.escape(t.session), rpc.escape(title)))
	}
}

// _title_of is what the agent calls the conversation, or how it began.
@(private)
_title_of :: proc(t: ^Talk) -> string {
	title := t.title
	if title == "" && len(t.turns) > 0 {
		rest := t.turns[0].prompt
		for line in strings.split_lines_iterator(&rest) {
			if strings.trim_space(line) == "" || strings.has_prefix(line, HERE) do continue
			title = _clone_visible(rpc.one_line(line), context.temp_allocator)
			break
		}
	}
	return _cut_title(title)
}

@(private)
_cut_title :: proc(title: string) -> string {
	if utf8.rune_count_in_string(title) <= TITLE_MAX do return title
	return fmt.tprintf("%s…", title[:utf8.rune_offset(title, TITLE_MAX)])
}

// _save_list runs on a thread of its own: it only looks whether the text is
// the list without some of its lines. _end_deleted does the rest.
@(private)
_save_list :: proc(s: ^editor.Save) -> editor.Save_Status {
	menu := (^Menu)(s.state)
	lines := _rows(s.text)
	next := 0
	for line in menu.lines do if next < len(lines) && lines[next] == line.text do next += 1
	if next < len(lines) {
		s.message = strings.clone("Only whole lines can be deleted here; u takes other changes back")
		return .Failed
	}
	plan := strings.builder_make(context.temp_allocator)
	for line in menu.lines do if (line.busy != "" || line.fixed != "") && !_has_line(lines, line.text) {
		if line.fixed != "" {
			s.message = fmt.aprintf("%s: %s", strings.trim_space(line.text), line.fixed)
			return .Failed
		}
		fmt.sbprintf(&plan, "%s\n  %s\n", strings.trim_space(line.text), line.busy)
	}
	if strings.builder_len(plan) == 0 || s.force do return .Saved
	asked := fmt.tprintf("End these conversations?\n\n%s", strings.to_string(plan))
	if s.agreed == asked do return .Saved
	s.plan = strings.clone(asked)
	return .Needs_Consent
}

@(private)
_rows :: proc(text: ^rope.Node) -> []string {
	return _lines_of(rope.read(text, 0, make([]u8, rope.length(text), context.temp_allocator)))
}

@(private)
_has_line :: proc(lines: []string, text: string) -> bool {
	for line in lines do if line == text do return true
	return false
}

// _end_deleted ends the conversations whose lines are gone from the list d.
@(private)
_end_deleted :: proc(a: ^Agent, d: ^editor.Document) {
	if editor.modified(d) { // nobody was asked about what is deleted now
		editor.fail(a.e, "Nothing ended: the list was changed meanwhile. :w does it")
		return
	}
	menu := _menu_of(d)
	lines := _rows(d.text)
	ended := 0
	kept := ""
	gone := make([dynamic]u64, context.temp_allocator)
	deleted := 0
	for line in menu.lines do if line.earlier && !_has_line(lines, line.text) {
		if !_delete_earlier(a, line.arguments) do kept = "Not deleted: the agent is not running any more"
		else do deleted += 1
	}
	for line in menu.lines do if line.talk != 0 && !_has_line(lines, line.text) {
		t := _talk_of(a, line.talk)
		if t == nil do continue
		if line.busy == "" && _busy(t) != "" { // since then, so nobody agreed
			kept = fmt.tprintf("%s goes on: %s", t.name, _busy(t))
			continue
		}
		append(&gone, line.talk)
	}
	for id in gone do if editor.close_document(a.e, editor.document_of_id(a.e, id)) do ended += 1
	_renew_menu(a.e, d, _list_talks(a))
	if kept != "" do editor.fail(a.e, "%s", kept)
	else if ended == 0 && deleted > 0 do editor.say(a.e, "Asked to delete %d %s", deleted, "conversation" if deleted == 1 else "conversations")
	else do editor.say(a.e, "Ended %d %s", ended, "conversation" if ended == 1 else "conversations")
}

@(private)
_talk_of :: proc(a: ^Agent, document: u64) -> ^Talk {
	for t in a.talks do if t.document == document do return t
	return nil
}

// _show_agents brings the list and the status line up to date. With one agent
// its own conversation says all of it.
@(private)
_show_agents :: proc(a: ^Agent) {
	e := a.e
	if d := editor.find_document(e, LIST); d != nil && !d.saving && !editor.modified(d) do _renew_menu(e, d, _list_talks(a))
	alive, answering, asking := 0, 0, 0
	one: ^Talk
	for t in a.talks do if t.link != nil {
		alive += 1
		one = t
		if _asks(t) do asking += 1
		else if _turn(t) != nil || _running_children(t) > 0 do answering += 1
	}
	activity := editor.Activity{sign = "🤖 ", urgent = asking > 0}
	switch alive {
	case 0:
	case 1:
		activity.text, activity.document = fmt.tprintf("%s %s", one.name, _state_of(one)), one.document
	case:
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "%d agents", alive)
		if answering > 0 do fmt.sbprintf(&b, ", %d answering", answering)
		if asking > 0 do fmt.sbprintf(&b, ", %d asking", asking)
		activity.text = strings.to_string(b)
	}
	editor.set_activity(e, activity)
}
