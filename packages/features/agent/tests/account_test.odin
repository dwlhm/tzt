package agent_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(test)
who_is_logged_in :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-account", `
able = {"auth": {"logout": {}, "status": {}}}
methods = [{"id": "web", "name": "Browser"}, {"id": "tty", "name": "Shell", "type": "terminal", "args": ["login", "a b"], "env": {"NODE_OPTIONS": "--x", "ASK": "1"}}]
into = True
def other(method, params):
    global into
    if method == "logout": into = False
    if method == "auth/status": return {"state": "authenticated" if into else "unauthenticated", "accounts": [{"label": "work\u202e", "email": "me@example.invalid", "active": True}] if into else []}
    return {}
`)
	defer end(&s)
	testkit.send(&s, ":agent-account\r")
	testing.expect(t, s.e.message.error)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-account\r")
	shows :: proc(s: ^Stage, text: string) -> bool {return strings.contains(words(editor.find_document(&s.e, "agent://demo/account")), text)}
	till_true(&s, shows, "Logged in\n  ● work<U+202E> · me@example.invalid\n")
	has_not(&s, words(talk(&s)), "me@example") // it is written nowhere else
	testkit.send(&s, "gg/Log out\r\r")
	till_says(&s, "demo has logged out")
	testkit.send(&s, ":agent-account\r")
	till_true(&s, shows, "Not logged in\n")
	has(&s, logged(&s), "logout {}")

	// A login in the terminal is shown first, and never asked of the agent.
	testkit.send(&s, "\x1b:agent-login-run tty\r")
	has(&s, s.e.message.text, "Choose the login with :agent-login first")
	testkit.send(&s, ":agent-login tty\r")
	testing.expect_value(t, s.e.current.path, "agent://demo/login")
	text := words(s.e.current)
	has(&s, text, "/fake.py\n  | login\n  | \"a b\"\n")
	has(&s, text, "  | ASK=1\n  | NODE_OPTIONS=--x\n    ! this can change which programs run")
	testing.expect_value(t, len(s.e.outside.command), 0)
	testkit.send(&s, "G\r")
	command := s.e.outside.command
	testing.expect_value(t, len(command), 4)
	testing.expect_value(t, command[len(command) - 1], "a b")
	testing.expect_value(t, len(s.e.outside.environment), 2)
	editor.outside_over(&s.e, "it ended with exit code 1")
	has(&s, s.e.message.text, "demo did not log in")
	testing.expect_value(t, strings.count(logged(&s), "initialize"), 1)

	testkit.send(&s, ":agent\r:agent-login tty\rG\r")
	editor.outside_over(&s.e, "")
	has(&s, s.e.message.text, "demo has logged in")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(logged(s), "initialize") == 2}, "a new start")
	till_ready(&s)
	has_not(&s, logged(&s), "authenticate")
}

@(test)
a_login_starts_afresh :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-afresh", `
methods = [{"id": "tty", "name": "Shell", "type": "terminal", "args": ["true #\nls"]}]
def opened():
    update("compaction_update", compactionId="1", status="completed")
    if os.path.exists(f"{here}/again"): return
    send({"id": "f", "method": "elicitation/create", "params": {"sessionId": "s1", "mode": "form", "message": "Name?", "requestedSchema": {"type": "object", "properties": {"n": {"type": "string"}}}}})
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till(&s, "? question 1: Name?")
	testkit.send(&s, ":agent-login tty\r")
	has(&s, words(s.e.current), `  | "true #\nls"`) // and not as a comment

	// Only what was shown runs, whatever the agent offers by now.
	login := &s.features.agent.talks[0].logins[0]
	delete(login.arguments[0])
	login.arguments[0] = strings.clone("other")
	testkit.send(&s, "G\r")
	has(&s, s.e.message.text, "now logs in with something else")
	testing.expect_value(t, len(s.e.outside.command), 0)
	testkit.send(&s, ":agent-login tty\r")
	has(&s, words(s.e.current), "  | other\n")
	testkit.send(&s, "G\r")
	testing.expect(t, len(s.e.outside.command) > 0)

	// What the old process asked is not answered to the new one.
	tell(&s, "again")
	editor.outside_over(&s.e, "")
	testing.expect_value(t, len(s.features.agent.questions), 0)
	has(&s, words(talk(&s)), "? question 1: not answered, the agent is started anew")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {
		return strings.count(words(talk(s)), "[it goes on with a summary]") == 2 // though the ids are the same
	}, "both summaries")
}

@(test)
a_page_opens_only_when_the_person_says_so :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-page", `
def page(url, id="p"): return ask("elicitation/create", mode="url", message="Please\nlook", url=url, elicitationId=id)
def turn(text):
    if text == "bad":
        for url in ["file:///etc/hosts", "javascript:alert(1)", "https://a b/", "https:///x", "http:\\\\x", "", "https://x/" + "y" * 9000]: page(url)
    if text == "odd": page("http://me@xn--pypal-4ve.example/a?b=\u202ec")
    if text == "good":
        page("https://example.invalid/in")
        send({"method": "elicitation/complete", "params": {"elicitationId": "other"}})
        send({"method": "elicitation/complete", "params": {"elicitationId": "p"}})
    return "end_turn"
`)
	defer end(&s)
	// A program that writes down what it should open.
	opener := strings.clone(fmt.tprintf("%s/opener", s.own))
	defer delete(opener)
	testkit.write(t, s.own, "opener", fmt.tprintf("#!/bin/sh\nprintf '%%s' \"$1\" > %s/opened\n", s.own))
	os.chmod(opener, os.Permissions_Read_All + os.Permissions_Execute_All)
	s.features.agent.opener = opener

	say(&s, "bad")
	over(&s)
	testing.expect_value(t, strings.count(logged(&s), `answer {"code": -32602`), 7)

	say(&s, "odd")
	till(&s, "? question 1: Please")
	testkit.send(&s, "\x07p")
	text := words(s.e.current)
	has(&s, text, "It leads to xn--pypal-4ve.example\n   http://me@xn--pypal-4ve.example/a?b=<U+202E>c\n")
	has(&s, text, "! It is not encrypted")
	has(&s, text, "! There is a name before the host")
	has(&s, text, "! Its host has letters that can look like others")
	testkit.send(&s, "G\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "decline"}`)
	testing.expect_value(t, testkit.content(s.own, "opened"), "<none>")

	say(&s, "good")
	till(&s, "? question 2: Please")
	testkit.send(&s, "\x07p")
	has_not(&s, words(s.e.current), "!")
	testkit.send(&s, "/Open it in\r\r")
	over(&s)
	has(&s, logged(&s), `answer {"action": "accept"}`)
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return testkit.content(s.own, "opened") == "https://example.invalid/in"}, "the page")
	testing.expect_value(t, strings.count(words(talk(&s)), "[the page is done with]"), 1)
}
