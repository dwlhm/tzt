package agent

// Conversations from before, also from other programs that use the same agent.
// The agent keeps them: tzt asks it for the list, and has it tell one again.

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import "tzt:editor"
import "tzt:rope"
import "tzt:rpc"

@(private)
Earlier :: struct {
	id, title, updated: string,
}

// EARLIER_MAX is how many sessions of an agent are listed.
@(private)
EARLIER_MAX :: 200

// Replay is a session that is told again. No prompt can be sent meanwhile.
@(private)
Replay :: struct {
	id:   string, // "": none is
	any:  bool, // something was told
	mine: bool, // it is at something that the person said
}

@(private)
_forget_earlier :: proc(recipe: ^Recipe) {
	for session in recipe.earlier do _free_earlier(session)
	clear(&recipe.earlier)
}

@(private)
_free_earlier :: proc(session: Earlier) {
	delete(session.id)
	delete(session.title)
	delete(session.updated)
}

// _ask_earlier asks for the sessions in the directory of t, from cursor on.
@(private)
_ask_earlier :: proc(t: ^Talk, cursor := "") {
	PAGES_MAX :: 20 // however little is on each
	if .List not_in t.able || t.listing > 0 && cursor == "" || t.state != .Ready do return
	if t.listing == PAGES_MAX {
		t.listing = 0
		return
	}
	t.listing += 1
	more := fmt.tprintf(`,"cursor":"%s"`, rpc.escape(cursor)) if cursor != "" else ""
	_ask(t, .List, "session/list", fmt.tprintf(`{{"cwd":"%s"%s}}`, rpc.escape(t.cwd), more))
}

// _ask_for_list asks if the list is open and waits for this agent.
@(private)
_ask_for_list :: proc(t: ^Talk) {
	if !_recipe_of(t.a, t.agent).listed && editor.find_document(t.a.e, LIST) != nil do _ask_earlier(t)
}

// _was_listed takes a page of the list. The first one replaces what was known.
@(private)
_was_listed :: proc(t: ^Talk, result: json.Object, why: string, failed: bool) {
	a := t.a
	first := t.listing == 1
	if failed {
		t.listing = 0
		_show_agents(a)
		editor.fail(a.e, "%s does not list its conversations: %s", t.name, rpc.one_line(why))
		return
	}
	recipe := _recipe_of(a, t.agent)
	recipe.listed = true
	if first do _forget_earlier(recipe)
	entries, _ := result["sessions"].(json.Array)
	for entry in entries {
		if len(recipe.earlier) == EARLIER_MAX do break
		object, _ := entry.(json.Object)
		id := _text_of(object, "sessionId").? or_else ""
		// It is part of a line of the list, and of the command there.
		if id == "" || rpc.one_line(id) != id || strings.contains(id, " ") do continue
		if cwd, ok := _text_of(object, "cwd").?; ok && cwd != t.cwd do continue // it works elsewhere
		append(&recipe.earlier, Earlier{strings.clone(id), _read_line(object, "title"), strings.clone(_text_of(object, "updatedAt").? or_else "")})
	}
	slice.stable_sort_by(recipe.earlier[:],proc(a, b: Earlier) -> bool {return a.updated > b.updated})
	next := _text_of(result, "nextCursor").? or_else ""
	if next != "" && len(entries) > 0 && len(recipe.earlier) < EARLIER_MAX do _ask_earlier(t, next)
	else do t.listing = 0
	_show_agents(a)
}

// _list_earlier adds the lines of what is not open already.
@(private)
_list_earlier :: proc(a: ^Agent, menu: ^Menu) {
	theme := a.e.theme
	titled := false
	title :: proc(menu: ^Menu, theme: editor.Theme, titled: ^bool) {
		if titled^ do return
		titled^ = true
		_add_line(menu, "")
		_add_line(menu, "Earlier", theme.heading)
	}
	for recipe in a.recipes {
		if !recipe.listed {
			t := _last_used(a, recipe.name)
			if t != nil && t.state == .Ready && .List not_in t.able do continue
			title(menu, theme, &titled)
			if t != nil && (t.listing > 0 || t.state == .Starting || t.state == .Opening) do _add_line(menu, fmt.tprintf("  … asking %s", recipe.name), theme.faint)
			else do _add_line(menu, fmt.tprintf("  … show those with %s", recipe.name), {}, "agent-earlier", recipe.name)
			continue
		}
		sessions: for session in recipe.earlier {
			for t in a.talks do if t.agent == recipe.name && (t.session == session.id || t.replay.id == session.id) do continue sessions
			title(menu, theme, &titled)
			name := _cut_title(session.title) if session.title != "" else "(no title)"
			text := fmt.tprintf("  ↺ %s  %-*s  %s", recipe.name, AGE_COLUMNS, _age(session.updated), name)
			line := _add_line(menu, text, {}, "agent-resume", fmt.tprintf("%s %s", recipe.name, session.id))
			if _deleter(a, recipe.name) != nil do line.earlier, line.busy = true, "the agent deletes it for good"
			else do line.fixed = "its agent is not running, or cannot delete it"
		}
	}
}

// _deleter returns a conversation whose agent can delete the sessions of agent
// now, or nil.
@(private)
_deleter :: proc(a: ^Agent, agent: string) -> ^Talk {
	for t in a.talks do if t.agent == agent && t.state == .Ready && .Delete in t.able do return t
	return nil
}

// _delete_earlier takes the arguments of _cmd_resume.
@(private)
_delete_earlier :: proc(a: ^Agent, arguments: string) -> bool {
	agent, _, id := strings.partition(arguments, " ")
	t := _deleter(a, agent)
	if t == nil do return false
	t.asked_for[t.next_id + 1] = {id = strings.clone(id)}
	_ask(t, .Delete, "session/delete", fmt.tprintf(`{{"sessionId":"%s"}}`, rpc.escape(id)))
	return true
}

