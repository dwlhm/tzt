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
}

// Login is a way to log in that the agent offers.
@(private)
Login :: struct {
	id, name, about: string,
}

@(private)
Tool :: struct {
	id, title, kind, status: string,
	places, input, content:  string,
	pictures:                string, // a line for each in content
	told:                   bool,
	part:                    int, // where it was told
}

@(private)
_free_tool :: proc(tool: Tool) {
	for text in ([?]string{tool.id, tool.title, tool.kind, tool.status, tool.places, tool.input, tool.content, tool.pictures}) do delete(text)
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
				`{{"protocolVersion":%d,"clientCapabilities":{{"fs":{{"readTextFile":true,"writeTextFile":true}},"terminal":false}},"clientInfo":{{"name":"tzt","title":"tzt","version":"1"}}}}`,
				PROTOCOL_VERSION,
			))
		},
		drained = proc(_: ^process.Process, data: rawptr) {
			if t := (^Link)(data).talk; t != nil do _next_file(t)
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
	if t.link != nil {
		process.stop(t.link.process)
		t.link.talk = nil
		t.link = nil
	}
	_end_replay(t, loaded = false)
	_forget_session(t)
	_expect_nothing(t)
	first, _, _ := strings.partition(why, "\n")
	if turn := _turn(t); turn != nil && turn.phase != .Settling {
		_put_note(t, .Trouble, "\n[%s is gone: %s]", t.name, _clone_visible(why, context.temp_allocator))
		_end_turn(t)
	}
	_tell(t)
	editor.fail(t.a.e, "%s is gone: %s", t.name, first)
}

