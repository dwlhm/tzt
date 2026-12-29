package agent

// Coding agents as text: a conversation is a buffer. What is written below its
// last marker is sent with :w, the answer comes in at the end of it. The agent
// is a program the person names in their config; it speaks the Agent Client
// Protocol, version 1 (https://agentclientprotocol.com).
//
// tzt never says yes for the person: see questions.odin. What an agent did to
// the files of a repository can be looked at and taken back: see snapshot.odin
// and review.odin.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:process"
import "tzt:rope"
import "tzt:rpc"

@(private)
SCHEME :: "agent://"

// TIMER is for every deadline of every conversation: the nearest is armed.
@(private)
TIMER :: "agent"

Agent :: struct {
	e:         ^editor.Editor,
	recipes:   [dynamic]Recipe,
	servers:   [dynamic]Server, // that every agent gets
	logging_in: u64, // the document of the conversation whose agent does, in the terminal
	talks:    [dynamic]^Talk,
	links:     [dynamic]^Link, // one for each process, until it is gone
	uses:      u64, // counts them, for Talk.used
	asked:     int, // numbers the questions
	born:      int, // numbers the subagents
	terminals: [dynamic]^Terminal, // the commands that run, and those that can still be seen
	started:   int, // numbers them
	questions: [dynamic]^Question, // that have no answer yet, oldest first
	filling:   Filling,
	closing:   u64, // a document to close once the key is dealt with
	// How long an agent may take to start and to stop a turn.
	start_ms:  int,
	cancel_ms: int,
	// How long it may work between turns with what its last subagent found.
	after_ms:  int,
	opener:   string, // the program that opens a page in the browser; not owned
}

@(private)
Recipe :: struct {
	name, command: string,
	directories:   [dynamic]string, // besides the one it works in
	instructions:  string, // the path of a file, or ""
	earlier:       [dynamic]Earlier, // the sessions it told last, the latest first
	listed:        bool, // it was asked for them
}

@(private)
State :: enum {
	Off,
	Starting, // initialize is not answered
	Connected, // there is no session yet
	Opening, // session/new is not answered
	Ready,
}

// Talk is one conversation. It lives as long as its document.
Talk :: struct {
	a:         ^Agent,
	name:      string, // that of the agent, with a number if it is not the first
	agent:     string,
	title:     string, // from the agent, or ""
	used:      u64, // higher than that of every conversation used before it
	path:      string, // of the document
	command:   string,
	cwd:       string, // where the agent works, without links
	document:  u64,
	area:      ^Area,
	state:     State,
	link:      ^Link, // nil: no process
	session:   string,
	sessions:  int, // how many there have been
	next_id:   int,
	awaited:   map[int]Asked,
	deadline:  Maybe(time.Tick), // the agent must have answered by then
	logins:    [dynamic]Login,
	log:       string, // the end of its stderr
	garbled:   int,
	turns:     [dynamic]^Turn,
	tools:     [dynamic]Tool, // of the turn
	plans:     [dynamic]Plan,
	child:     ^Child, // nil: it is a conversation of the person
	children:  [dynamic]^Talk, // also those of children; owned
	rested:    Maybe(time.Tick), // when one of them was done last
	refused:   bool, // the person stopped it: it does nothing more before the next prompt
	letters:   [dynamic]Letter,
	letter:    int, // the one that was told of last, or -1
	message:   string, // the id of the message that is being said, or ""
	aside:     bool, // something was said above the prompt that is open
	usage:     string, // for the status line, or ""
	shortened: Compaction,
	voice:     Voice,
	at_start:  bool, // the text ends with a line break
	touched:   u64, // the state of the document when the turn began
	next:      [dynamic]string, // for the next prompt
	late:      strings.Builder, // said while no turn ran
	files:     [dynamic]^File_Request,
	filing:    ^File_Request, // the one at work
	snapshot:  ^Snapshot, // lent to the job while one runs
	taking:    ^Snapshot_Job,
	kind:      Part_Kind, // what is added next is this
	fresh:     bool, // and a part of its own, even after one of its kind
	settings:   [dynamic]Setting, // of the session
	first_mode: string, // that the session started in
	chosen:     [dynamic]Chosen, // by the person, the latest last
	asked_for:  map[int]Chosen, // by the number of the request; see _set
	choosing:   int, // the request that _choose_again waits for, or 0
	able:       bit_set[Ability],
	before:     string, // the session of the process before this one, or ""
	roots:      []string, // where the agent may have files; the first is cwd
	account:    Account,
	pages:      [dynamic]string, // the ids of those opened in the browser that the agent has not closed
	listing:   int, // the page of that list that is asked for; 0: none is
	replay:     Replay,
	replayed:   bool, // its text is that of an earlier session
}

