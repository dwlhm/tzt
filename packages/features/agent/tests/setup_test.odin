package agent_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
till_logged :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {return strings.contains(logged(s), text)}, text, loc)
}

@(test)
a_session_is_opened_with_what_the_config_gives :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-setup", `
able = {"mcpCapabilities": {"http": True}, "sessionCapabilities": {"additionalDirectories": {}, "systemPrompt": {}}}
def turn(text): ask("fs/read_text_file", path=more + "/x"); ask("terminal/create", command="ls", cwd="/"); return "end_turn"
def opened():
    global more
    more = m["params"]["additionalDirectories"][0]
`)
	defer end(&s)
	more := testkit.scratch(t, "agent-setup-more")
	defer testkit.discard(more)
	testkit.write(t, more, "x", "theirs")
	testkit.write(t, s.own, "rules.md", "\nBe \"brief\".\n")
	editor.run(&s.e, "agent-directory", fmt.tprintf("demo %s", more))
	editor.run(&s.e, "agent-directory", fmt.tprintf("demo %s/gone", more))
	editor.run(&s.e, "agent-instructions", fmt.tprintf("demo %s/rules.md", s.own))
	editor.run(&s.e, "agent-server", `files KEY=secret /bin/files --root "a b"`)
	editor.run(&s.e, "agent-server", `web Authorization="Bearer x" https://example.invalid/mcp`)
	editor.run(&s.e, "agent-server", `old sse+https://example.invalid/sse`)
	editor.run(&s.e, "agent-server", `shell sh -c true`)
	say(&s, "go")
	over(&s)
	log := logged(&s)
	has(&s, log, `{"name": "files", "command": "/bin/files", "args": ["--root", "a b"], "env": [{"name": "KEY", "value": "secret"}]}`)
	has(&s, log, `{"type": "http", "name": "web", "url": "https://example.invalid/mcp", "headers": [{"name": "Authorization", "value": "Bearer x"}]}`)
	has(&s, log, `/sh", "args": ["-c", "true"], "env": []}`) // found, as the agent needs a whole path
	has_not(&s, log, `"command": "sh"`)
	has_not(&s, log, `"old"`)
	has(&s, log, fmt.tprintf(`"additionalDirectories": ["%s"]`, more))
	has(&s, log, `"systemPrompt": {"mode": "append", "content": [{"type": "text", "text": "Be \"brief\"."}]}`)
	has(&s, log, `answer {"content": "theirs"}`)
	has(&s, log, "cwd is outside of the directories of the session")
	text := words(talk(&s))
	has(&s, text, "[demo cannot connect to the MCP server old: it does not take this kind of address]\n")
	has(&s, text, "/gone]\n")
	has_not(&s, text, "secret")

	for bad in ([?][2]string {
		{"agent-server", `x KEY=hush`}, {"agent-server", `x "hush`}, {"agent-server", ""},
		{"agent-directory", "demo relative"}, {"agent-directory", "nobody /x"}, {"agent-instructions", "demo"},
	}) {
		s.e.message.error = false
		editor.run(&s.e, bad[0], bad[1])
		testing.expect(t, s.e.message.error, bad[1])
		has_not(&s, s.e.message.text, "hush")
	}
}

@(test)
what_an_agent_cannot_take_is_left_out :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-plain", "")
	defer end(&s)
	editor.run(&s.e, "agent-directory", "demo /usr")
	editor.run(&s.e, "agent-instructions", "demo /nonexistent/rules")
	say(&s, "go")
	over(&s)
	has(&s, logged(&s), fmt.tprintf(`session/new {{"cwd": "%s", "mcpServers": []}}`, s.dir))
	has(&s, words(talk(&s)), "[demo takes no other directories")
	has(&s, words(talk(&s)), "[demo takes no instructions")
}

