package agent_tests

import "core:strings"
import "core:testing"
import "core:time"
import "tzt:testkit"

// The order of the fields is neither that of the alphabet nor of required.
@(private = "file")
FORMS :: `
def form(message, properties, required=[], **more):
    return ask("elicitation/create", **{"mode": "form", "message": message, "requestedSchema": {"type": "object", "properties": properties, "required": required}, **more})
def turn(text):
    if text == "choose": form("What to write?\nPlease choose.", {
        "part": {"type": "string", "title": "Which part?", "oneOf": [{"const": "g", "title": "The guide", "description": "for users"}, {"const": "a\"b", "title": "All\u202e"}]},
        "langs": {"type": "array", "title": "Languages", "minItems": 1, "maxItems": 2, "items": {"anyOf": [{"const": "id", "title": "Indonesian"}, {"const": "en", "title": "English"}, {"const": "jv", "title": "Javanese"}]}},
        "deep": {"type": "boolean", "title": "In depth?"},
        "colour": {"type": "string", "enum": ["red", "blue"], "default": "blue"}}, ["deep", "langs", "part"])
    if text == "fill": form("Details", {
        "name": {"type": "string", "minLength": 2, "maxLength": 4},
        "mail": {"type": "string", "format": "email"},
        "day": {"type": "string", "format": "date", "default": "2026-02-30"},
        "count": {"type": "integer", "minimum": 1, "maximum": 9},
        "share": {"type": "number", "default": 0.5},
        "note": {"type": "string"}}, ["name", "count"])
    if text == "other": form("The agent has 2 questions.", {
        "q0": {"type": "string", "title": "What next?", "enum": ["Stop", "Go"]},
        "q0x": {"type": "string", "title": "Other", "description": "Optional free-form answer to: What next?"},
        "q1": {"type": "array", "title": "Which parts?", "items": {"enum": ["One", "Two"]}},
        "q1x": {"type": "string", "title": "Other", "description": "Optional free-form answer to: Which parts?"},
        "q2": {"type": "string", "title": "Other", "description": "Not about: Which parts? at all"}})
    if text == "odd":form("Odd", {"x": {"type": "_new"}, "y": {"type": "string"}}, ["x"])
    if text == "wrong":
        form("w", {}, mode="url", url="https://example.invalid")
        form("w", {}, sessionId="other")
        form("w", {}, requestId=1)
        form("w", {}, requestedSchema=None)
    say("done\n")
    return "cancelled" if cancelled else "end_turn"
`

@(test)
a_form_is_chosen_from :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-form", FORMS)
	defer end(&s)
	say(&s, "choose")
	till(&s, "? question 1: What to write? (Ctrl-g p shows it)")
	has(&s, logged(&s), `"elicitation": {"form": {}, "url": {}}`)
	testing.expect_value(t, talk(&s).notice, "has a question, Ctrl-g p")
	testkit.send(&s, ":agent-answer 1 send\r")
	has(&s, s.e.message.text, "Look at question 1 first")

	testkit.send(&s, "\x07p")
	testing.expect_value(t, s.e.current.path, "agent://demo/question/1")
	has(&s, words(s.e.current), `
What to write?
Please choose.

1. Which part?
   ○ The guide    for users
   ○ All<U+202E>

2. Languages
   1 to 2 of these
   [ ] Indonesian
   [ ] English
   [ ] Javanese

3. In depth?
   ○ Yes
   ○ No

4. colour (optional)
   ○ red
   ● blue

Send the answers
Decline to answer
`)
	// The cursor is at the first choice. Nothing goes while something is missing.
	testkit.send(&s, "jk\rj\r")
	has(&s, words(s.e.current), "   ○ The guide    for users\n   ● All<U+202E>\n")
	testkit.send(&s, "G\x1b")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testkit.send(&s, "\x07p:agent-answer 1 send\r")
	has(&s, s.e.message.text, "Not sent: Languages: choose at least 1")
	has(&s, words(s.e.current), "   ! choose at least 1\n")
	has(&s, words(s.e.current), "   ! it needs an answer\n")
	testing.expect_value(t, len(s.features.agent.questions), 1)

	// It went to what is missing.
	testkit.send(&s, "\rj\rj\r")
	has(&s, words(s.e.current), "   [x] Indonesian\n   [x] English\n   [x] Javanese\n")
	testkit.send(&s, "/^Send\r\r")
	has(&s, s.e.message.text, "Not sent: Languages: choose at most 2")
	testkit.send(&s, "/English\r\r/ No\r\r/ blue\r\r")
	testkit.send(&s, "/^Send\r\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "accept", "content": {"part": "a\"b", "langs": ["id", "jv"], "deep": false}}`)
	testing.expect_value(t, s.e.current.path, "agent://demo")
	has(&s, words(talk(&s)), "? question 1: answered\n  Which part?: All<U+202E>\n  Languages: Indonesian, Javanese\n  In depth?: No\n")
	testkit.send(&s, ":agent-answer 1 send\r")
	has(&s, s.e.message.text, "Question 1 is over")
}

// As agy asks: a field for another answer follows each question.
@(test)
another_answer_belongs_to_its_question :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-other", FORMS)
	defer end(&s)
	say(&s, "other")
	till(&s, "? question 1: ")
	testkit.send(&s, "\x07p")
	has(&s, words(s.e.current), `
