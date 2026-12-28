package agent_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
LIST :: "agent:///conversations"

@(private = "file")
till_list :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {
		return strings.contains(words(editor.find_document(&s.e, LIST)), text)
	}, text, loc)
}

@(private = "file")
footer :: proc(s: ^Stage) -> string {
	return testkit.row(&s.k, s.e.display.rows - 2)
}

@(test)
several_conversations :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-many", `
def turn(text):
    if "name" in text: update("session_info_update", title="Better\u202e name")
    if "wait" in text: say("on it\n"); until("go")
    if "ask" in text: permit({"toolCallId": "1", "title": "it"}, "allow_once")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.odin", "one\ntwo\n")
	testkit.open(&s, "a.odin")
	a := s.e.current
	has_not(&s, footer(&s), "demo")

	// With one there is nothing to choose, and its own notice says how it is.
	testkit.send(&s, ":agent\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	till_ready(&s)
	has_not(&s, footer(&s), "demo ready")
	editor.show(&s.e, a)
	has(&s, footer(&s), "🤖 demo ready")
	testkit.send(&s, ":set emoji off\r")
	has(&s, footer(&s), "  demo ready")
	testkit.send(&s, ":set emoji on\r")
	testkit.send(&s, ":agent\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testkit.send(&s, "iplease wait\x1b:w\r")
	till(&s, "on it")
	editor.show(&s.e, a)
	has(&s, footer(&s), "demo answering")

	// Another one works beside it.
	testkit.send(&s, "j:agent-new\r")
	testing.expect_value(t, s.e.current.path, "agent://demo#2")
	till_ready(&s)
	has(&s, words(s.e.current), "a.odin:2\n")
	has(&s, footer(&s), "2 agents, 1 answering")

	// The list says what is what, and keeps up.
	editor.show(&s.e, a)
	testkit.send(&s, "\x07g")
	testing.expect_value(t, s.e.current.path, LIST)
	list := words(s.e.current)
	has(&s, list, "\nActive\n  ● demo    answering  please wait\n  ● demo#2  ready\n\nNew\n  + demo\n")
	at := s.e.current.view.cursor
	testing.expect_value(t, rope.line_of(s.e.current.text, at), 4) // the last used
	tell(&s, "go")
	till_list(&s, "● demo    ready  please wait\n")
	testing.expect_value(t, rope.line_of(s.e.current.text, s.e.current.view.cursor), 4)

	// Enter goes there, names the file, and the list is gone.
	testkit.send(&s, "gg/demo \r\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testing.expect(t, editor.find_document(&s.e, LIST) == nil)
	has(&s, words(s.e.current), "Open in the editor: a.odin:2\n")
	testkit.send(&s, ":agent demo#2\r")
	testing.expect_value(t, s.e.current.path, "agent://demo#2")
	testkit.send(&s, ":agent demo#1\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testkit.send(&s, ":agent demo#3\r")
	has(&s, s.e.message.text, "There is no conversation demo#3")
	testkit.send(&s, ":agent demo#2\r")
	editor.show(&s.e, a)
	testkit.send(&s, ":agent demo\r") // the bare name is the last used
	testing.expect_value(t, s.e.current.path, "agent://demo#2")

	// One that asks stands out, everywhere.
	testkit.send(&s, "Goname and ask\x1b:w\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.questions) == 1}, "the question")
	editor.show(&s.e, a)
	has(&s, footer(&s), "2 agents, 1 asking")
	testing.expect(t, s.e.activity.urgent)
	testkit.send(&s, ":agent-list\r")
	till_list(&s, "● demo#2  asks permission  Better<U+202E> name\n")
}

@(test)
a_deleted_line_ends_its_conversation :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-end", `
def turn(text): say("on it\n"); until("go"); return "end_turn"
`)
	defer end(&s)
	testkit.send(&s, ":agent\r:agent-new\r:agent-new\r")
	testing.expect_value(t, len(s.features.agent.talks), 3)
	till_ready(&s)

	// What is no deletion is refused, and so is leaving with one that waits.
	testkit.send(&s, ":agent-list\r")
	testkit.send(&s, "/#2\rAx\x1b:w\r")
	till_says(&s, "Only whole lines can be deleted")
	testkit.send(&s, "u/#2\rdd")
	testkit.send(&s, "/demo \r\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testing.expect_value(t, len(s.features.agent.talks), 3)
	testkit.send(&s, ":agent-list\r")
	has_not(&s, words(s.e.current), "#2")
	testkit.send(&s, ":w\r")
	till_says(&s, "Ended 1 conversation")
	testing.expect(t, editor.find_document(&s.e, "agent://demo#2") == nil)
	testing.expect_value(t, len(s.features.agent.talks), 2)
	testing.expect(t, !editor.modified(s.e.current))
	has(&s, words(s.e.current), "demo#3")

	// The number is free again.
	testkit.send(&s, ":agent-new demo\r")
	testing.expect_value(t, s.e.current.path, "agent://demo#2")

	// One at work ends only after a yes.
	testkit.send(&s, "igo\x1b:w\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {
		return strings.contains(words(editor.find_document(&s.e, "agent://demo#2")), "on it")
	}, "the answer")
	testkit.send(&s, ":agent-list\r")
	testkit.send(&s, "/#2\rdd:w\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return s.e.consent.active}, "the question")
	testkit.send(&s, "n")
	testing.expect_value(t, len(s.features.agent.talks), 3)
	testkit.send(&s, ":w\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return s.e.consent.active}, "the question")
	testkit.send(&s, "y")
	till_says(&s, "Ended 1 conversation")
	testing.expect_value(t, len(s.features.agent.talks), 2)

	// It was idle when its line went, and is not any more.
	testkit.send(&s, "/#3\rdd")
	d := editor.find_document(&s.e, "agent://demo#3")
	editor.mark_modified(d)
	testkit.send(&s, ":w\r")
	till_says(&s, "demo#3 goes on: its prompt was not sent")
	has(&s, words(s.e.current), "demo#3")
	testing.expect_value(t, len(s.features.agent.talks), 2)
}

@(test)
the_list_starts_where_nothing_is :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-pick", "")
	defer end(&s)
	editor.run(&s.e, "agent-config", fmt.tprintf("other python3 %s/fake.py", s.own))
	testkit.send(&s, ":agent\r")
	testing.expect_value(t, s.e.current.path, LIST)
	has(&s, words(s.e.current), "Esc leaves.\n\nNew\n  + demo\n  + other\n")
	testkit.send(&s, "j\r")
	testing.expect_value(t, s.e.current.path, "agent://other")
	till_ready(&s)
	testkit.send(&s, ":agent-new\r")
	testing.expect_value(t, s.e.current.path, "agent://other#2")
	testkit.send(&s, ":agent-new nobody\r")
	has(&s, s.e.message.text, "No agent is called nobody")
}
