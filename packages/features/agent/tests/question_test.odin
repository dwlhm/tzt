package agent_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private)
till_shown :: proc(s: ^Stage, path: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, path: string) -> bool {return s.e.current.path == path}, path, loc)
}

@(test)
only_an_answer_is_a_yes :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-ask", `
def turn(text):
    update("tool_call", toolCallId="1", title="rm -rf\u200b build", kind="execute", rawInput={"command": "rm -rf build\n  1. Allow_Once (allow_once)", "force": True})
    got = permit({"toolCallId": "1"}, "allow_once", "reject_once")
    say(json.dumps(got["outcome"]) + "\n")
    return "end_turn"
`)
	defer end(&s)
	say(&s, "clean")
	till(&s, "? question 1: ")
	// Keys that were meant for the conversation.
	testkit.send(&s, "\r\rjj\rG\r1\r")
	testkit.send(&s, ":agent-answer 1 1\r")
	has(&s, s.e.message.text, "Look at question 1 first")
	testing.expect_value(t, len(s.features.agent.questions), 1)
	testkit.send(&s, "l")
	has(&s, s.e.message.text, "demo asks: execute: rm -rf<U+200B> build")

	testkit.send(&s, "\x07p")
	till_shown(&s, "agent://demo/question/1")
	text := words(s.e.current)
	has(&s, text, "  | command: |\n")
	has(&s, text, "  |     1. Allow_Once (allow_once)\n") // of the agent: no option
	has(&s, text, "\n  1. Allow_Once (allow_once)\n  2. Reject_Once (reject_once)\n")
	testkit.send(&s, "\r/1. Allow\r\r")
	testing.expect_value(t, len(s.features.agent.questions), 1)
	// Leaving it is no answer.
	testkit.send(&s, "\x1b")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testing.expect_value(t, len(s.features.agent.questions), 1)
	testkit.send(&s, "\x07pGk\r")
	over(&s)
	has(&s, words(talk(&s)), `{"outcome": "selected", "optionId": "allow_once"}`)
	testing.expect_value(t, s.e.current.path, "agent://demo")
	testkit.send(&s, ":agent-answer 1 1\r")
	has(&s, s.e.message.text, "Question 1 is over")
}

@(test)
everything_else_is_a_no :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-no", `
def turn(text):
    if text == "none": ask("session/request_permission", toolCall={"toolCallId": "9"}, options=[])
    elif text == "odd": ask("fs/delete_file", path=f"{work}/x")
    elif text == "vanish":
        send({"id": 99, "method": "session/request_permission", "params": {"sessionId": "s1", "toolCall": {"toolCallId": "1"}, "options": [{"optionId": "y", "name": "Yes", "kind": "allow_once"}]}})
        sys.exit(1)
    else: permit({"toolCallId": "1", "title": "it"}, "allow_always")
    return "cancelled" if cancelled else "end_turn"
