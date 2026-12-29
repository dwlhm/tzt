package agent_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
CHILDREN :: `
def text(words): return {"type": "text", "text": words}
def child(id, parent="s1", **more): of(parent, "subagent_update", sessionId=id, **more)
def said(id, words): of(id, "agent_message_chunk", content=text(words))
busy, done = {"state": "running"}, {"state": "idle", "stopReason": "end_turn"}
def turn(what):
    if what == "two":
        child("c1", title="Look\u202e", description="finds things", capabilities={"cancel": {}}, state=busy)
        child("c2", parent="c1", title="Deeper", state=busy)
        child("s1", parent="c1", title="No"); child("c1", parent="c2", title="Moved"); child("", title="Nameless")
        of("c1", "session_message", messageId="m1", senderSessionId="s1", recipientSessionId="c1", content=[text("do it")])
        of("c1", "session_message_chunk", messageId="m1", content=text(" well"))
        said("c1", "I look\n"); said("c2", "I dig\n"); said("nobody", "lost\n")
        of("c1", "tool_call", toolCallId="1", title="Search", kind="search", status="completed")
        ask("fs/read_text_file", sessionId="c2", path=f"{work}/a.txt")
        ask("fs/read_text_file", sessionId="c2", path="/etc/hosts")
        ask("fs/read_text_file", sessionId="c9", path=f"{work}/a.txt")
        ask("session/request_permission", sessionId="c2", toolCall={"toolCallId": "9", "title": "dig here"}, options=[{"optionId": "y", "name": "Yes", "kind": "allow_once"}])
        child("c2", parent="c1", state={"state": "idle", "stopReason": "error", "error": {"message": "it broke"}})
        child("c1", state=done)
    if what == "after":
        child("c1", state=busy)
        send({"id": m["id"], "result": {"stopReason": "end_turn"}})
        until("go"); said("c1", "still at it\n"); say("c1 tells me something\n")
        while True:
            got = recv(); log(got.get("method"), got.get("params"))
            if got.get("method") == "session/cancel": break
        child("c1", state={"state": "idle", "stopReason": "cancelled"})
        m["id"] = 999
    return "end_turn"
`

@(private = "file")
page :: proc(s: ^Stage, number: int) -> string {
	return words(editor.find_document(&s.e, fmt.tprintf("agent://demo/subagent/%d", number)))
}

@(test)
subagents_have_pages_of_their_own :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-children", CHILDREN)
	defer end(&s)
	testkit.write(t, s.dir, "a.txt", "mine\n")
	say(&s, "two")
	till(&s, "=== demo ===")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.questions) == 1}, "the question")
	testing.expect_value(t, s.e.current.path, "agent://demo") // nothing opens by itself
	testing.expect_value(t, talk(&s).notice, "asks permission, Ctrl-g p")
	text := words(talk(&s))
	has(&s, text, "* subagent 1: Look<U+202E>\n")
	has_not(&s, text, "I look")
	testkit.send(&s, "\x07pG\r")
	over(&s)

	one, two := page(&s, 1), page(&s, 2)
	has(&s, one, "demo: Look<U+202E>\nfinds things\n")
	has(&s, one, "[from demo]\ndo it well\n")
	has(&s, one, "I look\n")
	has(&s, one, "* completed: Search\n")
	has(&s, one, "* subagent 2: Deeper\n") // it belongs to the first
	has(&s, two, "I dig\n")
	has(&s, two, "? question 1: dig here")
	has(&s, two, "[error: it broke]\n")
	has_not(&s, strings.concatenate({text, one, two}, context.temp_allocator), "lost")
	testing.expect_value(t, len(s.features.agent.talks[0].children), 2)
	log := logged(&s)
	has(&s, log, `answer {"content": "mine\n"}`)
	has(&s, log, "outside of the director")
	has(&s, log, "no such session")
	has(&s, log, `answer {"outcome": {"outcome": "selected", "optionId": "y"}}`)

	// Enter on its line leads there, and it takes no prompt.
	testkit.send(&s, "\x1bgg/subagent 1\r\r")
	testing.expect_value(t, s.e.current.path, "agent://demo/subagent/1")
	testing.expect_value(t, s.e.current.notice, "idle")
	testkit.send(&s, ":w\r")
	testing.expect(t, s.e.message.error)
	testkit.send(&s, ":agent-cancel\r")
	has(&s, s.e.message.text, "is not at work")
	// Closed, it is made again with what comes after.
	testkit.send(&s, ":bd\r:agent-subagent 1\r")
	testing.expect_value(t, s.e.current.path, "agent://demo/subagent/1")
	has(&s, words(s.e.current), "What it said before is not kept.\n")
	testkit.send(&s, ":agent-subagent 7\r")
	has(&s, s.e.message.text, "There is no subagent 7 any more")
}

@(test)
subagents_after_the_agent_came_back :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-children-back", strings.concatenate({CHILDREN, `
able = {"loadSession": True} if os.path.exists(f"{here}/load") else {"sessionCapabilities": {"resume": {}}}
before = turn
def turn(what):
    if what == "die": child("c1", title="Look", capabilities={"cancel": {}}, state=busy); sys.exit(1)
    if what == "live": child("c1", state=busy); said("c1", "now\n"); child("c1", state=done)
    return before(what)
def other(method, params):
    child("c1", title="Look", capabilities={"cancel": {}}, state=busy); child("c3", title="Old", state=busy)
    return {}