@(test)
files_go_along_with_a_prompt :: proc(t: ^testing.T) {
	SCRIPT :: `
if os.path.exists(f"{here}/able"): able = {"promptCapabilities": {"image": True, "embeddedContext": True}}
`
	s: Stage
	begin(t, &s, "agent-attach", SCRIPT)
	defer end(&s)
	testkit.write(t, s.dir, "p.png", "\x89PNG\r\n\x1a\nrest")
	testkit.write(t, s.dir, "a b.txt", "say \"hi\"\n")
	testkit.write(t, s.dir, "s.wav", "RIFF1234WAVEdata")
	PROMPT :: "see ![one](p.png) and ![two](<a b.txt>) ![three](s.wav)\r![four](gone.png) ![web](https://example.invalid/x.png)\r```\r![no](p.png)\r```js\r![no](p.png)\r```"
	say(&s, PROMPT)
	over(&s)
	log := logged(&s)
	testing.expect_value(t, strings.count(log, `"resource_link"`), 3)
	has(&s, log, fmt.tprintf(`{{"type": "resource_link", "uri": "file://%s/a%%20b.txt", "name": "a b.txt", "size": 9}}`, s.dir))
	has_not(&s, log, "base64")
	has(&s, words(talk(&s)), "[sent as a link: p.png]\n[sent as a link: a b.txt]\n[sent as a link: s.wav]\n[not sent along: gone.png: No such file or directory]\n")

	tell(&s, "able")
	testkit.send(&s, ":bd\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return len(s.features.agent.links) == 0}, "its end")
	say(&s, PROMPT)
	over(&s)
	log = logged(&s)
	has(&s, log, `{"type": "image", "mimeType": "image/png", "data": "iVBORw0KGgpyZXN0", "uri": "file://`)
	has(&s, log, `/a%20b.txt", "text": "say \"hi\"\n"}}`)
	has(&s, words(talk(&s)), "[sent along: p.png]\n[sent along: a b.txt]\n[sent as a link: s.wav]\n")

	// What others wrote sends nothing along.
	editor.open(&s.e, "a b.txt")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.has_suffix(s.e.current.path, "/a b.txt")}, "the file")
	editor.set_notes(s.e.current, "diagnostics", s.e.current.version, {{line = 0, text = "bad ![no](p.png)"}})
	testkit.send(&s, ":agent-send diagnostics\r")
	has(&s, words(talk(&s)), "a b.txt:1: bad ! [no](p.png)\n")
}

@(test)
an_agent_that_came_back_goes_on :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-back", `
kinds = {"loadSession": True} if os.path.exists(f"{here}/load") else {"sessionCapabilities": {"resume": {}, "close": {}, "title": {}}}
able = kinds
def turn(text):
    if text == "die": sys.exit(1)
    return "end_turn"
def other(method, params):
    if method == "session/load": say("said before\n")
    if method == "session/set_title": return {"title": params["title"].upper()}
    return {}
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-title\r")
	testing.expect(t, s.e.message.error)
	testkit.send(&s, ":agent-title My \"work\"\r")
	till_says(&s, `is called MY "WORK" now`)
	say(&s, "die")
	till(&s, "demo is gone")
	over(&s)
	say(&s, "more")
	over(&s)
	till(&s, "[demo was started again, and goes on with this session]")
	has(&s, logged(&s), `session/resume {"sessionId": "s1"`)
	testing.expect_value(t, strings.count(logged(&s), "session/new"), 1)
	has_not(&s, words(talk(&s)), "new session")

	tell(&s, "load")
	say(&s, "die")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(words(talk(s)), "demo is gone") == 2}, "its end")
	over(&s)
	say(&s, "again")
	over(&s)
	has(&s, logged(&s), `session/load {"sessionId": "s1"`)
	has_not(&s, words(talk(&s)), "said before") // that is there already
}

@(test)
a_session_is_closed_and_an_old_one_deleted :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-close", `
able = {"loadSession": True, "sessionCapabilities": {"list": {}, "close": {}, "delete": {}}}
def other(method, params):
    if method == "session/list": return {"sessions": [{"sessionId": "old1", "cwd": work, "title": "First"}, {"sessionId": "old2", "cwd": work, "title": "Second"}]}
    if method == "session/delete" and params["sessionId"] == "old2": return Exception("it is locked")
    return {}
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	list :: proc(s: ^Stage) -> string {return words(editor.find_document(&s.e, "agent:///conversations"))}
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(list(s), "Second")}, "the list")
	testkit.send(&s, "gg/First\rdd:w\r")
	testkit.wait_until(&s, proc(k: ^testkit.Kit) -> bool {return k.e.consent.active})
	has_not(&s, logged(&s), "session/delete")
	testkit.send(&s, "y")
	till_says(&s, "has deleted it")
	has(&s, logged(&s), `session/delete {"sessionId": "old1"}`)
	has_not(&s, list(&s), "First")
	testkit.send(&s, "gg/Second\rdd:w!\r")
	till_says(&s, "demo did not delete it: it is locked")
	has(&s, list(&s), "Second")
	testkit.send(&s, "\x1b:agent\r:bd\r")
	till_logged(&s, `session/close {"sessionId": "s1"}`)
}
