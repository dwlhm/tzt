package agent_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:features/all"
import "tzt:testkit"

// allow says yes to the question that is open, and refuse no.
@(private = "file")
allow :: proc(s: ^Stage, number: int, yes := true, loc := #caller_location) {
	till_true(s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.questions) > 0}, "a question", loc)
	testkit.send(&s.k, "\x07p")
	till_shown(s, fmt.tprintf("agent://demo/question/%d", number), loc)
	testkit.send(&s.k, "Gk\r" if yes else "G\r")
}

@(private = "file")
till_logged :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {return strings.contains(logged(s), text)}, text, loc)
}

@(test)
a_command_runs_once_the_person_agrees :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-terminal", `
def turn(text):
    if text == "outside":
        ask("terminal/create", command="ls", cwd="/")
        ask("terminal/create", command="ls", cwd="sub")
        ask("terminal/create", command="ls", env=[{"name": "A=B", "value": "x"}])
        return "end_turn"
    update("tool_call", toolCallId="1", title="Count", kind="execute", status="in_progress")
    got = ask("terminal/create", command="/bin/sh", args=["-c", "printf \"$WHO\\033[31m red\\033[0m\\n10%%\\r99%%\\n\"; pwd; exit 3", "a b"], env=[{"name": "WHO", "value": "me"}, {"name": "PATH", "value": "/bin:/usr/bin"}], cwd=work + "/sub")
    if not got: return "end_turn"
    this = got["terminalId"]
    update("tool_call_update", toolCallId="1", content=[{"type": "terminal", "terminalId": this}])
    ask("terminal/wait_for_exit", terminalId=this)
    ask("terminal/output", terminalId=this)
    ask("terminal/kill", terminalId=this)
    ask("terminal/release", terminalId=this)
    ask("terminal/output", terminalId=this)
    ask("terminal/output", terminalId="terminal-99")
    update("tool_call_update", toolCallId="1", status="failed")
    return "end_turn"
`)
	defer end(&s)
	os.make_directory(fmt.tprintf("%s/sub", s.dir))
	say(&s, "no")
	till(&s, "? question 1: run /bin/sh -c")
	testkit.send(&s, "\x07p")
	till_shown(&s, "agent://demo/question/1")
	asked := words(s.e.current)
	has(&s, asked, `  | /bin/sh -c "printf \"$WHO`)
	has(&s, asked, `exit 3" "a b"`)
	has(&s, asked, "In:\n")
	has(&s, asked, "  | WHO=me\n  | PATH=/bin:/usr/bin   <- this can change which programs run\n")
	has_not(&s, logged(&s), "answer")
	testkit.send(&s, "G\r")
	over(&s)
	has(&s, logged(&s), "the person does not allow it")
	testing.expect_value(t, len(s.features.agent.terminals), 0)

	say(&s, "yes")
	allow(&s, 2)
	over(&s)
	log := logged(&s)
	has(&s, log, `answer {"terminalId": "terminal-1"}`)
	has(&s, log, `answer {"exitCode": 3, "signal": null}`)
	has(&s, log, `answer {"output": "me\u001b[31m red\u001b[0m\n10%\r99%\n`)
	has(&s, log, `/sub\n", "truncated": false, "exitStatus": {"exitCode": 3, "signal": null}}`)
	testing.expect_value(t, strings.count(log, `answer {"code": -32002`), 2) // released, and never there
	text := words(talk(&s))
	has(&s, text, "* terminal 1: /bin/sh -c")
	has(&s, text, "* failed: Count\n  me red\n  99%\n")
	has(&s, text, "  [exit code 3]\n")

	// It can still be looked at, and nothing in it does anything.
	testkit.send(&s, "gg/terminal 1\r\r")
	till_shown(&s, "agent://demo/terminal/1")
	has(&s, words(s.e.current), "me red\n99%\n")
	has(&s, words(s.e.current), "[exit code 3]")
	testkit.send(&s, "\x1b")
	testing.expect_value(t, s.e.current.path, "agent://demo")

	say(&s, "outside")
	over(&s)
	testing.expect_value(t, len(s.features.agent.questions), 0)
	log = logged(&s)
	has(&s, log, "outside of the directories")
	has(&s, log, "must be absolute")
	has(&s, log, "must be texts")
}

@(test)
a_command_is_watched_and_stopped :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-watch", `
def turn(text):
    global cancelled
    if text == "many":
        this = ask("terminal/create", command="/usr/bin/yes", args=["ünd"], outputByteLimit=1000)["terminalId"]
        time.sleep(0.2)
        ask("terminal/kill", terminalId=this)
        ask("terminal/wait_for_exit", terminalId=this)
        got = ask("terminal/output", terminalId=this)
        first, *lines, last = got["output"].split("\n")
        # It was stopped in the middle of a line, or of a character: that is one byte then.
        size = len(got["output"].encode()) - (2 if last == "\ufffd" else 0)
        whole = first in ("", "ünd", "nd", "d") and set(lines) == {"ünd"} and last in ("", "\ufffd", "ü", "ün", "ünd")
        say(f"kept {997 <= size <= 1000} {got['truncated']} {got['exitStatus']['signal']} {whole}\n")
        ask("terminal/release", terminalId=this)
        return "end_turn"
    this = ask("terminal/create", command=f"echo one; printf '\\303'; sleep 0.05; printf '\\251\\033]0;tit'; sleep 0.05; printf 'le\\007!\\033(B\\n'; while [ ! -e {here}/go ]; do sleep 0.01; done; echo two; exec sleep 100")["terminalId"]
    if text == "leave": return "end_turn"
    ask("terminal/wait_for_exit", terminalId=this)
    return "cancelled" if cancelled else "end_turn"