1. What next? (optional)
   ○ Stop
   ○ Go
   > Other: ...

2. Which parts? (optional)
   Any number of these
   [ ] One
   [ ] Two
   > Other: ...

3. Other (optional)
   Not about: Which parts? at all
   > ...

Send`)
	testkit.send(&s, "j\r/Two\r\rj\rboth\r")
	has(&s, words(s.e.current), "   [x] Two\n   > Other: both\n")
	testkit.send(&s, "/^Send\r\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "accept", "content": {"q0": "Go", "q1": ["Two"], "q1x": "both"}}`)
}

@(test)
a_form_is_filled_in:: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-fill", FORMS)
	defer end(&s)
	say(&s, "fill")
	till(&s, "? question 1: ")
	testkit.send(&s, "\x07p")
	text := words(s.e.current)
	has(&s, text, "1. name\n   2 to 4 characters\n   > ...\n")
	has(&s, text, "4. count\n   1 to 9, a whole number\n   > ...\n")
	has(&s, text, "5. share (optional)\n   A number\n   > 0.5\n")
	fill :: proc(s: ^Stage, field, text: string) {
		testkit.send(s, strings.concatenate({":agent-answer 1 ", field, "\r\x15", text, "\r"}, context.temp_allocator))
	}
	Case :: struct {
		field, text, problem: string,
	}
	for c in ([]Case {
		{"1", "a", "it needs at least 2 characters"},
		{"1", "abcde", "it may have at most 4 characters"},
		{"2", "nobody", "it is no email"},
		{"3", "2026-02-30", "it is no date"},
		{"4", "2.5", "it is no whole number"},
		{"4", "0", "it must be at least 1"},
		{"4", "10", "it may be at most 9"},
		{"5", "nan", "it is no number"},
		{"5", "much", "it is no number"},
	}) {
		fill(&s, c.field, c.text)
		has(&s, words(s.e.current), strings.concatenate({"   ! ", c.problem, "\n   > ", c.text, "\n"}, context.temp_allocator))
	}
	testkit.send(&s, ":agent-answer 1 send\r")
	testing.expect_value(t, len(s.features.agent.questions), 1)
	for bad in ([]string{"9", "x", "0", "6.1.1x"}) do testkit.send(&s, strings.concatenate({":agent-answer 1 ", bad, "\r\x1b"}, context.temp_allocator))
	testkit.send(&s, "\x07p")
	fill(&s, "1", `漢"\`)
	fill(&s, "2", "a@b.c")
	fill(&s, "3", "2026-02-28")
	fill(&s, "4", "7")
	fill(&s, "5", "")
	has_not(&s, words(s.e.current), "   ! ")
	testkit.send(&s, ":agent-answer 1 send\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "accept", "content": {"name": "漢\"\\", "mail": "a@b.c", "day": "2026-02-28", "count": 7}}`)
}

@(test)
a_form_for_a_request_that_is_over :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-late-form", `
real = send
def send(m):
    if m.get("result", {}).get("sessionId"):
        for name in ("e1", "e2"): real({"id": name, "method": "elicitation/create", "params": {"requestId": m["id"], "mode": "form", "message": "Key", "requestedSchema": {"type": "object", "properties": {"k": {"type": "string", "default": "a\nb"}}}}})
        until("go")
    real(m)
`)
	defer end(&s)
	SOON :: 300
	wait :: proc(s: ^Stage) {
		testkit.wait_until(&s.k, proc(_: ^testkit.Kit) -> bool {return false}, 2 * SOON * time.Millisecond)
	}
	testkit.send(&s, ":agent\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.questions) == 2}, "both forms")
	s.features.agent.start_ms = SOON
	testkit.send(&s, "\x07p")
	has(&s, words(s.e.current), "   > a b\n") // one line, as Enter goes by lines
	testkit.send(&s, "G\r")
	wait(&s) // the other one still holds it up
	testing.expect_value(t, len(s.features.agent.questions), 1)
	tell(&s, "go")
	till_ready(&s)
	testkit.send(&s, "\x07pG\r")
	testing.expect_value(t, len(s.features.agent.questions), 0)
	wait(&s) // nothing is awaited any more
	has_not(&s, words(talk(&s)), "is gone")
	testing.expect_value(t, len(s.features.agent.links), 1)
	testing.expect_value(t, strings.count(logged(&s), "initialize"), 1)
}

@(test)
a_form_is_left_without_answers :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-decline", FORMS)
	defer end(&s)
	say(&s, "odd")
	till(&s, "? question 1: ")
	testkit.send(&s, "\x07p:agent-answer 1 send\r")
	has(&s, s.e.message.text, "Not sent: x: tzt cannot answer this")
	testkit.send(&s, "/^Decline\r\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "decline"}`)

	say(&s, "wrong")
	over(&s)
	testing.expect_value(t, strings.count(logged(&s), `answer {"code": -32602`), 4)

	// Stopping while a line is being filled in.
	say(&s, "fill")
	till(&s, "? question 2: ")
	testkit.send(&s, "\x07p:agent-cancel\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "cancel"}`)
	has(&s, words(s.e.current), "This question is over: the turn was stopped. Nothing was sent.")
	testkit.send(&s, "gg/   >\r\r")
	has(&s, s.e.message.text, "Question 2 is over")
}
