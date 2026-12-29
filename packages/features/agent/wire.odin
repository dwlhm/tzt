package agent

// What goes to the agent and comes from it. Whatever it does (die, talk
// nonsense, never answer), the turn ends and the person can go on.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "tzt:editor"
import "tzt:markup"
import "tzt:process"
import "tzt:rpc"

@(private)
PROTOCOL_VERSION :: 1

// Error codes of the protocol.
@(private)
INVALID_PARAMS :: -32602
@(private)
INTERNAL_ERROR :: -32603
@(private)
CANCELLED :: -32800
@(private)
LOGIN_REQUIRED :: -32000
@(private)
NOT_FOUND :: -32002

// GARBLED_MAX is how many lines that are no messages are shown in a turn.
@(private)
GARBLED_MAX :: 3

@(private)
Asked :: enum {
	Initialize,
	Session,
	Prompt,
	Login,
	Set,
	List,
	Load,
	Resume, // the session that the process before this one had
	Close,
	Delete,
	Title,
	Logout,
	Account,
}

@(private)
Tool :: struct {
	id, title, kind, status:  string,
	name:                     string, // that programs know it by
	places, input, content:   string,
	output:                   string, // for one that shows nothing
	pictures:                 string, // a line for each in content, and for each session
	terminals:                []int, // the numbers of those that it shows
	told:                     bool,
	part:                    int, // where it was told
}

// The states of a tool. TOLD is not one of the protocol: the result is shown.
@(private)
COMPLETED :: "completed"
@(private)
BROKEN :: "failed"
@(private)
TOLD :: "told"

@(private)
_free_tool :: proc(tool: Tool) {
	for text in ([?]string{tool.id, tool.title, tool.kind, tool.status, tool.name, tool.places, tool.input, tool.content, tool.output, tool.pictures}) do delete(text)
	delete(tool.terminals)
}

// Ability is what an agent says that it can do. Nothing else is asked of it.
@(private)
Ability :: enum {
	List,
	Load,
	Resume,
	Close,
	Delete,
	Title,
	Options, // to be told the settings together with the session
	Directories,
	Instructions,
	Logout,
	Account,
	Image,
	Audio,
	Embed,
	Http,
	Sse,
}

@(private)
_abilities_in :: proc(able: json.Object) -> (all: bit_set[Ability]) {
	is_true :: proc(object: json.Object, name: string) -> bool {
		on, _ := object[name].(json.Boolean)
		return bool(on)
	}
	given :: proc(object: json.Object, name: string) -> bool { // null is a no
		_, ok := object[name].(json.Object)
		return ok
	}
	sessions, _ := able["sessionCapabilities"].(json.Object)
	account, _ := able["auth"].(json.Object)
	prompt, _ := able["promptCapabilities"].(json.Object)
	servers, _ := able["mcpCapabilities"].(json.Object)
	if is_true(able, "loadSession") do all += {.Load}
	Entry :: struct {
		object:  json.Object,
		name:    string,
		ability: Ability,
	}
	objects := [?]Entry {
		{sessions, "list", .List}, {sessions, "resume", .Resume}, {sessions, "close", .Close},
		{sessions, "delete", .Delete}, {sessions, "title", .Title}, {sessions, "options", .Options},
		{sessions, "additionalDirectories", .Directories}, {sessions, "systemPrompt", .Instructions},
		{account, "logout", .Logout}, {account, "status", .Account},
	}
	switches := [?]Entry {
		{prompt, "image", .Image}, {prompt, "audio", .Audio}, {prompt, "embeddedContext", .Embed},
		{servers, "http", .Http}, {servers, "sse", .Sse},
	}
	for entry in objects do if given(entry.object, entry.name) do all += {entry.ability}
	for entry in switches do if is_true(entry.object, entry.name) do all += {entry.ability}
	return
}

