package agent_tests

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:editor"
import "tzt:features/all"
import "tzt:process"
import "tzt:rope"
import "tzt:testkit"

@(test)
a_conversation :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-talk", `
def turn(text):
    say("hm", "agent_thought_chunk")
    say("Hello "); say("there\nsee src/a.odin:3")
    update("plan", entries=[{"content": "look", "status": "completed"}, {"content": "do", "status": "pending"}])
    update("tool_call", toolCallId="1", title="Run tests", kind="execute", status="pending", locations=[{"path": work + "/x.txt", "line": 2}])
    update("tool_call_update", toolCallId="1", status="completed", content=[{"type": "content", "content": {"type": "text", "text": "all\u202e good\x1b[31m"}}, {"type": "diff", "path": "/d.txt", "oldText": "a\nb\n", "newText": "a\nc\n"}])
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "x.txt", "one\ntwo\nthree\n")
	testkit.send(&s, ":agent\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testkit.send(&s, ":w\r")
	till_says(&s, "nothing to send")
	till_ready(&s)
	has(&s, logged(&s), "session/new") // it is there, and was told nothing
	has_not(&s, logged(&s), "session/prompt")
	say(&s, "first question")
	over(&s)
	text := words(talk(&s))
	has(&s, text, "=== you ===\n\nfirst question\n\n=== demo ===\n(thinking) hm\n\nHello there\nsee src/a.odin:3\n\nplan:\n  [x] look\n  [ ] do\n")
	has(&s, text, "* execute: Run tests\n")
	has(&s, text, "x.txt:2\n* completed: Run tests\n  all<U+202E> good<U+001B>[31m\n  /d.txt:1\n  @@ -1,2 +1,2 @@\n   a\n  -b\n  +c\n")
	testing.expect(t, strings.has_suffix(text, "\n=== you ===\n\n"))
	log := logged(&s)
	has(&s, log, `"clientCapabilities": {"fs": {"readTextFile": true, "writeTextFile": true}, "terminal": true, "auth": {"terminal": true}, "elicitation": {"form": {}, "url": {}}, "plan": {}, "session": {"configOptions": {"boolean": {}}, "notices": {}, "compaction": {}}, "subagents": {}}`)
	has(&s, log, fmt.tprintf(`session/new {{"cwd": "%s", "mcpServers": []}}`, s.dir))
	has(&s, log, `"prompt": [{"type": "text", "text": "first question"}]`)

	// Only what is below the last marker goes out.
	say(&s, "second \"one\"\\")
	till(&s, "second")
	over(&s)
	has(&s, logged(&s), `"text": "second \"one\"\\"`)
	testing.expect_value(t, strings.count(logged(&s), "initialize"), 1)
	// An agent that waits costs nothing.
	testkit.wait_until(&s, proc(k: ^testkit.Kit) -> bool {return editor.timeout_ms(&k.e) == -1})
	testing.expect_value(t, editor.timeout_ms(&s.e), -1)

	testkit.send(&s, "gg/x.txt\r\r")
	testkit.wait_until(&s, proc(k: ^testkit.Kit) -> bool {return strings.has_suffix(k.e.current.path, "x.txt")})
	testing.expect_value(t, rope.line_of(s.e.current.text, s.e.current.view.cursor), 1)
}

@(test)
nothing_is_sent_by_accident :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-accident", "")
	defer end(&s)
	testkit.write(t, s.dir, "a.txt", "a\n")
	testkit.open(&s, "a.txt")
	testkit.press(&s, "ihey \x1b")
	testkit.send(&s, ":agent\rGoask\x1b")
	before := words(talk(&s))
	testkit.send(&s, "ggdd")
	has(&s, s.e.message.text, "read-only")
	testing.expect_value(t, words(talk(&s)), before)
	testkit.send(&s, ":w\r")
	testkit.wait_until(&s, proc(k: ^testkit.Kit) -> bool {return k.e.consent.active})
	testing.expect(t, s.e.consent.active, "a file with unsaved changes is named")
	testing.expect_value(t, logged(&s), "<none>")
	testkit.send(&s, "n")
	testing.expect_value(t, logged(&s), "<none>")
	testkit.send(&s, ":w\r")
	testkit.wait_until(&s, proc(k: ^testkit.Kit) -> bool {return k.e.consent.active})
	testkit.send(&s, "y")
	over(&s)
	has(&s, logged(&s), `"text": "Open in the editor: a.txt:1\n\n\nask"`)

	// What was sent is history: it stays, and undo does not bring it back.
	sent := words(talk(&s))
	testkit.send(&s, "uuggdG")
	testing.expect_value(t, words(talk(&s)), sent)
	testkit.send(&s, ":w\r")
	till_says(&s, "nothing to send")
	testing.expect_value(t, strings.count(logged(&s), "session/prompt"), 1)
}