// Link is what a process knows of its conversation, which may go first.
@(private)
Link :: struct {
	a:       ^Agent,
	talk:    ^Talk, // nil once the conversation is gone or gave up on it
	process: ^process.Process,
	until:   Maybe(time.Tick), // it closes its session until then
}

@(private)
Phase :: enum {
	Preparing, // the snapshot and the agent are not both ready
	Running,
	Cancelling,
	Settling, // what it changed is looked at
	Over,
}

Turn :: struct {
	number:       int,
	phase:        Phase,
	prompt:       string,
	message:      string, // the prompt as the inside of a JSON string
	attached:     []Attachment, // until they are sent
	root:         string, // of the repository
	before:       string, // the tree
	after:        string,
	photographed: bool, // the snapshot before it is done, or there is none
	problem:      string, // why there is no snapshot
	uncovered:    []string,
	changes:      []Change,
	saved:        [dynamic]string, // files saved from tzt meanwhile
	again:        bool, // the agent did not take the prompt: it is that of the next turn
	company:      bool, // another agent was at work too
	taken:        [dynamic]u64, // the parts that were taken back, see Part.key
	undone:       bool,
	began:        time.Tick,
	head:         int, // the part with the line above the answer
}

add :: proc(e: ^editor.Editor) -> ^Agent {
	a := new(Agent)
	a.e = e
	a.start_ms, a.cancel_ms, a.after_ms, a.opener = 60_000, 10_000, 60_000, "open"
	append(&e.sources, editor.Source{load = _refuse_load})
	for spec in ([?]struct {
		name: string,
		run:  proc(e: ^editor.Editor, data: rawptr, arguments: string, force: bool),
		keys: string,
		help: string,
	} {
		{"agent", _cmd_agent, "<C-g>g", "talk to a coding agent: agent [name]"},
		{"agent-config", _cmd_config, "", "name a coding agent: agent-config <name> <command>"},
		{"agent-list", _cmd_list, "<C-g>l", "list the conversations, to go to one, start one or end one"},
		{"agent-new", _cmd_new, "<C-g>n", "start another conversation: agent-new [name]"},
		{"agent-earlier", _cmd_earlier, "", "list what was talked about with an agent before: agent-earlier <name>"},
		{"agent-resume", _cmd_resume, "", "go on with an earlier conversation, chosen in the list: agent-resume <name> <session>"},
		{"agent-send", _cmd_send, "<C-g>s", "put the selection, line, list or diff in the prompt of the agent: agent-send [all or diagnostics]"},
		{"agent-cancel", _cmd_cancel, "<C-g>c", "stop the answer of the agent"},
		{"agent-question", _cmd_question, "<C-g>p", "show what the agent asks"},
		{"agent-answer", _cmd_answer, "", "answer a question that is shown: agent-answer <question> <option>"},
		{"agent-set", _cmd_set, "<C-g>m", "choose the model, the mode and what else the agent offers: agent-set [setting] [value]"},
		{"agent-subagent", _cmd_subagent, "", "show what a subagent does, chosen in the conversation: agent-subagent <number>"},
		{"agent-terminal", _cmd_terminal, "", "show what a command of the agent writes, chosen in the conversation: agent-terminal <number>"},
		{"agent-title", _cmd_title, "", "name the conversation: agent-title <text>"},
		{"agent-account", _cmd_account, "", "show who the agent is logged in as, to log in or out"},
		{"agent-login", _cmd_login, "", "let the agent log in: agent-login [method]"},
		{"agent-login-run", _cmd_login_run, "", "run the login that is shown, in this terminal"},
		{"agent-logout", _cmd_logout, "", "let the agent log out"},
		{"agent-server", _cmd_server, "", "give the agents an MCP server: agent-server <name> [NAME=value ...] <command or address> [arguments]"},
		{"agent-directory", _cmd_directory, "", "give an agent another directory: agent-directory <agent> <path>"},
		{"agent-instructions", _cmd_instructions, "", "give an agent instructions from a file: agent-instructions <agent> <path>"},
		{"agent-review", _cmd_review, "<C-g>r", "show what a turn of the agent changed: agent-review [turn]"},
		{"agent-undo", _cmd_undo, "<C-g>u", "take back all that a turn of the agent changed: agent-undo [turn]"},
	}) {
		editor.add_command(e, spec.name, {run = spec.run, data = a, description = spec.help})
		if spec.keys == "" do continue
		for mode in editor.COMMAND_MODES do editor.add_key(e, mode, spec.keys, spec.name, "", spec.help, jump = true)
	}
	editor.add_hook(e, {on_save = _on_save, on_write = _on_write, on_close = _on_close, on_change = _on_change, on_look = _on_look, on_settle = _on_settle, data = a})
	return a
}