@(private)
_start :: proc(t: ^Talk) {
	t.state = .Starting
	link := new(Link)
	link.a, link.talk = t.a, t
	append(&t.a.links, link)
	t.link = link
	_expect_within(t, t.a.start_ms)
	link.process = process.start(&t.a.e.jobs, strings.fields(t.command, context.temp_allocator), t.cwd, {
		data = link,
		started = proc(_: ^process.Process, data: rawptr) {
			t := (^Link)(data).talk
			if t == nil do return
			// Only what tzt does for an agent is promised to it.
			_ask(t, .Initialize, "initialize", fmt.tprintf(
				`{{"protocolVersion":%d,"clientCapabilities":{{"fs":{{"readTextFile":true,"writeTextFile":true}},"terminal":true,"auth":{{"terminal":true}},"elicitation":{{"form":{{}},"url":{{}}}},"plan":{{}},"session":{{"configOptions":{{"boolean":{{}}}},"notices":{{}},"compaction":{{}}}},"subagents":{{}}}},"clientInfo":{{"name":"tzt","title":"tzt","version":"1"}}}}`,
				PROTOCOL_VERSION,
			))
		},
		drained = proc(_: ^process.Process, data: rawptr) {
			t := (^Link)(data).talk
			if t == nil do return
			_next_file(t)
			for child in t.children do _next_file(child)
		},
		ended = _ended,
		reader = rpc.reader(.Line, _received, {run = _read_details, drop = _free_details}, logs = true),
	})
}

@(private)
_ended :: proc(_: ^process.Process, data: rawptr, end: process.End) {
	link := (^Link)(data)
	for other, i in link.a.links do if other == link {
		unordered_remove(&link.a.links, i)
		break
	}
	t := link.talk
	free(link)
	if t == nil do return
	t.link = nil
	why: string
	switch end.how {
	case .Not_Started: why = fmt.tprintf("it could not be started: %s", end.problem)
	case .Exited: why = fmt.tprintf("it ended with exit code %d", end.code)
	case .Killed: why = fmt.tprintf("it was ended by signal %d", end.code)
	}
	if t.log != "" do why = fmt.tprintf("%s\n%s", why, t.log)
	_lose(t, why)
}

// _lose gives up on the process. The next prompt starts another one.
@(private)
_lose :: proc(t: ^Talk, why: string) {
	_drop_files(t) // the next process did not ask for them
	if t.link != nil {
		process.stop(t.link.process)
		t.link.talk = nil
		t.link = nil
	}
	_drop_children(t, close = false)
	_end_replay(t, loaded = false)
	_remember_session(t)
	_forget_session(t)
	_expect_nothing(t)
	first, _, _ := strings.partition(why, "\n")
	if turn := _turn(t); turn != nil && turn.phase != .Settling {
		_put_note(t, .Trouble, "\n[%s is gone: %s]", t.name, _clone_visible(why, context.temp_allocator))
		_end_turn(t)
	}
	_end_questions(t, "the agent is gone") // a form may be asked between turns
	_tell(t)
	editor.fail(t.a.e, "%s is gone: %s", t.name, first)
}

// _remember_session is for a process that is over: the next one can go on with
// its session. One that was over before it was open again may be to blame.
@(private)
_remember_session :: proc(t: ^Talk) {
	if t.state != .Ready && t.state != .Opening do return
	delete(t.before)
	t.before = strings.clone(t.session) if t.state == .Ready else ""
}

@(private)
_forget_session :: proc(t: ^Talk) {
	t.state = .Off
	t.able, t.listing = {}, 0
	delete(t.session)
	t.session = ""
	delete(t.log)
	t.log = ""
	clear(&t.awaited)
	_free_logins(t)
	_forget_account(t)
	for id in t.pages do delete(id)
	clear(&t.pages)
	for tool in t.tools do _free_tool(tool)
	clear(&t.tools)
	_forget_settings(t)
	_forget_ids(t)
}

// _forget_ids is for another session, which may count from the start again.
@(private)
_forget_ids :: proc(t: ^Talk) {
	_free_letters(t)
	_free_compaction(&t.shortened)
	delete(t.message)
	t.message = ""
}

@(private)
_too_late :: proc(t: ^Talk) {
	t.deadline = nil
	turn := _turn(t)
	if turn != nil && turn.phase == .Cancelling {
		_lose(t, "it did not stop, so it was ended")
	} else {
		_lose(t, "it did not answer in time")
	}
}

@(private)
_write :: proc(t: ^Talk, body: string) {
	link := _root(t).link
	if link != nil do process.write(link.process, transmute([]u8)fmt.tprintf("%s\n", body))
}

@(private)
_ask :: proc(t: ^Talk, asked: Asked, method, params: string) {
	t.next_id += 1
	t.awaited[t.next_id] = asked
	_write(t, fmt.tprintf(`{{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}}`, t.next_id, method, params))
}