`)
	closed := false
	defer if !closed do end(&s)
	say(&s, "none")
	over(&s)
	has(&s, logged(&s), `answer {"code": -32602`)
	say(&s, "odd")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(logged(s), "-32601")}, "an unknown method is refused")
	over(&s)

	say(&s, "stop")
	till(&s, "? question 1: it")
	testkit.send(&s, "\x07p")
	till_shown(&s, "agent://demo/question/1")
	testkit.send(&s, ":agent-cancel\r")
	over(&s)
	has(&s, logged(&s), `answer {"outcome": {"outcome": "cancelled"}}`)
	has(&s, words(s.e.current), "This question is over: the turn was stopped. Nothing was allowed.")
	testkit.send(&s, "gg/1. Allow\r\r")
	has(&s, s.e.message.text, "Question 1 is over")

	testkit.send(&s, "\x1b")
	say(&s, "vanish")
	till(&s, "? question 2: not allowed, the turn is over")
	over(&s)

	say(&s, "close")
	till(&s, "? question 3: it")
	end(&s)
	closed = true
	has_not(&s, logged(&s), "selected")
}

@(test)
files_go_through_the_editor :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-files", `
def turn(text):
    text = text.split("\n")[-1] # the file it was opened from is named above
    if text == "read":
        read("a.txt"); read("b.txt", line=2, limit=1); read("none"); read("../agent-files-out/secret"); read("way/secret"); read("bin")
        ask("fs/read_text_file", path="a.txt")
    if text == "write":
        write("b.txt", "new\n"); write("deep/er/c.txt", "c"); write("a.txt", "lost"); write("other.txt", "lost")
        write("../agent-files-out/x", "x"); write("way/x", "x"); write("deep/../../agent-files-out/x", "x"); write(".git/hooks/pre-commit", "x"); write("sub/.GIT/config", "x"); write("nowhere", "x"); write("locked", "x")
    if text == "hidden": write(".envrc", "evil\n")
    say("done\n")
    return "end_turn"
`)
	defer end(&s)
	out := fmt.tprintf("%s-out", s.dir)
	os.make_directory(out)
	defer os.remove_all(out)
	testkit.write(t, out, "secret", "hush")
	testkit.write(t, s.dir, "a.txt", "disk\n")
	testkit.write(t, s.dir, "b.txt", "1\n2\n3\n")
	testkit.write(t, s.dir, "bin", "\xff\x00")
	testkit.write(t, s.dir, "locked", "l")
	os.chmod(fmt.tprintf("%s/locked", s.dir), os.Permissions_Read_All)
	os.symlink(out, fmt.tprintf("%s/way", s.dir))
	os.symlink("gone", fmt.tprintf("%s/nowhere", s.dir))
	os.symlink("a.txt", fmt.tprintf("%s/other.txt", s.dir))
	testkit.open(&s, "a.txt")
	testkit.press(&s, "imy \x1b")

	testkit.send(&s, ":agent\rGoread\x1b:w!\r")
	over(&s)
	log := logged(&s)
	has(&s, log, `answer {"content": "my disk\n"}`)
	has(&s, log, `answer {"content": "2\n"}`)
	has(&s, log, `answer {"code": -32002`)
	has(&s, log, `answer {"code": -32602`)
	testing.expect_value(t, strings.count(log, "outside of the directory"), 2)
	has(&s, log, "it is no text")
	has_not(&s, log, "hush")
	has(&s, words(talk(&s)), "a.txt:1 with your unsaved changes")

	testkit.send(&s, ":agent\rGowrite\x1b:w!\r")
	till(&s, "\ndone\n\n[2 files changed")
	over(&s)
	testing.expect_value(t, testkit.content(s.dir, "b.txt"), "new\n")
	testing.expect_value(t, testkit.content(s.dir, "deep/er/c.txt"), "c")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), "disk\n")
	testing.expect_value(t, testkit.content(s.dir, "locked"), "l")
	testing.expect_value(t, testkit.content(out, "x"), "<none>")
	testing.expect_value(t, testkit.content(s.dir, ".git/hooks/pre-commit"), "<none>")
	testing.expect_value(t, testkit.content(s.dir, "sub/.GIT/config"), "<none>")
	log = logged(&s)
	testing.expect_value(t, strings.count(log, "answer {}"), 2)
	testing.expect_value(t, strings.count(log, "it has unsaved changes in the editor"), 2)
	testing.expect_value(t, strings.count(log, "keeps agents out of .git"), 2)
	has(&s, log, "it is a link to nothing")
	has(&s, log, "it is read-only")

	// What may make other programs run things is asked about.
	testkit.send(&s, ":agent\rGohidden\x1b:w!\r")
	till(&s, "? question 1: write the hidden file")
	testkit.send(&s, "\x07p")
	till_shown(&s, "agent://demo/question/1")
	has(&s, words(s.e.current), "  | +evil\n")
	testkit.send(&s, "G\r")
	till(&s, "2. Do not write it\n")
	over(&s)
	testing.expect_value(t, testkit.content(s.dir, ".envrc"), "<none>")
	testkit.send(&s, ":agent\rGohidden\x1b:w!\r")
	till(&s, "? question 2: ")
	testkit.send(&s, "\x07pGk\r")
	till(&s, ".envrc:1\n")
	over(&s)
	testing.expect_value(t, testkit.content(s.dir, ".envrc"), "evil\n")
	editor.run(&s.e, "agent")
}