@(test)
sending_takes_the_cursor_along :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-sent", `
def turn(text):
    say("one\n"); until("go"); say("two\n")
    return "end_turn"
`)
	defer end(&s)
	at_end :: proc(d: ^editor.Document) -> bool {
		return rope.line_of(d.text, d.view.cursor) >= rope.line_count(d.text) - 2
	}
	testkit.send(&s, ":agent\rGofirst\rsecond\r\x1bkk:w\r") // not at the end
	till(&s, "one\n")
	d := talk(&s)
	testing.expect(t, at_end(d))
	tell(&s, "go")
	over(&s)
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\n\n"))
	testing.expect(t, at_end(d), "the cursor is not at the new prompt")
}

@(test)
i_goes_to_the_prompt :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-entry", `
def turn(text):
    say("one\n"); until("go")
    return "end_turn"
`)
	defer end(&s)
	say(&s, "first")
	till(&s, "one\n")
	d := talk(&s)
	testkit.send(&s, "ggi")
	testing.expect_value(t, d.view.cursor, 0) // there is no prompt now
	testing.expect(t, s.e.mode != editor.INSERT)
	tell(&s, "go")
	over(&s)
	testkit.send(&s, "ggisecond")
	testing.expect_value(t, s.e.mode, editor.INSERT)
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nsecond\n"), words(d))
	testkit.send(&s, "\x1b0ithe \x1b") // in the prompt it is as anywhere
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nthe second\n"), words(d))
	before := words(d)
	testkit.send(&s, "gg0aX\x1bggdG")
	testing.expect_value(t, words(d), before)
}

// The dot types a prompt again. In a question that is refused, and what is left
// of it, with its Enter, must not answer.
@(test)
a_dot_answers_no_question :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-dot", `
def turn(text):
    got = permit({"toolCallId": "1", "title": "rm -rf build"}, "allow_once", "reject_once")
    say(json.dumps(got["outcome"]) + "\n")
    return "end_turn"
`)
	defer end(&s)
	say(&s, "please clean\rall of it")
	till(&s, "? question 1: ")
	testkit.send(&s, "\x07p")
	till_shown(&s, "agent://demo/question/1")
	testkit.send(&s, "Gk.")
	testing.expect_value(t, s.e.current.path, "agent://demo/question/1")
	testing.expect_value(t, len(s.features.agent.questions), 1)
	testkit.send(&s, "j\r") // the person does: no
	over(&s)
	has(&s, words(talk(&s)), "reject_once")
	has_not(&s, words(talk(&s)), "allow_once")
}

// Who started to type before the prompt was gone goes on in the next one.
@(test)
typing_goes_on_in_the_next_prompt :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-typing", `
def turn(text):
    say("one\n"); until("go")
    return "end_turn"