@(private)
_notify :: proc(t: ^Talk, method, params: string) {
	_write(t, fmt.tprintf(`{{"jsonrpc":"2.0","method":"%s","params":%s}}`, method, params))
}

// _reply answers a question of the agent; id is JSON.
@(private)
_reply :: proc(t: ^Talk, id, result: string) {
	_write(t, fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":%s}}`, id, result))
}

@(private)
_refuse :: proc(t: ^Talk, id: string, code: int, why: string) {
	_write(t, fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"error":{{"code":%d,"message":"%s"}}}}`, id, code, rpc.escape(why)))
}

// _open_session opens the session that was chosen, or the one that the process
// before this one had, or else a new one.
@(private)
_open_session :: proc(t: ^Talk) {
	if t.replay.id != "" && .Load not_in t.able && .Resume not_in t.able {
		editor.fail(t.a.e, "%s cannot go on with an earlier conversation", t.name)
		_end_replay(t, loaded = false)
		if t.session != "" {
			_tell(t)
			return
		}
	}
	if t.session != "" {
		_end_questions(t, "another session is opened")
		_drop_files(t)
		_drop_children(t, close = false)
		_forget_ids(t)
		if .Close in t.able && t.state == .Ready do _ask(t, .Close, "session/close", fmt.tprintf(`{{"sessionId":"%s"}}`, rpc.escape(t.session)))
	}
	// Answers for the session before say nothing about this one.
	stale := make([dynamic]int, context.temp_allocator)
	for number, asked in t.awaited do if asked != .Login do append(&stale, number)
	for number in stale do delete_key(&t.awaited, number)
	t.listing = 0
	_forget_asked(t)
	_free_settings(&t.settings)
	delete(t.usage)
	t.usage = ""
	_show_settings(t)
	t.state = .Opening
	_expect_within(t, t.a.start_ms)
	delete(t.session)
	t.session = ""
	switch {
	case t.replay.id != "":
		t.session = strings.clone(t.replay.id) // it is told before the answer
		if .Load in t.able do _ask(t, .Load, "session/load", _setup(t))
		else do _ask(t, .Load, "session/resume", _setup(t))
		_tell(t)
	case t.before != "" && .Resume in t.able:
		t.session = strings.clone(t.before)
		_ask(t, .Resume, "session/resume", _setup(t))
	case t.before != "" && .Load in t.able:
		t.session = strings.clone(t.before)
		_ask(t, .Resume, "session/load", _setup(t)) // what it tells is there already
	case:
		_ask(t, .Session, "session/new", _setup(t))
	}
}

// _is_history tells whether the agent now tells how things were: until it has
// answered session/load.
@(private)
_is_history :: proc(t: ^Talk) -> bool {
	root := _root(t)
	return root.state == .Opening && root.session != "" && .Load in root.able && (root.replay.id != "" || .Resume not_in root.able)
}

// _told_already tells whether the agent repeats what the conversation shows.
@(private)
_told_already :: proc(t: ^Talk) -> bool {
	return t.child == nil && t.replay.id == "" && _is_history(t)
}

@(private)
_received :: proc(p: ^process.Process, data: rawptr, message: rawptr) {
	m := (^rpc.Message)(message)
	defer rpc.free_message(m)
	t := (^Link)(data).talk
	switch m.what {
	case .Closed: // it can say nothing any more; _ended tells the rest
		process.stop(p)
		return
	case .Log:
		if t != nil {
			delete(t.log)
			t.log = strings.clone(strings.trim_space(m.garbled))
		}
		return
	case .Broken:
		if t != nil do _lose(t, "it sent a message of more than 16 MiB")
		return
	case .Garbled:
		if t == nil do return
		t.garbled += 1
		if t.garbled <= GARBLED_MAX && _turn(t) != nil {
			_put_note(t, .Note, "[not a message: %s]", _clone_visible(rpc.one_line(m.garbled), context.temp_allocator))
		}
		return
	case .Value:
	}
	object, _ := m.value.(json.Object)
	id, has_id := object["id"]
	method, has_method := object["method"].(json.String)
	if t == nil {
		if has_id && !has_method do process.stop(p) // it has closed the session
		return
	}
	params, _ := object["params"].(json.Object)
	switch {
	case has_method && has_id:
		_requested(t, rpc.id_json(id), method, params, (^Details)(m.extra))
	case has_method:
		switch method {
		case "session/update":
			session, _ := params["sessionId"].(json.String)
			if at := _with_session(t, session); at != nil do _update(at, params, (^Details)(m.extra))
		case "elicitation/complete":
			_page_done(t, _text_of(params, "elicitationId").? or_else "")
		case "auth/status_update":
			_learn_account(t, params)
		case "$/cancel_request":
			if request, named := params["requestId"]; named do _withdraw(t, rpc.id_json(request))
		}
	case has_id:
		asked, waiting := t.awaited[rpc.integer(id)]
		if !waiting do return
		delete_key(&t.awaited, rpc.integer(id))
		result, _ := object["result"].(json.Object)
		problem, failed := object["error"].(json.Object)
		_answered(t, asked, rpc.integer(id), result, problem, failed)
	}
}

@(private)
_requested :: proc(t: ^Talk, id, method: string, params: json.Object, details: ^Details) {
	switch method {
	case "session/request_permission", "fs/read_text_file", "fs/write_text_file", "terminal/create",
	     "terminal/output", "terminal/wait_for_exit", "terminal/kill", "terminal/release":
	case "elicitation/create":
		_ask_form(t, id, params, details)
		return
	case:
		_refuse(t, id, rpc.METHOD_NOT_FOUND, "tzt does not do this")
		return
	}
	session, _ := params["sessionId"].(json.String)
	asker := _with_session(t, session)
	if asker == nil {
		_refuse(t, id, INVALID_PARAMS, "no such session")
		return
	}
	switch method {
	case "session/request_permission":
		_ask_permission(asker, id, params, details)
	case "fs/read_text_file":
		_ask_file(asker, id, params, write = false)
	case "fs/write_text_file":
		_ask_file(asker, id, params, write = true)
	case "terminal/create":
		_ask_terminal(asker, id, params)
	case:
		_use_terminal(asker, id, method, params)
	}
}

@(private)
_answered :: proc(t: ^Talk, asked: Asked, number: int, result, problem: json.Object, failed: bool) {
	e := t.a.e
	text, _ := problem["message"].(json.String)
	why := _clone_visible(rpc.one_line(text) if text != "" else "it gave no reason", context.temp_allocator)
	needs_login := failed && rpc.integer(problem["code"]) == LOGIN_REQUIRED
	if failed {
		// More may be said where only programs look.
		if data, ok := problem["data"]; ok && data != nil {
			b := strings.builder_make(context.temp_allocator)
			_write_value(&b, data, 1)
			why = fmt.tprintf("%s\n%s", why, strings.trim_right_space(strings.to_string(b)))
		}
	}
	switch asked {
	case .Initialize:
		if failed {
			_lose(t, fmt.tprintf("it could not start: %s", why))
			return
		}
		if version := rpc.integer(result["protocolVersion"]); version != PROTOCOL_VERSION {
			_lose(t, fmt.tprintf("it speaks version %d of the protocol, tzt speaks %d", version, PROTOCOL_VERSION))
			return
		}
		able, _ := result["agentCapabilities"].(json.Object)
		t.able = _abilities_in(able)
		methods, _ := result["authMethods"].(json.Array)
		_read_logins(t, methods)
		t.state = .Connected
		_expect_nothing(t)
		_open_session(t)
	case .Session:
		_expect_nothing(t)
		session, _ := result["sessionId"].(json.String)
		if session == "" {
			t.state = .Connected
			_end_replay(t, loaded = false)
			if _turn(t) == nil do _tell(t) // the next prompt says it
			else if needs_login do _tell_login(t, why)
			else do _put_note(t, .Trouble, "[no session: %s]", why if failed else "it gave no name for one")
			_end_turn(t)
			editor.fail(e, "%s needs a login" if needs_login else "%s did not start a session", t.name)
			return
		}
		t.session = strings.clone(session)
		t.state = .Ready
		delete(t.before)
		t.before = ""
		t.sessions += 1
		if t.sessions > 1 || t.replayed do _put_note(t, .Note, "[this is a new session: %s does not know what is said above]", t.name)
		_learn_settings(t, result)
		if t.replay.id != "" { // chosen meanwhile
			_open_session(t)
			return
		}
		_ask_for_list(t)
		_choose_again(t)
	case .Resume:
		_expect_nothing(t)
		if failed {
			if needs_login { // it is still there after that
				t.state = .Connected
				delete(t.session)
				t.session = ""
				if _turn(t) == nil do _tell(t)
				else do _tell_login(t, why)
				_end_turn(t)
				editor.fail(e, "%s needs a login", t.name)
				return
			}
			delete(t.before)
			t.before = ""
			_open_session(t)
			return
		}
		t.state = .Ready
		delete(t.before)
		t.before = ""
		_put_note(t, .Note, "[%s was started again, and goes on with this session]", t.name)
		_learn_settings(t, result)
		if t.replay.id != "" { // chosen meanwhile
			_open_session(t)
			return
		}
		_ask_for_list(t)
		_choose_again(t)
	case .Load:
		_expect_nothing(t)
		if failed {
			editor.fail(e, "%s could not open it: %s", t.name, rpc.one_line(why))
			_end_replay(t, loaded = false)
			_open_session(t)
			return
		}
		t.state = .Ready
		t.sessions = 1
		for chosen in t.chosen do _free_chosen(chosen) // for another session
		clear(&t.chosen)
		_learn_settings(t, result)
		if .Load not_in t.able do _put_note(t, .Note, "[%s goes on with this session, but cannot tell what was said in it]", t.name)
		_end_replay(t, loaded = true)
		_ask_for_list(t)
		_tell(t)
	case .List:
		_was_listed(t, result, why, failed)
	case .Close: // it is over either way
	case .Delete:
		_was_deleted(t, number, why, failed && rpc.integer(problem["code"]) != NOT_FOUND)
	case .Title:
		if failed {
			editor.fail(e, "%s keeps the title: %s", t.name, rpc.one_line(why))
			return
		}
		delete(t.title)
		t.title = _read_line(result, "title")
		_show_agents(t.a)
		editor.say(e, "%s is called %s now", t.name, t.title)
	case .Logout:
		_was_logged_out(t, why, failed)
	case .Account:
		if !failed do _learn_account(t, result)
	case .Prompt:
		turn := _turn(t)
		if turn == nil do return
		reason, _ := result["stopReason"].(json.String)
		switch {
		case needs_login:
			_tell_login(t, why)
			editor.fail(e, "%s needs a login", t.name)
			turn.again = true
		case failed && turn.phase != .Cancelling:
			_put_note(t, .Trouble, "\n[error: %s]", why)
			first, _, _ := strings.partition(why, "\n")
			editor.fail(e, "%s: %s", t.name, first)
		case turn.phase == .Cancelling:
			_put_note(t, .Stop, "\n[stopped]")
		case reason != "end_turn":
			_put_note(t, .Stop, "\n[stopped: %s]", _clone_visible(rpc.one_line(reason), context.temp_allocator) if reason != "" else "it gave no reason")
		}
		_end_turn(t)
	case .Login:
		if failed {
			editor.fail(e, "%s could not log in: %s", t.name, rpc.one_line(why))
			return
		}
		editor.say(e, "%s has logged in; :w sends the prompt", t.name)
		if t.state == .Connected do _open_session(t)
	case .Set:
		_was_set(t, number, result, why, failed)
	}
}

@(private)
_update :: proc(t: ^Talk, params: json.Object, details: ^Details) {
	update, _ := params["update"].(json.Object)
	what, _ := update["sessionUpdate"].(json.String)
	if t.state == .Opening && t.session != "" && !_held_up(t) do _expect_within(t, t.a.start_ms) // it is at it
	if _told_already(t) do switch what {
	case "current_mode_update", "config_option_update", "available_commands_update", "session_info_update", "usage_update", "subagent_update":
	case: return
	}
	if t.child != nil && _is_history(t) && (what == "current_mode_update" || what == "config_option_update") do return
	if t.replay.id != "" || t.child != nil do switch what {
	case "user_message_chunk":
		_tell_again(t, mine = true)
		_put(t, _block_text(update["content"]))
	case "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update", "plan", "plan_update", "plan_removed", "compaction_update", "compaction_summary_chunk",
	     "subagent_update", "session_message", "session_message_chunk":
		_tell_again(t, mine = false)
	}
	switch what {
	case "agent_message_chunk":
		_part_messages(t, update)
		_speak(t, .Said)
		if details != nil do _put_line(t, "\n%s", _keep_pictures(t, details))
		else do _put(t, _block_text(update["content"]))
	case "agent_thought_chunk":
		_part_messages(t, update)
		_speak(t, .Thought)
		_put(t, _block_text(update["content"]))
	case "tool_call", "tool_call_update":
		if details == nil do return
		if !_occupied(t) && t.child == nil && what == "tool_call_update" && _tool_of(t, details) == nil do return // of a turn that is over
		_tell_tool(t, _learn(t, details))
	case "plan":
		_put_plan(t, "", _plan_items(update))
	case "plan_update":
		_tell_named_plan(t, update)
	case "plan_removed":
		_drop_plan(t, _text_of(update, "planId").? or_else "")
	case "subagent_update":
		_learn_child(t, update)
	case "session_message":
		_tell_letter(t, update, chunk = false)
	case "session_message_chunk":
		_tell_letter(t, update, chunk = true)
	case "usage_update":
		_learn_usage(t, update)
	case "notice":
		_tell_notice(t, update)
	case "compaction_update":
		_tell_compaction(t, update)
	case "compaction_summary_chunk":
		_add_summary(t, update)
	case "current_mode_update":
		mode, _ := update["currentModeId"].(json.String)
		_now_is(t, MODE, mode)
		if _turn(t) == nil || _told_already(t) do return // the status line says it
		_speak(t, .Work)
		_put_note(t, .Note, "[mode: %s]", _clone_visible(rpc.one_line(mode), context.temp_allocator))
	case "config_option_update":
		_learn_settings(t, update)
	case "available_commands_update":
		if t.child == nil do _learn_orders(t, update) // nobody can give a child orders
	case "session_info_update":
		if "title" not_in update do return
		delete(t.title)
		t.title = _read_line(update, "title")
		_show_agents(t.a)
	}
}

// _part_messages starts a paragraph for a message that is another one than the
// one before, though the same one speaks.
@(private)
_part_messages :: proc(t: ^Talk, update: json.Object) {
	id := _text_of(update, "messageId").? or_else ""
	if id == "" || id == t.message do return
	if t.message != "" && (t.voice == .Said || t.voice == .Thought) do t.voice, t.fresh = .Work, true
	delete(t.message)
	t.message = strings.clone(id)
}

@(private)
_tool_of :: proc(t: ^Talk, details: ^Details) -> ^Tool {
	id := details.id.? or_else ""
	for &known in t.tools do if known.id == id do return &known
	return nil
}

// _learn keeps what a message says about a tool call. Later messages, also
// questions, tell only what is new.
@(private)
_learn :: proc(t: ^Talk, details: ^Details) -> ^Tool {
	tool := _tool_of(t, details)
	if tool == nil {
		append(&t.tools, Tool{id = strings.clone(details.id.? or_else "")})
		tool = &t.tools[len(t.tools) - 1]
	}
	keep :: proc(old: ^string, new: ^Maybe(string)) {
		if text, ok := new.?; ok {
			delete(old^)
			old^ = text
			new^ = nil
		}
	}
	keep(&tool.title, &details.title)
	keep(&tool.kind, &details.kind)
	keep(&tool.places, &details.places)
	keep(&tool.input, &details.input)
	keep(&tool.name, &details.name)
	keep(&tool.output, &details.output)
	if details.content != nil {
		delete(tool.pictures)
		tool.pictures = strings.concatenate({_keep_pictures(t, details), _session_lines(t, details.sessions[:])})
		shown := make([dynamic]int)
		for id in details.terminals do if term := _terminal_named(t, id); term != nil do append(&shown, term.number)
		delete(tool.terminals)
		tool.terminals = shown[:]
	}
	keep(&tool.content, &details.content)
	if status, ok := details.status.?; ok && status != tool.status {
		delete(tool.status)
		tool.status = _clone_visible(rpc.one_line(status))
	}
	return tool
}

// _keep_pictures hands over the pictures of details, and returns a line that
// shows each.
@(private)
_keep_pictures :: proc(t: ^Talk, details: ^Details) -> string {
	b := strings.builder_make(context.temp_allocator)
	pictures := t.a.e.pictures
	for file in details.pictures {
		if pictures.keep == nil {
			delete(file)
			strings.write_string(&b, "[image]\n")
		} else if address := pictures.keep(pictures.data, file); address != "" {
			fmt.sbprintf(&b, "%s%s)\n", PICTURE, strings.trim_prefix(address, markup.KEPT))
		} else {
			strings.write_string(&b, "[image: no room for more]\n")
		}
	}
	clear(&details.pictures)
	return strings.to_string(b)
}

@(private)
_tell_tool :: proc(t: ^Talk, tool: ^Tool) {
	if !_hears(t) do return
	over := tool.status == COMPLETED || tool.status == BROKEN || tool.status == STOPPED
	_speak(t, .Work)
	if !t.at_start do _put(t, "\n")
	parts := &t.area.page.parts
	defer t.kind, t.fresh = .Work, true
	if !tool.told {
		tool.told = true
		t.kind, t.fresh = .Work, true
		_put_line(t, "* %s%s%s", tool.kind, ": " if tool.kind != "" else "", tool.title if tool.title != "" else tool.name)
		_put_indented(t, tool.places)
		tool.part = _newest(t)
	}
	if !over do return
	t.kind, t.fresh = .Result, true
	_put_line(t, "* %s: %s", tool.status, tool.title if tool.title != "" else tool.name)
	_put_indented(t, tool.content if tool.content != "" || tool.pictures != "" || len(tool.terminals) > 0 else tool.output)
	_put_indented(t, tool.pictures)
	for number in tool.terminals do if term := _terminal(t.a, number); term != nil do _put_indented(t, _terminal_tail(term))
	at := _newest(t)
	result := &parts[at]
	result.pictured = tool.pictures != ""
	result.outcome = .Good if tool.status == COMPLETED else .Stopped if tool.status == STOPPED else .Bad
	result.paired = tool.part == at - 1
	parts[tool.part].outcome = result.outcome
	_repaint(&t.area.page, tool.part)
	delete(tool.content)
	tool.content = ""
	delete(tool.status)
	tool.status = strings.clone(TOLD)
}

// _stop_tools shows at once what the person does not want any more. The agent
// may still tell how it ended.
@(private)
_stop_tools :: proc(t: ^Talk) {
	for &tool in t.tools do if tool.told && tool.status != TOLD {
		delete(tool.status)
		tool.status = strings.clone(STOPPED)
		_tell_tool(t, &tool)
	}
}

@(private)
_put_indented :: proc(t: ^Talk, text: string) {
	rest := text
	count := 0
	for line in strings.split_lines_iterator(&rest) {
		if count == TOOL_LINES {
			_put_line(t, "  [%d more lines]", strings.count(rest, "\n") + 1)
			return
		}
		_put_line(t, "  %s", line)
		count += 1
	}
}

// _follow_line opens the first place that a line names: a path with a line
// number behind it.
@(private)
_follow_line :: proc(state: rawptr, _, line: string, _: int) -> editor.Follow_Target {
	if number := _numbered_in(line, SUBAGENT); number > 0 do return {line = -1, command = "agent-subagent", arguments = fmt.tprintf("%d", number)}
	if number := _numbered_in(line, TERMINAL); number > 0 do return {line = -1, command = "agent-terminal", arguments = fmt.tprintf("%d", number)}
	return _follow_places((^Area)(state).cwd, line)
}

@(private)
_follow_places :: proc(cwd, line: string) -> editor.Follow_Target {
	QUOTES :: "\"'`()[]<>{},;"
	rest := strings.trim_space(line)
	for word in strings.fields_iterator(&rest) {
		path, number, ok := _place_in(strings.trim(word, QUOTES))
		if ok do return _target(cwd, path, number)
	}
	// A path of its own on a line may have blanks in it.
	path, number, ok := _place_in(strings.trim_space(line))
	if ok do return _target(cwd, path, number)
	return {line = -1}
}

@(private)
_target :: proc(cwd, path: string, number: int) -> editor.Follow_Target {
	full := path if strings.has_prefix(path, "/") else fmt.tprintf("%s/%s", strings.trim_suffix(cwd, "/"), path)
	return {path = full, line = number - 1}
}

// _place_in takes "path:12", "path:12:3" and "path:12-20" apart.
@(private)
_place_in :: proc(word: string) -> (path: string, line: int, ok: bool) {
	if strings.contains(word, "://") do return
	colon := strings.index_byte(word, ':')
	if colon <= 0 do return
	digits := word[colon + 1:]
	end := 0
	for end < len(digits) && digits[end] >= '0' && digits[end] <= '9' do end += 1
	if end < len(digits) && strings.index_byte(":-.,", digits[end]) < 0 do return
	line = _number(digits[:end])
	path = word[:colon]
	return path, line, line > 0 && strings.contains_any(path, "/.")
}