remove :: proc(a: ^Agent) {
	editor.cancel_timer(a.e, TIMER)
	for len(a.talks) > 0 do _drop_talk(a.talks[0])
	for link in a.links {
		process.abandon(link.process)
		free(link)
	}
	for term in a.terminals {
		if term.process != nil do process.abandon(term.process)
		_free_terminal(term)
	}
	delete(a.terminals)
	for &recipe in a.recipes {
		delete(recipe.name)
		delete(recipe.command)
		_forget_earlier(&recipe)
		delete(recipe.earlier)
		_delete_all(recipe.directories[:])
		delete(recipe.instructions)
	}
	for server in a.servers do _free_server(server)
	delete(a.servers)
	delete(a.recipes)
	delete(a.talks)
	delete(a.links)
	delete(a.questions)
	free(a)
}

// leave is for the end of the program, after editor.abandon: it waits until
// every agent and what it runs is gone, by force after the grace of a process.
leave :: proc(a: ^Agent) {
	SPARE_MS :: 1000
	begin := time.tick_now()
	limit := (process.GRACE_MS + SPARE_MS) * time.Millisecond
	for link in a.links do process.stop(link.process)
	#reverse for term in a.terminals {
		term.talk = nil // so that its end frees it
		if term.process != nil do process.stop(term.process)
		else do _forget_terminal(term)
	}
	for len(a.links) > 0 || len(a.terminals) > 0 {
		left := limit - time.tick_since(begin)
		if left <= 0 do return
		poll := posix.pollfd{fd = a.e.jobs.wake[0], events = {.IN}}
		posix.poll(&poll, 1, i32(left / time.Millisecond) + 1)
		jobs.collect(&a.e.jobs)
	}
}

@(private)
_refuse_load :: proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
	if !strings.has_prefix(path, SCHEME) do return .Not_Mine
	out.message = strings.clone("Conversations are not kept: :agent starts one")
	return .Failed
}

@(private)
_cmd_config :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	name, _, rest := strings.partition(strings.trim_space(arguments), " ")
	command := strings.trim_space(rest)
	if name == "" || command == "" || strings.contains_any(name, "/?#") || name == YOU {
		editor.fail(e, "Usage: agent <name> <command>")
		return
	}
	if recipe := _recipe_of(a, name); recipe != nil {
		delete(recipe.command)
		recipe.command = strings.clone(command)
		return
	}
	append(&a.recipes, Recipe{name = strings.clone(name), command = strings.clone(command)})
}

@(private)
_cmd_agent :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	name := strings.trim_space(arguments)
	if name == "" && (len(a.talks) > 1 || len(a.talks) == 0 && len(a.recipes) > 1) {
		_cmd_list(e, a, "", false)
		return
	}
	from := _leave_list(a) // a new conversation is in view at once
	if t := _want_talk(a, name); t != nil do _enter(t, from)
}

// _enter goes to a conversation from a file, or from elsewhere: nil.
@(private)
_enter :: proc(t: ^Talk, from: ^editor.Document) {
	_show_talk(t)
	_wake(t)
	if from != nil && !os.is_dir(from.path) do _mention(t, from)
}

@(private)
_document :: proc(t: ^Talk) -> ^editor.Document {
	return editor.document_of_id(t.a.e, t.document)
}