`)
	defer end(&s)
	testkit.send(&s, ":agent\rGoask\x1b:w\ri")
	till(&s, "one\n")
	testing.expect_value(t, s.e.mode, editor.INSERT)
	testkit.send(&s, "x")
	has(&s, s.e.message.text, "read-only")
	tell(&s, "go")
	over(&s)
	testkit.send(&s, "next")
	d := talk(&s)
	testing.expect_value(t, strings.trim_space(words(d)[d.draft:]), "next")
}

@(test)
the_file_the_person_came_from_is_named :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-here", `
def turn(text):
    if "wait" in text: say("on it\n"); until("go")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.odin", "one\ntwo\nthree\n")
	testkit.write(t, s.dir, "b.odin", "one\n")
	testkit.open(&s, "a.odin")
	a := s.e.current
	testkit.send(&s, "j:agent demo\r")
	d := talk(&s)
	testing.expect_value(t, s.e.current, d)
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nOpen in the editor: a.odin:2\n\n\n"), words(d))
	testing.expect(t, !editor.modified(d), "nobody would miss it")
	testkit.send(&s, ":w\r") // it says nothing by itself
	till_says(&s, "nothing to send")

	// There is one, and it follows. What was typed stays.
	editor.show(&s.e, a)
	testkit.send(&s, "G:agent\r")
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nOpen in the editor: a.odin:3\n\n\n"), words(d))
	testkit.send(&s, "iwait\x1b")
	editor.open(&s.e, "b.odin")
	till_shown(&s, fmt.tprintf("%s/b.odin", s.dir))
	b := s.e.current
	testkit.send(&s, ":agent\r")
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nOpen in the editor: b.odin:1\n\nwait\n"), words(d))
	testing.expect(t, editor.modified(d))
	testkit.send(&s, ":agent\r") // from the conversation itself nothing changes
	testkit.send(&s, ":w\r")
	till(&s, "on it")
	has(&s, logged(&s), `Open in the editor: b.odin:1\n\nwait`)

	// During a turn it is for the next prompt.
	editor.show(&s.e, a)
	testkit.send(&s, "gg:agent\r")
	has_not(&s, words(d), "a.odin:1")
	tell(&s, "go")
	over(&s)
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nOpen in the editor: a.odin:1\n\n\n"), words(d))
	testing.expect(t, !editor.modified(d))

	// Deleted, it stays away for that file, in this prompt.
	testkit.send(&s, "?Open in\rddihello\x1b")
	editor.show(&s.e, a)
	testkit.send(&s, "G:agent\r")
	has_not(&s, words(d), "a.odin:")
	editor.show(&s.e, b)
	testkit.send(&s, ":agent\r")
	has(&s, words(d), "\nOpen in the editor: b.odin:1\n\n")
	testkit.send(&s, ":w\r")
	over(&s)
	testkit.send(&s, fmt.tprintf(":e %s\r", s.dir)) // a directory is not a file
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return s.e.current != talk(s)}, "the directory")
	testkit.send(&s, ":agent\r")
	testing.expect(t, s.e.current == d)
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\n\n"), words(d))
}

@(test)
the_cursor_is_the_persons :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-cursor", `
def turn(text):
    say("one\n"); until("go"); say("two\n"); until("more"); say("three\n"); until("end")
    return "end_turn"
`)
	defer end(&s)
	say(&s, "go")
	till(&s, "one\n")
	d := talk(&s)
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), rope.line_count(d.text) - 2) // at the end: it follows
	testkit.send(&s, "gg")
	tell(&s, "go")
	till(&s, "two\n")
	testing.expect_value(t, d.view.cursor, 0)
	testkit.send(&s, "gg0lGotyped\x1b") // there is nowhere to type now
	has_not(&s, words(d), "typed")
	testkit.send(&s, "ggj")
	at := d.view.cursor
	tell(&s, "more")
	till(&s, "three\n")
	testing.expect_value(t, d.view.cursor, at)
	testkit.send(&s, ":w\r")
	till_says(&s, "read-only while it is written")
	tell(&s, "end")
	over(&s)
	testing.expect_value(t, strings.count(logged(&s), "session/prompt"), 1)
}

@(test)
a_turn_can_be_stopped :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-cancel", `
def turn(text):
    say("working\n")
    if text == "deaf": time.sleep(100)
    until_cancel()
    return "cancelled"
