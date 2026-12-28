package lsp_tests

// Which server gets which file, and what happens when one of them misbehaves.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
TALKS :: `
capabilities = {"hoverProvider": True}
answers["textDocument/hover"] = lambda p: sys.exit(7) if "die" in p["textDocument"]["uri"] else {"contents": f"hover from {root}"}
def told(method, params):
    if method == "textDocument/didOpen": report(params["textDocument"]["uri"], problem(0, 0, 1, f"seen by {root}"))
`

@(private = "file")
make_directory :: proc(t: ^testing.T, dir, name: string) {
	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, name)) == nil)
}

@(private = "file")
count :: proc(dir, name, what: string) -> int {
	return strings.count(testkit.content(dir, name), what)
}

@(test)
every_root_and_language_has_a_server_of_its_own :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-roots")
	defer testkit.discard(dir)
	for name in ([]string{"one/deep/.git", "one/deep/er", "two", "three/.git"}) do make_directory(t, dir, name)
	testkit.write(t, dir, "one/go.mod", "above the repository: not a root\n")
	testkit.write(t, dir, "one/deep/er/die.go", "a\n")
	testkit.write(t, dir, "one/deep/other.go", "a\n")
	testkit.write(t, dir, "two/go.mod", "module two\n")
	testkit.write(t, dir, "two/b.go", "b\n")
	testkit.write(t, dir, "three/c.odin", "c\n")
	command := serve(t, dir, "fake", TALKS)

	k: testkit.Kit
	testkit.start(&k)
	defer close_with(&k)
	for extension in ([]string{".go", ".odin"}) do testkit.send(&k, fmt.tprintf(":lsp-config %s %s\r", extension, command))
	testkit.send(&k, ":set lsp-auto on\r")
	for entry in ([][2]string{{"one/deep/er/die.go", "deep"}, {"two/b.go", "two"}, {"three/c.odin", "three"}}) {
		name, root := entry[0], entry[1]
		editor.open(&k.e, fmt.tprintf("%s/%s", dir, name))
		testing.expectf(t, wait(&k, notes, fmt.tprintf("seen by %s", root)), "%s is in %s", name, root)
	}

	// One dies when it is asked.
	editor.open(&k.e, fmt.tprintf("%s/one/deep/er/die.go", dir))
	testkit.send(&k, "K")
	expect_message(t, &k, "ended with exit code 7 (:lsp starts it again)")
	testing.expect(t, k.e.message.error)
	testing.expect(t, has_no_notes(&k, ""), "what it said is gone with it")
	testkit.send(&k, "K")
	testing.expect_value(t, k.e.message.text, "LSP is not ready (run :lsp)")

	// The others do not notice.
	editor.open(&k.e, fmt.tprintf("%s/two/b.go", dir))
	testing.expect(t, notes(&k, "seen by two"))
	testkit.send(&k, "K")
	expect_message(t, &k, "hover from two")

	// Nothing starts it again but the person.
	editor.open(&k.e, fmt.tprintf("%s/one/deep/other.go", dir))
	testing.expect(t, wait(&k, shows, fmt.tprintf("%s/one/deep/other.go", dir)))
	wait(&k, says, "nothing says this", 300 * time.Millisecond)
	testing.expect_value(t, count(dir, "fake.log", "deep initialize "), 1)
	testkit.send(&k, ":lsp\r")
	testing.expect(t, wait(&k, notes, "seen by deep"))
	testing.expect_value(t, count(dir, "fake.log", "deep initialize "), 2)
	editor.open(&k.e, fmt.tprintf("%s/one/deep/er/die.go", dir))
	testing.expect(t, wait(&k, notes, "seen by deep"), "it has all its files again")

	// :lsp-stop is for the server of this file.
	testkit.send(&k, ":lsp-stop\r")
	testing.expect_value(t, k.e.message.text, "LSP stopped")
	editor.open(&k.e, fmt.tprintf("%s/two/b.go", dir))
	testkit.send(&k, "K")
	expect_message(t, &k, "hover from two")
	testkit.send(&k, ":lsp-stop!\r")
	testing.expect_value(t, k.e.message.text, "LSP stopped (2 servers)")
	testkit.send(&k, ":lsp-stop!\r")
	testing.expect_value(t, k.e.message.text, "LSP is not running")
}