@(private)
_forget_session :: proc(t: ^Talk) {
	t.state = .Off
	t.can_list, t.can_load, t.listing = false, false, 0
	delete(t.session)
	t.session = ""
	delete(t.log)
	t.log = ""
	clear(&t.awaited)
	for login in t.logins {
		delete(login.id)
		delete(login.name)
		delete(login.about)
	}
	clear(&t.logins)
	for tool in t.tools do _free_tool(tool)
	clear(&t.tools)
	_forget_settings(t)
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
	if t.link == nil do return
	process.write(t.link.process, transmute([]u8)fmt.tprintf("%s\n", body))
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

@(private)
_open_session :: proc(t: ^Talk) {
	if t.replay.id != "" && !t.can_load {
		editor.fail(t.a.e, "%s cannot go on with an earlier conversation", t.name)
		_end_replay(t, loaded = false)
		if t.session != "" {
			_tell(t)
			return
		}
	}
	// Answers for the session before say nothing about this one.
	stale := make([dynamic]int, context.temp_allocator)
	for number, asked in t.awaited do if asked != .Login do append(&stale, number)
	for number in stale do delete_key(&t.awaited, number)
	t.listing = 0
	_forget_asked(t)
	_free_settings(&t.settings)
	_show_settings(t)
	t.state = .Opening
	_expect_within(t, t.a.start_ms)
	delete(t.session)
	t.session = ""
	if t.replay.id != "" {
		t.session = strings.clone(t.replay.id) // it is told before the answer
		_ask(t, .Load, "session/load", fmt.tprintf(
			`{{"sessionId":"%s","cwd":"%s","mcpServers":[]}}`, rpc.escape(t.session), rpc.escape(t.cwd),
		))
		_tell(t)
		return
	}
	_ask(t, .Session, "session/new", fmt.tprintf(`{{"cwd":"%s","mcpServers":[]}}`, rpc.escape(t.cwd)))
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
	if t == nil do return
	object, _ := m.value.(json.Object)
	id, has_id := object["id"]
	method, has_method := object["method"].(json.String)
	params, _ := object["params"].(json.Object)
	switch {
	case has_method && has_id:
		_requested(t, rpc.id_json(id), method, params, (^Details)(m.extra))
	case has_method:
		switch method {
		case "session/update":
			session, _ := params["sessionId"].(json.String)
			if t.session != "" && session == t.session do _update(t, params, (^Details)(m.extra))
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
	case "session/request_permission", "fs/read_text_file", "fs/write_text_file":
	case:
		_refuse(t, id, rpc.METHOD_NOT_FOUND, "tzt does not do this")
		return
	}
	session, _ := params["sessionId"].(json.String)
	if t.session == "" || session != t.session {
		_refuse(t, id, INVALID_PARAMS, "no such session")
		return
	}
	switch method {
	case "session/request_permission":
		_ask_permission(t, id, params, details)
	case "fs/read_text_file":
		_ask_file(t, id, params, write = false)
	case "fs/write_text_file":
		_ask_file(t, id, params, write = true)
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
		t.can_load, _ = able["loadSession"].(json.Boolean)
		sessions, _ := able["sessionCapabilities"].(json.Object)
		_, t.can_list = sessions["list"].(json.Object)
		methods, _ := result["authMethods"].(json.Array)
		for entry in methods {
			method, _ := entry.(json.Object)
			// The others need a program in a terminal, which is not offered.
			if type, typed := method["type"].(json.String); typed && type != "agent" do continue
			login: Login
			login.id = strings.clone(_text_of(method, "id").? or_else "")
			login.name = _clone_visible(rpc.one_line(_text_of(method, "name").? or_else ""))
			login.about = _clone_visible(rpc.one_line(_text_of(method, "description").? or_else ""))
			append(&t.logins, login)
		}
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
		t.sessions += 1
		if t.sessions > 1 || t.replayed do _put_note(t, .Note, "[this is a new session: %s does not know what is said above]", t.name)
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
		_end_replay(t, loaded = true)
		_ask_for_list(t)
		_tell(t)
	case .List:
		_was_listed(t, result, why, failed)
	case .Prompt:
		turn := _turn(t)
		if turn == nil do return
		reason, _ := result["stopReason"].(json.String)
		switch {
		case needs_login:
			_tell_login(t, why)
			editor.fail(e, "%s needs a login", t.name)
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
_tell_login :: proc(t: ^Talk, why: string) {
	_put_note(t, .Trouble, "\n[%s needs a login: %s]", t.name, why)
	for login in t.logins {
		_put_note(t, .Trouble, "  :agent-login %s   %s%s%s", _clone_visible(login.id, context.temp_allocator), login.name, ": " if login.about != "" else "", login.about)
	}
	_put_note(t, .Trouble, "  Or log in with the program itself, in a terminal: %s", t.command)
}

@(private)
_cmd_login :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	t := _talk_here((^Agent)(data))
	if t == nil || t.state != .Connected && t.state != .Ready {
		editor.fail(e, "No agent waits for a login")
		return
	}
	wanted := strings.trim_space(arguments)
	if wanted == "" && len(t.logins) == 1 do wanted = t.logins[0].id
	for login in t.logins do if login.id == wanted {
		_ask(t, .Login, "authenticate", fmt.tprintf(`{{"methodId":"%s"}}`, rpc.escape(login.id)))
		editor.say(e, "Asked %s to log in with %s", t.name, login.name)
		return
	}
	names := strings.builder_make(context.temp_allocator)
	for login in t.logins do fmt.sbprintf(&names, " %s", login.id)
	if len(t.logins) == 0 do editor.fail(e, "%s offers no login here; log in with the program itself", t.name)
	else do editor.fail(e, "Which login? One of%s", _clone_visible(strings.to_string(names), context.temp_allocator))
}

@(private)
_update :: proc(t: ^Talk, params: json.Object, details: ^Details) {
	update, _ := params["update"].(json.Object)
	what, _ := update["sessionUpdate"].(json.String)
	if t.replay.id != "" && t.state == .Opening do _expect_within(t, t.a.start_ms) // it is at it
	if t.replay.id != "" do switch what {
	case "user_message_chunk":
		_tell_again(t, mine = true)
		_put(t, _block_text(update["content"]))
	case "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update", "plan":
		_tell_again(t, mine = false)
	}
	switch what {
	case "agent_message_chunk":
		_speak(t, .Said)
		if details != nil do _put_line(t, "\n%s", _keep_pictures(t, details))
		else do _put(t, _block_text(update["content"]))
	case "agent_thought_chunk":
		_speak(t, .Thought)
		_put(t, _block_text(update["content"]))
	case "tool_call", "tool_call_update":
		if details != nil do _tell_tool(t, _learn(t, details))
	case "plan":
		_tell_plan(t, update)
	case "current_mode_update":
		mode, _ := update["currentModeId"].(json.String)
		_now_is(t, MODE, mode)
		if _turn(t) == nil do return // the status line says it
		_speak(t, .Work)
		_put_note(t, .Note, "[mode: %s]", _clone_visible(rpc.one_line(mode), context.temp_allocator))
	case "config_option_update":
		_learn_settings(t, update)
	case "available_commands_update":
		_learn_orders(t, update)
	case "session_info_update":
		if "title" not_in update do return
		delete(t.title)
		t.title = _read_line(update, "title")
		_show_agents(t.a)
	}
}

// _learn keeps what a message says about a tool call. Later messages, also
// questions, tell only what is new.
@(private)
_learn :: proc(t: ^Talk, details: ^Details) -> ^Tool {
	id := details.id.? or_else ""
	tool: ^Tool
	for &known in t.tools do if known.id == id do tool = &known
	if tool == nil {
		append(&t.tools, Tool{id = strings.clone(id)})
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
	if details.content != nil {
		delete(tool.pictures)
		tool.pictures = strings.clone(_keep_pictures(t, details))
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
	if !_hears(t) do return // its output belongs to a turn that is over
	over := tool.status == "completed" || tool.status == "failed"
	_speak(t, .Work)
	if !t.at_start do _put(t, "\n")
	parts := &t.area.page.parts
	defer t.kind, t.fresh = .Work, true
	if !tool.told {
		tool.told = true
		t.kind, t.fresh = .Work, true
		_put_line(t, "* %s%s%s", tool.kind, ": " if tool.kind != "" else "", tool.title)
		_put_indented(t, tool.places)
		tool.part = len(parts) - 1
	}
	if !over do return
	t.kind, t.fresh = .Result, true
	_put_line(t, "* %s: %s", tool.status, tool.title)
	_put_indented(t, tool.content)
	_put_indented(t, tool.pictures)
	result := &parts[len(parts) - 1]
	result.pictured = tool.pictures != ""
	result.outcome = .Good if tool.status == "completed" else .Bad
	result.paired = tool.part == len(parts) - 2
	parts[tool.part].outcome = result.outcome
	_repaint(&t.area.page, tool.part)
	delete(tool.content)
	tool.content = ""
	delete(tool.status)
	tool.status = strings.clone("told")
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

@(private)
_tell_plan :: proc(t: ^Talk, update: json.Object) {
	b := strings.builder_make(context.temp_allocator)
	entries, _ := update["entries"].(json.Array)
	for item in entries {
		entry, _ := item.(json.Object)
		content, _ := entry["content"].(json.String)
		box := " "
		switch status, _ := entry["status"].(json.String); status {
		case "completed": box = "x"
		case "in_progress": box = ">"
		}
		fmt.sbprintf(&b, "[%s] %s\n", box, _clone_visible(rpc.one_line(content), context.temp_allocator))
	}
	plan := strings.to_string(b)
	if plan == t.plan || plan == "" do return
	delete(t.plan)
	t.plan = strings.clone(plan)
	_speak(t, .Work)
	_put_line(t, PLAN)
	_put_indented(t, plan)
}

// _follow_line opens the first place that a line names: a path with a line
// number behind it.
@(private)
_follow_line :: proc(state: rawptr, _, line: string, _: int) -> editor.Follow_Target {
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