`)
	defer end(&s)
	testkit.send(&s, ":agent-cancel\r")
	testing.expect(t, s.e.message.error)
	say(&s, "kind")
	till(&s, "working")
	testkit.send(&s, ":agent-cancel\r")
	over(&s)
	has(&s, words(talk(&s)), "working\n\n[stopped]\n")
	has(&s, logged(&s), `session/cancel {"sessionId": "s1"}`)

	s.features.agent.cancel_ms = 50
	say(&s, "deaf")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(words(talk(s)), "working") == 2}, "working")
	testkit.send(&s, ":agent-cancel\r")
	till(&s, "it did not stop, so it was ended")
	over(&s)
	// The next one starts another program, which knows nothing.
	say(&s, "kind")
	till(&s, "[this is a new session: demo does not know what is said above]")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(words(talk(s)), "working") == 3}, "working")
	testkit.send(&s, ":agent-cancel\r")
	over(&s)
	testing.expect(t, !editor.modified(talk(&s)), "there is nothing to lose")
}

@(test)
files_are_left_alone_once_the_turn_is_stopped :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-stop-files", `
def turn(text):
    def request(id, method, **more): send({"id": id, "method": method, "params": {"sessionId": "s1", **more}})
    request("ask", "fs/write_text_file", path=f"{work}/.envrc", content="x")
    for i in range(20):
        request(f"w{i}", "fs/write_text_file", path=f"{work}/f{i}", content="x")
        request(f"r{i}", "fs/read_text_file", path=f"{work}/a.txt")
    open, stopped = 41, False
    while open or not stopped:
        m = recv()
        if m.get("method") == "session/cancel":
            stopped = True
            request("late", "fs/write_text_file", path=f"{work}/late", content="x"); open += 1
        else: log(f"<{m['id']}>", None); open -= 1
    return "cancelled"
`)
	defer end(&s)
	written :: proc(s: ^Stage) -> (count: int) {
		for i in 0 ..< 20 do if testkit.content(s.dir, fmt.tprintf("f%d", i)) == "x" do count += 1
		return
	}
	testkit.write(t, s.dir, "a.txt", "a\n")
	say(&s, "go")
	till(&s, "f2:1")
	// A question is open and a file is being read right now.
	till_true(&s, proc(s: ^Stage, _: string) -> bool {
		filing := s.features.agent.talks[0].filing
		return filing != nil && !filing.write
	}, "a read")
	testing.expect_value(t, len(s.features.agent.questions), 1)
	testkit.send(&s, ":agent-cancel\r")
	stopped := written(&s)
	over(&s)
	testing.expect(t, stopped < 19, "the turn was stopped too late to tell")
	testing.expect(t, written(&s) <= stopped + 1, "files were written after the cancel") // one was at work
	testing.expect_value(t, testkit.content(s.dir, "late"), "<none>")
	testing.expect_value(t, testkit.content(s.dir, ".envrc"), "<none>")
	testing.expect_value(t, len(s.features.agent.questions), 0)
	has_not(&s, words(talk(&s)), "it did not stop")
	log := logged(&s)
	testing.expect_value(t, strings.count(log, "<ask>"), 1)
	testing.expect_value(t, strings.count(log, "<late>"), 1)
	for i in 0 ..< 20 do for kind in ([?]string{"w", "r"}) {
		testing.expect_value(t, strings.count(log, fmt.tprintf("<%s%d>", kind, i)), 1)
	}
}

@(test)
a_login_does_not_give_an_agent_more_time :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-late-login", `
methods = [{"id": "web", "name": "Browser"}]
def turn(text):
    say("working\n")
    login = recv(); recv()
    send({"id": login["id"], "result": {}})
    time.sleep(100)
`)
	defer end(&s)
	s.features.agent.cancel_ms = 1000
	say(&s, "go")
	till(&s, "working")
	testkit.send(&s, ":agent-login\r:agent-cancel\r")
	till_says(&s, "has logged in")
	till(&s, "it did not stop, so it was ended")
	over(&s)
}

@(test)
an_agent_that_does_not_listen_gets_no_more :: proc(t: ^testing.T) {
	MANY :: 1100
	s: Stage
	begin(t, &s, "agent-deaf", `
def turn(text):
    for i in range(6): send({"id": i, "method": "fs/read_text_file", "params": {"sessionId": "s1", "path": f"{work}/large"}})
    for i in range(1100): send({"id": i + 6, "method": "fs/read_text_file", "params": {"sessionId": "s1", "path": f"{work}/small"}})
    say("asked\n"); until("go")
    got = [recv() for i in range(1106)]
    say(f"{len(set(m['id'] for m in got))} answers, {sum(len(m['result']['content']) == 5 << 20 for m in got if 'result' in m)} large, ")
    say("some refused\n" if any("too many files" in m.get("error", {}).get("message", "") for m in got) else "none refused\n")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "small", "s\n")
	testkit.write(t, s.dir, "large", strings.repeat("x", 5 << 20, context.temp_allocator))
	say(&s, "go")
	till(&s, "asked")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return s.e.jobs.running <= 1}, "nothing more is read") // the agent
	testing.expect(t, len(s.features.agent.talks[0].files) <= 1000)
	link := s.features.agent.links[0]
	testing.expectf(t, process.unsent(link.process) < 14 << 20, "%d bytes wait", process.unsent(link.process))
	tell(&s, "go")
	till(&s, "1106 answers, 6 large, some refused\n")
	over(&s)
}