`)
	defer end(&s)
	say(&s, "watch")
	till(&s, "? question 1: run echo one")
	testkit.send(&s, "\x07p")
	till_shown(&s, "agent://demo/question/1")
	has(&s, words(s.e.current), "Command, run by /bin/sh:\n  | echo one; printf")
	testkit.send(&s, "Gk\r")
	till(&s, "* terminal 1: echo one")
	testkit.send(&s, ":agent-terminal 1\r")
	shows :: proc(s: ^Stage, text: string) -> bool {
		return strings.contains(words(editor.find_document(&s.e, "agent://demo/terminal/1")), text)
	}
	till_true(&s, shows, "\none\né!\n")
	testing.expect_value(t, s.e.current.notice, "running")
	tell(&s, "go")
	till_true(&s, shows, "\ntwo\n")
	testkit.send(&s, ":agent-cancel\r") // the command alone
	till_true(&s, shows, "[ended by SIGTERM]")
	over(&s)
	has(&s, logged(&s), `answer {"exitCode": null, "signal": "SIGTERM"}`)
	has_not(&s, logged(&s), "session/cancel")

	say(&s, "many")
	allow(&s, 2)
	over(&s)
	has(&s, words(talk(&s)), "kept True True SIGTERM True\n")

	// The whole answer: what it runs ends, too.
	say(&s, "watch")
	allow(&s, 3)
	till(&s, "* terminal 3: ")
	testkit.send(&s, ":agent\r:agent-cancel\r")
	over(&s)
	testing.expect_value(t, s.features.agent.terminals[len(s.features.agent.terminals) - 1].over, true)

	// One that outlives the answer is not forgotten.
	say(&s, "leave")
	allow(&s, 4)
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == "1 command running"}, "the notice")
	testkit.send(&s, ":agent-cancel\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == ""}, "its end")
	say(&s, "leave")
	allow(&s, 5)
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return talk(s).notice == "1 command running"}, "the notice")
	all.leave(s.features)
	testing.expect_value(t, len(s.features.agent.terminals), 0)
}

@(test)
the_page_of_a_command_has_limits :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-pages", `
def turn(text):
    line = f"while [ ! -e {here}/go ]; do sleep 0.01; done; yes ü | tr -d '\\n' | head -c 5000001"
    if text == "save": line = f"echo one; while [ ! -e {here}/on ]; do sleep 0.01; done; echo two"
    this = ask("terminal/create", command="/bin/sh", args=["-c", line, "a\u00a0b"])["terminalId"]
    ask("terminal/wait_for_exit", terminalId=this)
    return "end_turn"
`)
	defer end(&s)
	shown :: proc(s: ^Stage, number: int) -> string {
		return words(editor.find_document(&s.e, fmt.tprintf("agent://demo/terminal/%d", number)))
	}
	say(&s, "endless")
	allow(&s, 1)
	till(&s, "* terminal 1: ")
	has(&s, words(talk(&s)), "\"a\u00a0b\"") // one word, though it looks like two
	testkit.send(&s, ":agent-terminal 1\r")
	tell(&s, "go")
	over(&s)
	text := shown(&s, 1)
	testing.expect(t, len(text) > 1024 * 1024 && len(text) < 3 * 1024 * 1024, "it has no limit")
	testing.expect(t, utf8.valid_string(text) && strings.has_prefix(text, "ü"), "it is cut inside of a character")

	// Once it is a file of the person, nothing more is written into it.
	say(&s, "save")
	allow(&s, 2)
	till(&s, "* terminal 2: ")
	testkit.send(&s, ":agent-terminal 2\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(shown(s, 2), "\none\n")}, "its output")
	testkit.send(&s, ":w out.log\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.has_suffix(s.e.current.path, "/out.log") && !s.e.current.saving}, "a file")
	mine := s.e.current
	testkit.send(&s, "Gomine\x1b")
	tell(&s, "on")
	over(&s)
	has(&s, words(mine), "mine")
	has_not(&s, words(mine), "\ntwo\n")
	testing.expect(t, editor.modified(mine), "what is typed would be lost")
	testkit.send(&s, ":agent-terminal 2\r")
	has(&s, shown(&s, 2), "\none\ntwo\n")
}

@(test)
a_command_that_cannot_start_or_is_not_wanted_any_more :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-no-terminal", `
def turn(text):
    if text == "none": ask("terminal/create", command="/nonexistent/program", args=["x"])
    if text == "back":
        send({"id": "b", "method": "terminal/create", "params": {"sessionId": "s1", "command": "ls"}}); until("go")
        send({"method": "$/cancel_request", "params": {"requestId": "b"}})
        log("answer", recv())
    if text == "wait":
        this = ask("terminal/create", command="sleep", args=["100"])["terminalId"]
        send({"id": "w", "method": "terminal/wait_for_exit", "params": {"sessionId": "s1", "terminalId": this}})
        send({"method": "$/cancel_request", "params": {"requestId": "w"}})
        log("answer", recv())
        sys.exit(1)
    return "end_turn"
`)
	defer end(&s)
	say(&s, "none")
	allow(&s, 1)
	till(&s, "* failed: /nonexistent/program x: ")
	over(&s)
	has(&s, logged(&s), `answer {"code": -32603`)

	say(&s, "back")
	till(&s, "? question 2")
	tell(&s, "go")
	till(&s, "? question 2: not allowed, the agent took it back")
	over(&s)
	has(&s, logged(&s), `"id": "b", "error": {"code": -32800`)

	say(&s, "wait")
	allow(&s, 3)
	till_logged(&s, `"id": "w", "error": {"code": -32800`)
	till(&s, "demo is gone") // and with it what it ran
	over(&s)
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.terminals) == 0}, "no command is left")
}