@(private)
_show_talk :: proc(t: ^Talk) {
	_use(t)
	if d := _document(t); d != nil do editor.show(t.a.e, d)
}

@(private)
_use :: proc(t: ^Talk) {
	t.a.uses += 1
	t.used = t.a.uses
}

// _last_used returns the conversation of agent, or of any if that is "", that
// was used last, or nil.
@(private)
_last_used :: proc(a: ^Agent, agent: string) -> (last: ^Talk) {
	for t in a.talks do if agent == "" || t.agent == agent {
		if last == nil || t.used > last.used do last = t
	}
	return
}

// _wake starts the agent before there is a prompt, so that it can say what it
// offers. When that fails the next prompt tries again.
@(private)
_wake :: proc(t: ^Talk) {
	if t.state != .Off || _turn(t) != nil do return
	_start(t)
	_tell(t)
}

// _talk_here returns the conversation that is in view, or used last. nil: none
// is open.
@(private)
_talk_here :: proc(a: ^Agent) -> ^Talk {
	if t := _shown_in(a, a.e.current); t != nil do return _root(t)
	if state := _review_of(a.e.current); state != nil {
		if t := _talk_of(a, state.talk); t != nil do return t
	}
	if menu := _menu_of(a.e.current); menu != nil {
		if t := _talk_of(a, menu.talk); t != nil do return t
	}
	return _last_used(a, "")
}

@(private)
_say_no_recipe :: proc(a: ^Agent) {
	editor.fail(a.e, "No agent is named: put `agent <name> <command>` in the config, see docs/agent.md")
}

// _recipe_of returns the recipe called name, or nil. It is valid until the
// config names another agent.
@(private)
_recipe_of :: proc(a: ^Agent, name: string) -> (found: ^Recipe) {
	for &recipe in a.recipes do if recipe.name == name do found = &recipe
	return
}

// _want_talk returns the conversation with the agent called name, a new one if
// there is none; "" is the one at hand. nil: it has said why.
@(private)
_want_talk :: proc(a: ^Agent, name: string) -> ^Talk {
	e := a.e
	name := name
	if name == "" {
		if t := _talk_here(a); t != nil do return t
		if len(a.recipes) == 0 {
			_say_no_recipe(a)
			return nil
		}
		if len(a.recipes) > 1 {
			names := strings.builder_make(context.temp_allocator)
			for recipe in a.recipes do fmt.sbprintf(&names, " %s", recipe.name)
			editor.fail(e, "Which agent? :agent and one of%s", strings.to_string(names))
			return nil
		}
		name = a.recipes[0].name
	}
	if agent, _, number := strings.partition(name, NUMBER); number != "" {
		exact := agent if number == "1" else name
		for t in a.talks do if t.name == exact do return t
		editor.fail(e, "There is no conversation %s; :agent-list shows all", name)
		return nil
	}
	if t := _last_used(a, name); t != nil do return t
	return _new_talk(a, name)
}

// _free_name returns the name of agent, with the lowest number that no
// conversation has if there is one already.
@(private)
_free_name :: proc(a: ^Agent, agent: string) -> string {
	name := strings.clone(agent)
	for number := 2; ; number += 1 {
		taken := false
		for t in a.talks do taken ||= t.name == name
		if !taken do return name
		delete(name)
		name = fmt.aprintf("%s%s%d", agent, NUMBER, number)
	}
}