@(test)
an_agent_that_fails :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-fails", `
def turn(text):
    if text == "die": sys.stderr.write("no quota\n"); sys.exit(3)
    if text == "garble": print("what?"); print("[1"); print("3"); print("4x"); print("5x"); print("6x"); sys.stdout.flush(); return "max_tokens"
    if text == "huge": say("x" * 17000000)
    if text == "error": return Exception("rate limit\nreached")
    return "end_turn"
`)
	defer end(&s)
	say(&s, "die")
	till(&s, "[demo is gone: it ended with exit code 3\nno quota]")
	over(&s)
	say(&s, "garble")
	till(&s, "[stopped: max_tokens]")
	over(&s)
	has(&s, words(talk(&s)), "[not a message: what?]\n[not a message: [1]\n")
	has_not(&s, words(talk(&s)), "6x")
	say(&s, "error")
	till(&s, "[error: rate limit reached]")
	over(&s)
	say(&s, "huge")
	till(&s, "more than 16 MiB")
	over(&s)
}

@(test)
an_agent_that_does_not_start :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-absent", "time.sleep(100)")
	defer end(&s)
	editor.run(&s.e, "agent-config", "absent /nonexistent/agent")
	testkit.send(&s, ":agent absent\rihello\x1b:w\r")
	till_says(&s, "could not be started")
	d := editor.find_document(&s.e, "agent://absent")
	// The prompt is there again.
	testing.expect(t, strings.has_suffix(words(d), "=== you ===\nhello\n\n"), words(d))
	testkit.send(&s, ":q\r")
	testing.expect(t, !s.e.quit, "the prompt is lost without a word")
	has(&s, s.e.message.text, "Unsaved changes in agent://absent")

	s.features.agent.start_ms = 100
	testkit.send(&s, ":agent demo\rihello\x1b:w\r")
	till(&s, "it did not answer in time")
	over(&s)

	testkit.write(t, s.own, "script.py", "version = 2")
	s.features.agent.start_ms = 10_000
	testkit.send(&s, ":w\r")
	till(&s, "it speaks version 2 of the protocol, tzt speaks 1")
	over(&s)
	testkit.send(&s, ":agent nobody\r")
	has(&s, s.e.message.text, "No agent is called nobody")
}

@(test)
a_login :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-login", `
login = "Please log in"
methods = [{"id": "web", "name": "Browser", "description": "opens a page"}, {"id": "odd", "name": "Ritual", "type": "candles"}]
def turn(text): say("in"); return "end_turn"
`)
	defer end(&s)
	say(&s, "hello")
	till(&s, "[demo needs a login: Please log in]\n  :agent-login web   Browser: opens a page\n")
	over(&s)
	has_not(&s, words(talk(&s)), "Ritual") // tzt does not know how
	has_not(&s, logged(&s), "authenticate")
	testkit.send(&s, ":agent-login\r")
	till_says(&s, "has logged in")
	testkit.send(&s, ":w\r")
	till(&s, "\nin\n")
	over(&s)
}

@(test)
a_prompt_that_needs_a_login_first_is_kept :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-expired", `
methods = [{"id": "web", "name": "Browser"}]
def turn(text): return Exception("expired") if login != None or not os.path.exists(f"{here}/in") else "end_turn"
real = send
def send(m):
    if "error" in m: m["error"]["code"] = -32000
    real(m)