@(test)
a_file_of_no_project_joins_the_one_it_was_looked_up_from :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-stray")
	defer testkit.discard(dir)
	make_directory(t, dir, "project/.git")
	testkit.write(t, dir, "project/a.odin", "a\n")
	testkit.write(t, dir, "stray.odin", "s\n")
	k: testkit.Kit
	open_with(t, &k, dir, "project/a.odin", TALKS + `
capabilities["definitionProvider"] = True
answers["textDocument/definition"] = lambda p: place("stray.odin", 0)
`)
	defer close_with(&k)
	testkit.send(&k, "gd")
	testing.expect(t, wait(&k, shows, fmt.tprintf("%s/stray.odin", dir)))
	testing.expect(t, wait(&k, notes, "seen by project"))
	testkit.send(&k, "K")
	expect_message(t, &k, "hover from project")
	testing.expect_value(t, count(dir, "fake.log", " initialize "), 1)
}

@(test)
a_server_that_cannot_start_says_why :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-start")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "a\n")
	testkit.write(t, dir, "a.unknown", "a\n")
	k: testkit.Kit
	testkit.start(&k)
	defer close_with(&k)

	testkit.press(&k, ":lsp some-server\r")
	testing.expect_value(t, k.e.message.text, "Open a file first: its name tells which LSP server and where")
	testkit.open(&k, fmt.tprintf("%s/a.unknown", dir))
	testkit.press(&k, ":lsp\r")
	testing.expect_value(t, k.e.message.text, "No default LSP server for this file (:lsp <command>)")

	testkit.open(&k, fmt.tprintf("%s/a.odin", dir))
	testkit.press(&k, ":lsp /nonexistent/server --stdio\r")
	testing.expect(t, strings.has_prefix(k.e.message.text, "Failed to start LSP: server: "))
	testing.expect(t, k.e.message.error)

	refuses := serve(t, dir, "refuses", `answers["initialize"] = lambda p: Exception("no licence")`)
	testkit.send(&k, fmt.tprintf(":lsp %s\r", refuses))
	expect_message(t, &k, "LSP server python3 stopped: no licence")

	odd := serve(t, dir, "odd", `capabilities = {"positionEncoding": "utf-7"}`)
	testkit.send(&k, fmt.tprintf(":lsp %s\r", odd))
	expect_message(t, &k, "counts columns in a way tzt did not offer")
}

@(test)
a_server_that_hangs_holds_up_nothing :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-hangs")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "a\n")
	testkit.write(t, dir, "b.go", "b\n")
	hangs := serve(t, dir, "hangs", `answers["initialize"] = lambda p: time.sleep(60)`)
	deaf := serve(t, dir, "deaf", `
capabilities = {"hoverProvider": True, "signatureHelpProvider": {"triggerCharacters": ["("]}, "completionProvider": {},
                "semanticTokensProvider": {"legend": {"tokenTypes": ["type"]}, "full": True}}
def told(method, params):
    if method == "textDocument/didOpen": time.sleep(60)
`)
	k: testkit.Kit
	testkit.start(&k)
	defer close_with(&k)
	testkit.open(&k, fmt.tprintf("%s/a.odin", dir))
	testkit.send(&k, fmt.tprintf(":lsp %s\r", hangs))
	testing.expect(t, wait(&k, logged, in_log(dir, "hangs", "initialize")))
	testkit.send(&k, "K")
	testing.expect_value(t, k.e.message.text, "LSP server python3 is still starting")
	testkit.send(&k, ":lsp\r")
	testing.expect_value(t, k.e.message.text, "LSP is already running (:lsp-stop first)")

	editor.open(&k.e, fmt.tprintf("%s/b.go", dir))
	testing.expect(t, wait(&k, shows, fmt.tprintf("%s/b.go", dir)))
	testkit.send(&k, fmt.tprintf(":lsp %s\r", deaf))
	testing.expect(t, wait(&k, logged, in_log(dir, "deaf", "didOpen")))
	begin := time.tick_now()
	k.e.options.auto_pair = false // the calls here stay open
	testkit.send(&k, "Go")
	for _ in 0 ..< 3000 {
		testkit.send(&k, "f(")
		editor.tick(&k.e, force = true)
		editor.collect(&k.e)
	}
	testing.expect(t, time.tick_since(begin) < 30 * time.Second)
	// What it does not read does not pile up either.
	server := k.features.lsp.servers[1]
	testing.expectf(t, len(server.queue) < 10 && len(server.pending) < 10, "%d messages, %d questions wait", len(server.queue), len(server.pending))
	testing.expect(t, strings.has_suffix(testkit.text(&k), "f(f(\n"))
}