// _new_talk opens another conversation with agent. nil: it has said why.
@(private)
_new_talk :: proc(a: ^Agent, agent: string) -> ^Talk {
	recipe := _recipe_of(a, agent)
	if recipe == nil {
		editor.fail(a.e, "No agent is called %s: put `agent %s <command>` in the config", agent, agent)
		return nil
	}
	directory, err := os.get_working_directory(context.temp_allocator)
	real, ok := disk.real_path(directory)
	if err != nil || !ok {
		editor.fail(a.e, "The working directory is gone")
		return nil
	}
	t := new(Talk)
	t.a = a
	t.agent, t.command = strings.clone(recipe.name), strings.clone(recipe.command)
	t.name = _free_name(a, t.agent)
	t.path = fmt.aprintf("%s%s", SCHEME, t.name)
	t.cwd = strings.clone(real)
	t.snapshot = new(Snapshot)
	t.area = new(Area)
	t.area.name, t.area.at = strings.clone(t.name), -1
	head := fmt.tprintf(
		"%s works in %s\n:w sends what is below the last \"%s\". :agent-cancel stops an answer, :bd ends the agent.\n",
		t.name, t.cwd, MARKER,
	)
	d := editor.new_scratch(a.e, t.path, {save = _save_prompt, forget = _forget_area, parent = proc(state: rawptr, _: string) -> string {
		return (^Area)(state).cwd
	}, follow = _follow_line, block = _block, entry = _entry, offers = _find_offers}, t.area, transmute([]u8)head)
	t.area.cwd = strings.clone(real)
	t.document = d.id
	d.bare, d.measure = true, MEASURE
	_start_part(&t.area.page, d, .Intro)
	t.area.page.parts[0].start = 0
	t.at_start = true
	append(&a.talks, t)
	_show_prompt(t, "")
	editor.move(d, rope.length(d.text))
	return t
}

@(private)
_on_close :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	a := (^Agent)(data)
	t := _shown_in(a, d)
	switch {
	case t == nil:
	case t.child != nil: _leave_page(t)
	case: _drop_talk(t)
	}
}

// _drop_talk ends the agent and forgets the conversation. What still runs for
// it finds out that nobody waits any more.
@(private)
_drop_talk :: proc(t: ^Talk) {
	a := t.a
	_drop_children(t, close = true)
	_end_questions(t, "the conversation is closed")
	if t.link != nil {
		if .Close in t.able && t.state == .Ready {
			_ask(t, .Close, "session/close", fmt.tprintf(`{{"sessionId":"%s"}}`, rpc.escape(t.session)))
			t.link.until = time.tick_add(time.tick_now(), process.GRACE_MS * time.Millisecond)
		} else do process.stop(t.link.process)
		t.link.talk = nil
	}
	if t.taking != nil {
		sync.atomic_store(&t.taking.cancelled, true)
		t.taking.talk = nil // it frees the snapshot
	} else {
		_free_snapshot(t.snapshot)
		free(t.snapshot)
	}
	_drop_files(t)
	if t.filing != nil do t.filing.talk = nil // it frees itself
	for other, i in a.talks do if other == t {
		ordered_remove(&a.talks, i)
		break
	}
	_free_talk(t)
	_arm(a)
	_block_reviews(a)
	_show_agents(a)
}

// _free_talk is for a conversation that nothing runs for any more, or a child.
@(private)
_free_talk :: proc(t: ^Talk) {
	_forget_session(t)
	delete(t.settings)
	for chosen in t.chosen do _free_chosen(chosen)
	delete(t.chosen)
	delete(t.asked_for)
	for turn in t.turns do _free_turn(turn)
	delete(t.turns)
	delete(t.tools)
	for text in t.next do delete(text)
	delete(t.next)
	strings.builder_destroy(&t.late)
	delete(t.files)
	delete(t.awaited)
	delete(t.logins)
	_free_plans(t)
	delete(t.plans)
	_delete_all(t.roots)
	delete(t.pages)
	delete(t.before)
	_free_letters(t)
	delete(t.letters)
	delete(t.children)
	delete(t.message)
	delete(t.usage)
	_free_compaction(&t.shortened)
	delete(t.log)
	delete(t.cwd)
	delete(t.path)
	delete(t.command)
	delete(t.name)
	delete(t.agent)
	delete(t.title)
	delete(t.replay.id)
	free(t)
}

@(private)
_free_turn :: proc(turn: ^Turn) {
	for text in ([?]string{turn.prompt, turn.message, turn.root, turn.before, turn.after, turn.problem}) do delete(text)
	_free_attachments(turn.attached)
	_delete_all(turn.uncovered)
	_free_changes(turn.changes)
	for path in turn.saved do delete(path)
	delete(turn.saved)
	delete(turn.taken)
	free(turn)
}

@(private)
_delete_all :: proc(list: []string) {
	for text in list do delete(text)
	delete(list)
}

// _turn returns the one that is not over, or nil.
@(private)
_turn :: proc(t: ^Talk) -> ^Turn {
	if len(t.turns) == 0 do return nil
	last := t.turns[len(t.turns) - 1]
	return last if last.phase != .Over else nil
}