`)
	defer end(&s)
	say(&s, "hello there")
	till(&s, "[demo needs a login: expired]")
	over(&s)
	testing.expect(t, strings.has_suffix(words(talk(&s)), "=== you ===\nhello there\n\n"), words(talk(&s)))
	tell(&s, "in")
	testkit.send(&s, ":agent-login\r")
	till_says(&s, "has logged in")
	testkit.send(&s, ":w\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(logged(s), "session/prompt") == 2}, "the prompt again")
	over(&s)
	testing.expect_value(t, strings.count(words(talk(&s)), "hello there"), 2)
}

@(test)
a_conversation_is_kept_as_a_file :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-keep", `
def turn(text): say("on it\n"); permit({"toolCallId": "1", "title": "it"}, "allow_once"); return "end_turn"
`)
	defer end(&s)
	say(&s, "hello")
	till(&s, "? question 1: it")
	testkit.send(&s, ":w talk.txt\r")
	till_says(&s, "the agent has ended")
	testing.expect_value(t, len(s.features.agent.talks), 0)
	testing.expect_value(t, len(s.features.agent.questions), 0)
	has(&s, testkit.content(s.dir, "talk.txt"), "hello\n\n=== demo ===\non it\n")
	testing.expect(t, !editor.modified(s.e.current))
	testing.expect_value(t, words(s.e.current), testkit.content(s.dir, "talk.txt"))
}

@(test)
no_agent_is_named:: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.press(&k, ":agent\r")
	testing.expect(t, strings.contains(k.e.message.text, "No agent is named"))
	for bad in ([?]string{"", "x", "you cmd", "a/b cmd"}) {
		editor.run(&k.e, "agent-config", bad)
		testing.expect(t, k.e.message.error, bad)
	}
	testkit.press(&k, ":agent-review\r")
	testing.expect(t, k.e.message.error)
	testkit.press(&k, ":agent-send\r")
	testing.expect(t, k.e.message.error)
}

@(test)
leaving_ends_the_agent :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-leave", `
import signal
signal.signal(signal.SIGTERM, signal.SIG_IGN)
put("pid", str(os.getpid()))
def turn(text): say("on it\n"); time.sleep(100)
`)
	defer end(&s)
	say(&s, "hello")
	till(&s, "on it")
	pid := testkit.content(s.dir, "pid")
	editor.abandon(&s.e)
	all.leave(s.features)
	testing.expect_value(t, len(s.features.agent.links), 0)
	number, ok := strconv.parse_int(pid, 10)
	testing.expect(t, ok, pid)
	testing.expect(t, posix.kill(posix.pid_t(number), .NONE) != .OK, "the agent still runs")
}

@(test)
what_is_put_into_the_prompt :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-send", `
def turn(text): say("on it\n"); until("go"); return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.md", "one\n```\nthree\nfour\n")
	testkit.open(&s, "a.md")
	d := s.e.current
	editor.set_notes(d, "diagnostics", d.version, {{line = 1, text = "wrong"}, {line = 3, text = "late"}})
	testkit.send(&s, "Vjj\x07s") // Ctrl-g s
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testing.expect_value(t, s.e.mode, editor.NORMAL)
	has(&s, words(talk(&s)), "=== you ===\n\na.md:1-3\n````\none\n```\nthree\n````\na.md:2: wrong\n\n")
	till_ready(&s)
	has_not(&s, logged(&s), "session/prompt")

	editor.show(&s.e, d)
	testkit.send(&s, ":agent-send diagnostics\r")
	has(&s, words(talk(&s)), "a.md:2: wrong\na.md:4: late\n")
	editor.show(&s.e, d)
	testkit.send(&s, "ggix\x1b")
	testkit.send(&s, ":agent-send\r")
	has(&s, words(talk(&s)), "a.md:1 (with unsaved changes)\n```\nxone\n```\n")
	editor.show(&s.e, d)
	testkit.send(&s, "u\x16j\x07s") // V-BLOCK
	testing.expect(t, s.e.message.error)

	// During a turn it waits for the next prompt.
	testkit.send(&s, "\x1b")
	testkit.send(&s, ":agent\r:w\r")
	till(&s, "on it")
	editor.show(&s.e, d)
	testkit.send(&s, "gg:agent-send\r")
	has(&s, s.e.message.text, "in the next prompt")
	testing.expect_value(t, s.e.current, d)
	tell(&s, "go")
	over(&s)
	testing.expect(t, strings.has_suffix(words(talk(&s)), "=== you ===\na.md:1\n```\none\n```\n\n"), words(talk(&s)))
	testing.expect(t, editor.modified(talk(&s)), "it would be lost without a word")
}