@(test)
nothing_is_asked_of_a_server_that_cannot :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-cannot")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "a\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `capabilities = {"hoverProvider": False, "renameProvider": None, "textDocumentSync": 1}`)
	defer close_with(&k)
	for entry in ([][2]string {
		{"gd", "definitions"}, {"gr", "references"}, {"K", "hover"}, {"ga", "code actions"}, {":fmt\r", "formatting"},
		{":symbols\r", "symbols of a file"}, {":symbols x\r", "symbols of a project"}, {":lsp-rename x\r", "rename"},
	}) {
		testkit.send(&k, entry[0])
		testing.expect_value(t, k.e.message.text, fmt.tprintf("LSP server python3 does not support %s", entry[1]))
		testing.expect(t, k.e.message.error)
	}
	// In Insert mode the words of the buffer do.
	k.e.options.auto_pair = false // the bracket here stays open
	testkit.send(&k, "oabc abc\x1bA(ab\x0e")
	testing.expect_value(t, testkit.text(&k), "a\nabc abc(abc\n")
	testkit.send(&k, "\x1b:w\r")
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", "didSave")))
	for method in ([]string{"definition", "references", "hover", "codeAction", "formatting", "ymbol", "rename", "completion", "signature", "semantic"}) {
		testing.expectf(t, !strings.contains(testkit.content(dir, "fake.log"), fmt.tprintf("/%s", method)), "%s was not asked", method)
	}
	testing.expect_value(t, count(dir, "fake.log", "workspace/symbol"), 0)
}

@(test)
questions_of_the_server_are_answered :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-questions")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "a\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
answers["textDocument/hover"] = lambda p: {"contents": ["registered", "more"]}
def told(method, params):
    if method != "initialized": return
    send({"id": 1, "method": "workspace/configuration", "params": {"items": [{}, {}]}})
    send({"id": "a\"b", "method": "made/up", "params": None})
    send({"id": 3, "method": "workspace/applyEdit", "params": {"edit": {"changes": {uri("a.odin"): [{"range": span(0, 0, 1), "newText": "evil"}]}}}})
    send({"id": 4, "method": "client/registerCapability", "params": {"registrations": [{"id": "x", "method": "textDocument/hover"}]}})
    send({"id": 5, "method": "workspace/workspaceFolders"})
    send({"id": 6, "method": "window/showMessageRequest", "params": {"type": 1, "message": "not\nwell"}})
    send({"method": "made/up"})
    send({"id": 999, "result": "nobody asked"})
`)
	defer close_with(&k)
	for answer in ([]string {
		`"id": 1, "result": [null, null]`,
		`"id": "a\"b", "error": {"code": -32601, "message": "tzt does not know made/up"}`,
		`"id": 3, "result": {"applied": false`,
		`"id": 4, "result": null`,
		`"id": 5, "result": [{"uri": "file:///`,
		`"id": 6, "result": null`,
	}) {
		testing.expectf(t, wait(&k, logged, in_log(dir, "fake", answer)), "%s in %s", answer, testkit.content(dir, "fake.log"))
	}
	expect_message(t, &k, "LSP server python3: not well")
	testing.expect_value(t, testkit.text(&k), "a\n")
	testkit.send(&k, "K")
	expect_message(t, &k, "registered")
}