`}, context.temp_allocator))
	defer end(&s)
	say(&s, "die")
	till(&s, "demo is gone")
	over(&s)
	children :: proc(s: ^Stage) -> int {return len(s.features.agent.talks[0].children)}
	testing.expect_value(t, children(&s), 0)
	// Nothing is told again by session/resume, so all of it holds.
	say(&s, "go")
	till(&s, "goes on with this session")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == "2 subagents at work"}, "both at work")
	testing.expect_value(t, strings.count(words(talk(&s)), ": Look\n"), 2)

	tell(&s, "load")
	say(&s, "die")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(words(talk(s)), "demo is gone") == 2}, "its end")
	over(&s)
	// What session/load tells is how it was. It names who may go on, no more.
	say(&s, "go")
	over(&s)
	testing.expect_value(t, children(&s), 2)
	testing.expect_value(t, strings.count(words(talk(&s)), ": Old\n"), 1)
	testing.expect(t, !s.features.agent.talks[0].children[0].child.can_stop)
	say(&s, "live")
	over(&s)
	testing.expect_value(t, strings.count(words(talk(&s)), ": Look\n"), 3)
	testing.expect_value(t, strings.count(words(talk(&s)), ": Old\n"), 1)
}

@(test)
files_between_turns_need_a_reason :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-reason", `
def child(state): update("subagent_update", sessionId="c1", title="Look", state={"state": state})
def turn(what):
    child("running")
    send({"id": m["id"], "result": {"stopReason": "end_turn"}}); m["id"] = 999
    write("while", "1")
    child("idle")
    write("after", "2")
    until("later")
    write("late", "3")
    child("running")
    until_cancel()
    write("stopped", "4")
    return "end_turn"
`)
	defer end(&s)
	refused :: proc(s: ^Stage, _: string) -> bool {return strings.contains(logged(s), "no turn is running")}
	say(&s, "go")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return testkit.content(s.dir, "after") == "2"}, "what the subagent found")
	testing.expect_value(t, testkit.content(s.dir, "while"), "1")
	has_not(&s, logged(&s), "no turn is running")

	s.features.agent.after_ms = 0
	tell(&s, "later")
	till_true(&s, refused, "a no")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == "1 subagent at work"}, "work again")
	testkit.send(&s, ":agent\r:agent-cancel\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(logged(s), "no turn is running") == 2}, "another no")
	testing.expect_value(t, testkit.content(s.dir, "late"), "<none>")
	testing.expect_value(t, testkit.content(s.dir, "stopped"), "<none>")
}

// The time between turns can run out while a file is at work. An agent without an
// answer would wait for ever.
@(test)
a_file_that_was_let_in_is_answered :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-late", `
def turn(what):
    update("subagent_update", sessionId="c1", title="Look", state={"state": "running"})
    send({"id": m["id"], "result": {"stopReason": "end_turn"}}); m["id"] = 999
    until("on")
    update("subagent_update", sessionId="c1", title="Look", state={"state": "idle"})
    {"write": lambda: write("a", "1"), "read": lambda: read("none"), "hidden": lambda: write(".b", "1")}[what]()
    log("went on", what)
    return "end_turn"
`)
	defer end(&s)
	for c in ([?][2]string{{"write", "answer {}"}, {"read", "there is no such file"}, {"hidden", "no turn is running"}}) {
		s.features.agent.after_ms = 60_000
		say(&s, c[0])
		till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == "1 subagent at work"}, "the end of the turn")
		tell(&s, "on")
		till_true(&s, proc(s: ^Stage, _: string) -> bool {return s.features.agent.talks[0].filing != nil}, "a file at work")
		s.features.agent.after_ms = 0
		till_true(&s, proc(s: ^Stage, what: string) -> bool {return strings.contains(logged(s), what)}, fmt.tprintf("went on %q", c[0]))
		has(&s, logged(&s), c[1])
		till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == ""}, "its end")
		os.remove(fmt.tprintf("%s/on", s.own))
	}
	testing.expect_value(t, testkit.content(s.dir, "a"), "1")
	testing.expect_value(t, testkit.content(s.dir, ".b"), "<none>")
	testing.expect_value(t, len(s.features.agent.questions), 0)
}

@(test)
work_goes_on_between_turns :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-between", CHILDREN)
	defer end(&s)
	say(&s, "two")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.questions) == 1}, "the question")
	testkit.send(&s, "\x07pG\r")
	over(&s)
	testkit.send(&s, "\x1b")
	say(&s, "after")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == "1 subagent at work"}, "a prompt while it works")
	d := talk(&s)
	testkit.send(&s, "Gonext \x1b")
	testing.expect(t, strings.has_suffix(words(d), "next \n"), words(d))
	testkit.send(&s, "atyped")
	tell(&s, "go")
	till(&s, "c1 tells me something\n\n=== you ===\n")
	text := words(d)
	testing.expect(t, strings.has_suffix(text, "next typed\n"), text) // it came in above what is typed
	testing.expect_value(t, rope.length(d.text) - d.view.cursor, 1)
	testkit.send(&s, "\x1bu") // and is not what is taken back
	has(&s, words(d), "c1 tells me something\n")
	has_not(&s, words(d), "typed")
	has(&s, page(&s, 1), "still at it\n")

	testkit.send(&s, ":agent-subagent 1\r:agent-cancel\r")
	testing.expect_value(t, s.e.current.notice, "stopping")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == ""}, "its end")
	has(&s, logged(&s), `session/cancel {"sessionId": "c1"}`)
	has(&s, page(&s, 1), "[stopped]\n")
}