@(private)
_working :: proc(a: ^Agent) -> bool {
	for t in a.talks do if _turn(t) != nil || _running_children(t) > 0 || _running_terminals(t) > 0 do return true
	return false
}

// _on_save starts a turn when the prompt was saved, and remembers what else is
// saved during one: it cannot be told apart from what the agent writes.
@(private)
_on_save :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	a := (^Agent)(data)
	if t := _shown_in(a, d); t != nil {
		if d.path != t.path {
			// It was saved as a file, and is one from now on. Its area is gone.
			_leave_page(t)
			_to_file(d)
			if t.child != nil do return
			_drop_talk(t)
			editor.say(e, "Saved the conversation as %s; the agent has ended", d.path)
			return
		}
		_begin_turn(t)
		return
	}
	if state := _review_of(d); state != nil {
		_note_taken(a, state)
		return
	}
	if d.path == LIST {
		_end_deleted(a, d)
		return
	}
	if !strings.has_prefix(d.path, "/") do return
	_let_go(a, d)
	_on_write(e, a, {d.path})
}

// _let_go is for the page of a command or a question that was saved as a file:
// nothing more is written into it.
@(private)
_let_go :: proc(a: ^Agent, d: ^editor.Document) {
	mine := false
	for term in a.terminals do if term.document == d.id do term.document, mine = 0, true
	for q in a.questions do if q.document == d.id do q.document, mine = 0, true
	if mine do _to_file(d)
}

// _on_write remembers what the person changes from tzt during a turn.
@(private)
_on_write :: proc(_: ^editor.Editor, data: rawptr, paths: []string) {
	a := (^Agent)(data)
	for t in a.talks do if turn := _turn(t); turn != nil {
		for path in paths do if !slice.contains(turn.saved[:], path) do append(&turn.saved, strings.clone(path))
	}
}

@(private)
_on_change :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	a := (^Agent)(data)
	if t := _shown_in(a, d); t != nil {
		_show_page(t, d)
		if _occupied(t) && d.state != t.touched && e.current == d {
			editor.say(e, "%s is still %s: what is typed now is not sent", t.name, "answering" if _turn(t) != nil else "loading")
		}
		return
	}
	if state := _review_of(d); state != nil do _color_review(e, d)
}

@(private)
_on_settle :: proc(e: ^editor.Editor, data: rawptr) {
	a := (^Agent)(data)
	if a.closing != 0 {
		d := editor.document_of_id(e, a.closing)
		a.closing = 0
		if d != nil do editor.close_document(e, d)
	}
	_remind(a)
}

// _arm sets the timer to the nearest deadline.
@(private)
_arm :: proc(a: ^Agent) {
	next: Maybe(time.Tick)
	sooner :: proc(next: ^Maybe(time.Tick), when_: Maybe(time.Tick)) {
		at, ok := when_.?
		if !ok do return
		if nearest, any := next.?; !any || time.tick_diff(at, nearest) > 0 do next^ = at
	}
	for t in a.talks do sooner(&next, t.deadline)
	for link in a.links do sooner(&next, link.until)
	at, ok := next.?
	if !ok {
		editor.cancel_timer(a.e, TIMER)
		return
	}
	left := time.tick_diff(time.tick_now(), at)
	editor.schedule_timer(a.e, TIMER, max(int(left / time.Millisecond), 0) + 1, proc(_: ^editor.Editor, data: rawptr) {
		a := (^Agent)(data)
		late: for {
			for t in a.talks do if at, ok := t.deadline.?; ok && time.tick_diff(time.tick_now(), at) <= 0 {
				_too_late(t)
				continue late
			}
			break
		}
		for link in a.links do if at, ok := link.until.?; ok && time.tick_diff(time.tick_now(), at) <= 0 {
			link.until = nil
			process.stop(link.process)
		}
		_arm(a)
	}, a)
}

@(private)
_expect_within :: proc(t: ^Talk, ms: int) {
	t.deadline = time.tick_add(time.tick_now(), time.Duration(ms) * time.Millisecond)
	_arm(t.a)
}

@(private)
_expect_nothing :: proc(t: ^Talk) {
	t.deadline = nil
	_arm(t.a)
}