@(private)
_was_deleted :: proc(t: ^Talk, number: int, why: string, failed: bool) {
	_, asked_for := delete_key(&t.asked_for, number)
	defer _free_chosen(asked_for)
	if failed {
		editor.fail(t.a.e, "%s did not delete it: %s", t.name, rpc.one_line(why))
		return
	}
	recipe := _recipe_of(t.a, t.agent)
	for session, i in recipe.earlier do if session.id == asked_for.id {
		_free_earlier(session)
		ordered_remove(&recipe.earlier, i)
		break
	}
	_show_agents(t.a)
	editor.say(t.a.e, "%s has deleted it", t.name)
}

@(private)
AGE_COLUMNS :: len("59 min ago")

// _age tells how long ago a time was, or its day when that is more than a week.
@(private)
_age :: proc(updated: string) -> string {
	NEVER :: "1970" // some agents write the year 1 for a time they do not know
	at, consumed := time.rfc3339_to_time_utc(updated)
	if consumed == 0 || updated < NEVER do return ""
	minutes := int(time.duration_minutes(time.since(at)))
	switch {
	case minutes < 1: return "just now"
	case minutes < 60: return fmt.tprintf("%d min ago", minutes)
	case minutes < 24 * 60: return fmt.tprintf("%d h ago", minutes / 60)
	case minutes < 7 * 24 * 60: return fmt.tprintf("%d d ago", minutes / (24 * 60))
	}
	year, month, day := time.date(at)
	return fmt.tprintf("%04d-%02d-%02d", year, int(month), day)
}

// _cmd_earlier starts an agent to ask it for its sessions. The list shows them
// once it has answered.
@(private)
_cmd_earlier :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	if _list_waits(a) do return
	from := _file_before(e)
	t := _want_talk(a, strings.trim_space(arguments))
	if t == nil do return
	if t.state == .Connected do _open_session(t) // it had no session, as before a login
	_wake(t)
	_show_list(a, from)
}

@(private)
_cmd_resume :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	words := strings.fields(arguments, context.temp_allocator)
	if len(words) != 2 {
		editor.fail(e, "Choose one in :agent-list")
		return
	}
	agent, id := words[0], words[1]
	t: ^Talk
	for other in a.talks do if other.agent == agent && (other.session == id || other.replay.id == id) do t = other
	if t != nil {
		_enter(t, _leave_list(a))
		return
	}
	from := _leave_list(a)
	for other in a.talks do if other.agent == agent && _unused(other) do t = other
	if t == nil do t = _new_talk(a, agent)
	if t == nil do return
	_begin_replay(t, id)
	_enter(t, from)
	if t.state == .Ready || t.state == .Connected do _open_session(t)
}

// _unused tells whether nothing was said or typed in t, so that an earlier
// conversation can take its place.
@(private)
_unused :: proc(t: ^Talk) -> bool {
	d := _document(t)
	if d == nil || d.saving || editor.modified(d) || len(t.turns) > 0 || t.replay.id != "" || t.replayed do return false
	sync.guard(&t.area.mutex)
	return _prompt_start(t.area, d.text) >= 0
}

// _begin_replay takes the prompt away until the session was told.
@(private)
_begin_replay :: proc(t: ^Talk, id: string) {
	d, area := _document(t), t.area
	t.replay = {id = strings.clone(id)}
	for session in _recipe_of(t.a, t.agent).earlier do if session.id == id {
		delete(t.title)
		t.title = strings.clone(session.title)
	}
	start := _close_prompt(area, d.text)
	assert(start >= 0, "agent: an unused conversation has a prompt")
	editor.change_document(t.a.e, d, {{start, rope.length(d.text), nil}})
	d.saved = d.state
	t.touched, t.at_start, t.voice = d.state, true, .None
	t.kind, t.fresh = .Prompt, false
}

// _stop_replay is for a person who does not want to wait. What the agent still
// tells is about a session that is not the one at hand any more.
@(private)
_stop_replay :: proc(t: ^Talk) {
	begun := t.state == .Opening && t.session != "" // else it is still to be asked for
	_end_replay(t, loaded = false)
	if begun do _open_session(t)
	_tell(t)
}

// _end_replay opens the prompt again, below what was told.
@(private)
_end_replay :: proc(t: ^Talk, loaded: bool) {
	if t.replay.id == "" do return
	d := _document(t)
	typed := d != nil && d.state != t.touched
	if typed do _put_note(t, .Note, "[what was typed above while %s loaded was not sent]", t.name)
	replay := t.replay
	t.replay = {}
	t.replayed ||= replay.any
	if !loaded {
		delete(t.title)
		t.title = ""
	}
	for tool in t.tools do _free_tool(tool)
	clear(&t.tools)
	if replay.any || typed do _show_prompt(t, "")
	else do _open_prompt(t, "")
	if d != nil do editor.move(d, rope.length(d.text))
	delete(replay.id)
}

// _tell_again puts the line above what somebody says when it was somebody else
// before, as a turn does.
@(private)
_tell_again :: proc(t: ^Talk, mine: bool) {
	if mine == t.replay.mine && t.replay.any do return
	// The line above the first prompt is there already.
	if mine && t.replay.any do _put_mark(t, MARKER, .You, .Prompt)
	if !mine do _put_mark(t, fmt.tprintf("=== %s ===", t.name), .They, .Said)
	t.replay.mine, t.replay.any = mine, true
	t.voice = .None
}
