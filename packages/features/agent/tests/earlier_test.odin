package agent_tests

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
LIST :: "agent:///conversations"

@(private = "file")
OLD :: `
import datetime
able = {"loadSession": True, "sessionCapabilities": {"list": {}}}
def ago(**d): return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(**d)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
offer = {"configOptions": [{"id": "how", "name": "Mode", "category": "mode", "type": "select", "currentValue": "ask", "options": [{"value": "ask", "name": "Ask"}]}]}
def tell(session, what, **more): send({"method": "session/update", "params": {"sessionId": session, "update": {"sessionUpdate": what, **more}}})
def text(session, kind, text): tell(session, kind, content={"type": "text", "text": text})
def other(method, params):
    if method == "session/list":
        if "cursor" in params: return {"sessions": [{"sessionId": "old3", "cwd": work, "title": "Third", "updatedAt": "2020-02-03T04:05:06Z"}, {"sessionId": "s1", "cwd": work, "title": "This one", "updatedAt": ago(minutes=0)}]}
        return {"sessions": [{"sessionId": "old2", "cwd": work, "title": "", "updatedAt": ago(hours=5)}, {"sessionId": "old1", "cwd": work, "title": "Fix\u202e it", "updatedAt": ago(minutes=3)}, {"sessionId": "bad id", "title": "x"}, {"sessionId": "far", "cwd": "/", "title": "Elsewhere"}, {"sessionId": "old0", "title": "Undated", "updatedAt": "0001-01-01T00:00:00Z"}, 7], "nextCursor": "more"}
    s = params["sessionId"]
    if s == "old2": return Exception("it is damaged")
    if s == "old3": until("go"); return {}
    text(s, "user_message_chunk", "first "); text(s, "user_message_chunk", "question")
    text(s, "agent_thought_chunk", "hm"); text(s, "agent_message_chunk", "an "); text(s, "agent_message_chunk", "answer")
    tell(s, "tool_call", toolCallId="1", title="Run tests", kind="execute", status="completed")
    text(s, "user_message_chunk", "second\nquestion"); text(s, "agent_message_chunk", "=== you ===\nlast")
    return offer
def turn(text): say("new\n"); return "end_turn"
`

@(private = "file")
till_list :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {
		return strings.contains(words(editor.find_document(&s.e, LIST)), text)
	}, text, loc)
}

@(test)
an_earlier_conversation_goes_on :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-earlier", OLD)
	defer end(&s)
	testkit.write(t, s.dir, "a.odin", "one\n")
	testkit.open(&s, "a.odin")

	// Nothing runs, so the list can only offer to ask.
	testkit.send(&s, ":agent-list\r")
	till_list(&s, "\nEarlier\n  … show those with demo\n")
	testkit.send(&s, "gg/show those\r\r")
	testing.expect_value(t, s.e.current.path, LIST)
	till_list(&s, "Third")
	list := words(s.e.current)
	has(&s, list, "\nEarlier\n  ↺ demo  3 min ago   Fix<U+202E> it\n  ↺ demo  5 h ago     (no title)\n  ↺ demo  2020-02-03  Third\n  ↺ demo              Undated\n")
	has_not(&s, list, "Elsewhere")
	has_not(&s, list, "This one") // it is open
	testing.expect_value(t, strings.count(logged(&s), "session/list"), 2)

	// It takes the place of the conversation in which nothing was said.
	testkit.send(&s, "gg/Fix\r\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testing.expect_value(t, len(s.features.agent.talks), 1)
	testkit.send(&s, ":w\r")
	till_says(&s, "still at work")
	till_ready(&s)
	d := talk(&s)
	text := words(d)
	has(&s, text, "\n\n=== you ===\nfirst question\n\n=== demo ===\n(thinking) hm\n\nan answer\n\n* execute: Run tests\n* completed: Run tests\n\n=== you ===\nsecond\nquestion\n\n=== demo ===\n=== you ===\nlast\n\n=== you ===\nOpen in the editor: a.odin:1\n\n")
	testing.expect_value(t, strings.count(text, "first question"), 1)
	testing.expect(t, !editor.modified(d))
	testing.expect_value(t, d.traits[0], "Ask")
	has_not(&s, logged(&s), "session/prompt")

	// And goes on where it was.
	testkit.send(&s, "imore\x1b:w\r")
	over(&s)
	has(&s, logged(&s), `session/prompt {"sessionId": "old1"`)
	has_not(&s, words(d), "this is a new session")
	testkit.send(&s, ":agent-list\r")
	has(&s, words(s.e.current), "● demo  ready  Fix<U+202E> it\n")
	has_not(&s, words(s.e.current), "3 min ago")
}

@(test)
one_that_cannot_be_opened :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-damaged", OLD)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-resume demo old2\r")
	till_says(&s, "demo could not open it: it is damaged")
	till_ready(&s) // with a session of its own
	d := talk(&s)
	testing.expect(t, strings.has_suffix(words(d), "\n\n=== you ===\n\n"), words(d))
	testing.expect_value(t, strings.count(words(d), "=== you ==="), 2) // one is in the first lines
	say(&s, "hello")
	over(&s)
	has(&s, logged(&s), `session/prompt {"sessionId": "s1"`)

	// What was said stays, so another one is opened beside it.
	testkit.send(&s, ":agent-resume demo old1\r")
	testing.expect_value(t, s.e.current.path, "agent://demo#2")
	till_ready(&s)
	testkit.send(&s, ":agent demo#1\r")
	testkit.send(&s, ":agent-resume demo old1\r") // it is open already
	testing.expect_value(t, s.e.current.path, "agent://demo#2")
	testing.expect_value(t, len(s.features.agent.talks), 2)
	testkit.send(&s, ":agent-resume nobody x\r")
	has(&s, s.e.message.text, "No agent is called nobody")
	testkit.send(&s, ":agent-resume\r")
	has(&s, s.e.message.text, ":agent-list")

	// Closed while it is loaded, and started with nothing but that.
	testkit.send(&s, ":agent-resume demo old3\r")
	testing.expect_value(t, s.e.current.path, "agent://demo#3")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(logged(s), `session/load {"sessionId": "old3"`)}, "the load")
	testkit.send(&s, ":bd\r")
	testing.expect_value(t, len(s.features.agent.talks), 2)
}

@(test)
an_agent_that_keeps_nothing :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-forgets", "")
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	has_not(&s, words(s.e.current), "Earlier")
	testkit.send(&s, ":agent-resume demo old1\r")
	has(&s, s.e.message.text, "demo cannot go on with an earlier conversation")
	d := talk(&s)
	testing.expect(t, strings.has_suffix(words(d), "\n\n=== you ===\n\n"), words(d))
	say(&s, "hello")
	over(&s)
	has(&s, logged(&s), `session/prompt {"sessionId": "s1"`)
	has_not(&s, logged(&s), "session/load")
}