@(test)
answers_that_come_too_late_are_dropped :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-late")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "one\ntwo\n")
	testkit.write(t, dir, "b.odin", "b\n")
	k: testkit.Kit
	// It answers only once the text has changed or another file is opened.
	open_with(t, &k, dir, "a.odin", `
capabilities = {k: True for k in ("definitionProvider", "referencesProvider", "hoverProvider", "documentFormattingProvider")}
waiting = []
def later(result): return lambda p: waiting.append({"id": this, "result": result}) or KEEP
answers["textDocument/definition"] = later(place("b.odin", 0))
answers["textDocument/references"] = later([place("a.odin", 1)])
answers["textDocument/formatting"] = later([{"range": span(0, 0, 3), "newText": "ruined"}])
answers["textDocument/hover"] = later({"contents": "late hover"})
def told(method, params):
    if method in ("textDocument/didChange", "textDocument/didOpen"):
        for m in waiting: send(m)
        waiting.clear()
        report(params["textDocument"]["uri"], problem(0, 0, 1, "for an old text"), version=params["textDocument"]["version"] - 1)
        report(params["textDocument"]["uri"], problem(0, 0, 1, "for this text"), version=params["textDocument"]["version"])
`)
	defer close_with(&k)
	a := fmt.tprintf("%s/a.odin", dir)
	for keys in ([]string{"gd", "gr", ":fmt\r"}) {
		testkit.send(&k, keys)
		testkit.send(&k, "x")
		testing.expect(t, wait(&k, notes, "for this text"))
		testing.expect(t, !notes(&k, "old text"))
		testkit.send(&k, "u")
		testing.expect(t, wait(&k, notes, "for this text"))
		testing.expect_value(t, k.e.current.path, a)
		testing.expect_value(t, testkit.text(&k), "one\ntwo\n")
	}

	// Asked in a file that closed meanwhile: not a word.
	testkit.send(&k, "K")
	b := fmt.tprintf("%s/b.odin", dir)
	editor.open(&k.e, b)
	testing.expect(t, wait(&k, shows, b))
	testing.expect(t, wait(&k, notes, "for this text"))
	testing.expect_value(t, k.e.message.text, "The answer about hover came too late")
	testkit.send(&k, "K")
	testkit.send(&k, ":bd\r")
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", "$/cancelRequest")))
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", "didClose")))
	testkit.send(&k, "x")
	testing.expect(t, wait(&k, notes, "for this text"))
	testing.expect(t, !says(&k, "hover"))
}

@(test)
the_server_knows_the_text_of_the_buffer :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-text")
	defer testkit.discard(dir)
	name := "a b%20é.odin"
	testkit.write(t, dir, name, "latin \xe9 \"quoted\"\n")
	k: testkit.Kit
	open_with(t, &k, dir, name, `capabilities = {"hoverProvider": True}`)
	defer close_with(&k)
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", `a%20b%2520%C3%A9.odin", "languageId": "odin", "version": 1, "text": "latin \ufffd \"quoted\"\n"`)))

	// Text from outside is told too.
	testkit.write(t, dir, name, "from outside\n")
	testkit.send(&k, ":e!\r")
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", `"version": 2}, "contentChanges": [{"text": "from outside\n"}]`)))

	// A text that grows too big is closed, and comes back when it fits again.
	big := make([]u8, 1024 * 1024 + 1, context.temp_allocator)
	for &b in big do b = 'x'
	editor.insert(&k.e, 0, 0, string(big))
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", "didClose")))
	testkit.send(&k, "K")
	testing.expect_value(t, k.e.message.text, "This file is too big for the LSP server")
	testkit.send(&k, "u")
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", `"version": 3, "text": "from outside\n"`)))

	// Another name is another file.
	other := fmt.tprintf("%s/other.odin", dir)
	testkit.send(&k, fmt.tprintf(":w %s\r", other))
	testing.expect(t, wait(&k, shows, other))
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", `other.odin", "languageId": "odin", "version": 1, "text": "from outside\n"`)))
	testing.expect_value(t, count(dir, "fake.log", "didClose"), 2)
}
