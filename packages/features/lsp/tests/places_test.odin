package lsp_tests

// Lists of places, and going through diagnostics.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:testkit"

@(test)
references_are_a_list_to_follow :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-refs")
	defer testkit.discard(dir)
	outside := testkit.scratch(t, "lsp-refs-outside")
	defer testkit.discard(outside)
	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/.git", dir)) == nil)
	testkit.write(t, dir, "a.odin", "first\n\tname := 1\nname\n")
	testkit.write(t, dir, "100% é b.odin", "one\r\nuses name twice: name\r\n")
	testkit.write(t, outside, "far.odin", "far name")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", fmt.tprintf(`
capabilities = {{"referencesProvider": {{}}}}
answers["textDocument/references"] = lambda p: [
    place("a.odin", 2), place("%s/far.odin", 0, 4, 8), place("a.odin", 77), place("gone.odin", 3),
    place("100%% é b.odin", 1, 5, 9), place("100%% é b.odin", 1, 18, 22),
    {{"targetUri": uri("a.odin").replace("file://", "FILE://localhost"), "targetRange": span(0, 0), "targetSelectionRange": span(1, 1, 5)}},
    {{"uri": "jdt://contents/x.class", "range": span(0, 0)}}, "nonsense"] if p["position"]["character"] < 9 else None
`, outside))
	defer close_with(&k)
	// What is typed counts, saved or not.
	testkit.send(&k, "2GI// \x1bgr")
	testing.expect(t, wait(&k, shows, "[references]"))
	testing.expect_value(t, testkit.text(&k), fmt.tprintf(
		"%s/far.odin:1: far name\n%s/100%% é b.odin:2: uses name twice: name\n%s/a.odin:2: // name := 1\n%s/a.odin:3: name\n%s/a.odin:78: \n%s/gone.odin:4: ",
		outside, dir, dir, dir, dir, dir,
	))
	testing.expect_value(t, k.e.message.text, "6 references, 2 more are in no file")
	testing.expect(t, k.e.current.source.list)

	// Enter follows, and no line can go away under it.
	testkit.send(&k, "jddj\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/a.odin", dir))
	testing.expect_value(t, cursor(&k)[0], 1)
	testing.expect(t, strings.contains(testkit.text(&k), "// name"), "what was not saved is still there")

	testkit.send(&k, "gg0gr")
	testing.expect(t, wait(&k, shows, "[references]"))
	testkit.send(&k, "ggj\r")
	testing.expect(t, wait(&k, shows, fmt.tprintf("%s/100%% é b.odin", dir)))
	testing.expect_value(t, cursor(&k)[0], 1)
	editor.open(&k.e, fmt.tprintf("%s/a.odin", dir))

	// Escape goes back to where it was asked.
	testkit.send(&k, "gg0gr")
	testing.expect(t, wait(&k, shows, "[references]"))
	testkit.send(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/a.odin", dir))

	testkit.send(&k, "2G$gr")
	expect_message(t, &k, "No references found")
}

@(test)
a_list_that_comes_while_something_is_typed_is_dropped :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-busy")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "a\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
capabilities = {"referencesProvider": True}
answers["textDocument/references"] = lambda p: [place("a.odin", 0)]
`)
	defer close_with(&k)
	testkit.send(&k, "gr:w ")
	testing.expect(t, wait(&k, says, "The answer about references came too late"))
	testing.expect(t, k.e.prompt.active)
	testing.expect_value(t, string(k.e.prompt.text[:]), "w ")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/a.odin", dir))
}

@(test)
a_huge_list_is_whole :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-huge")
	defer testkit.discard(dir)
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 10_000 do fmt.sbprintf(&b, "line %d\n", i)
	testkit.write(t, dir, "a.odin", strings.to_string(b))
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
capabilities = {"referencesProvider": True}
answers["textDocument/references"] = lambda p: [place("a.odin", i) for i in range(10000)]
`)
	defer close_with(&k)
	testkit.send(&k, "gr")
	testing.expect(t, wait(&k, shows, "[references]"))
	testkit.send(&k, "G\r")
	testing.expect_value(t, cursor(&k)[0], 9_999)
}

@(test)
symbols_of_a_file_and_of_the_project :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-symbols")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "a\nb\nc\nd\n")
	testkit.write(t, dir, "b.odin", "a\nb\nc\nd\n")
	testkit.write(t, dir, "c.odin", "")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
capabilities = {"documentSymbolProvider": True, "workspaceSymbolProvider": {"resolveProvider": False}}
answers["textDocument/documentSymbol"] = lambda p: [] if "c.odin" in p["textDocument"]["uri"] else [
    {"name": "Shape", "kind": 23, "range": span(0, 0), "selectionRange": span(1, 0), "children": [
        {"name": "area", "detail": "proc()\n-> f32", "kind": 6, "range": span(2, 0), "selectionRange": span(2, 0), "children": [
            {"name": "x", "kind": 99, "range": span(3, 0)}]}]},
    {"name": "", "kind": 1}, None]
answers["workspace/symbol"] = lambda p: [
    {"name": p["query"], "kind": 12, "containerName": "pkg", "location": place("b.odin", 2)},
    {"name": "no_range", "kind": 5, "location": {"uri": uri("b.odin")}}]
`)
	defer close_with(&k)
	testkit.send(&k, ":symbols\r")
	testing.expect(t, wait(&k, shows, "[symbols]"))
	a, b := fmt.tprintf("%s/a.odin", dir), fmt.tprintf("%s/b.odin", dir)
	testing.expect_value(t, testkit.text(&k), fmt.tprintf("%s:2: struct Shape\n%s:3:   method area proc() -> f32\n%s:4:     symbol x", a, a, a))
	testkit.send(&k, "jj\r")
	testing.expect_value(t, k.e.current.path, a)
	testing.expect_value(t, cursor(&k), [2]int{3, 0})

	// A list has no server of its own: the one asked last is meant.
	testkit.send(&k, ":symbols\r")
	testing.expect(t, wait(&k, shows, "[symbols]"))
	testkit.send(&k, ":symbols say \"hi\"\r")
	expect_message(t, &k, "2 symbols")
	testing.expect_value(t, testkit.text(&k), fmt.tprintf("%s:3: function say \"hi\" (pkg)\n%s:1: class no_range", b, b))
	testkit.send(&k, "\r")
	testing.expect(t, wait(&k, shows, b))
	testing.expect_value(t, cursor(&k), [2]int{2, 0})

	editor.open(&k.e, fmt.tprintf("%s/c.odin", dir))
	testing.expect(t, wait(&k, logged, in_log(dir, "fake", "c.odin")))
	testkit.send(&k, ":symbols\r")
	expect_message(t, &k, "No symbols found")
}

@(test)
names_in_the_working_directory_are_short :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-short")
	defer testkit.discard(dir)
	before, err := os.get_working_directory(context.temp_allocator)
	testing.expect(t, err == nil)
	defer os.set_working_directory(before)
	testkit.write(t, dir, "a.odin", "name\n")
	testing.expect(t, os.set_working_directory(dir) == nil)
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
capabilities = {"referencesProvider": True}
answers["textDocument/references"] = lambda p: [place("a.odin", 0)]
`)
	defer close_with(&k)
	testkit.send(&k, "gr")
	testing.expect(t, wait(&k, shows, "[references]"))
	testing.expect_value(t, testkit.text(&k), "a.odin:1: name")
	testkit.send(&k, "\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/a.odin", dir))
}

@(test)
a_definition_is_found_to_the_column :: proc(t: ^testing.T) {
	for encoding in ([]string{"utf-16", "utf-8"}) {
		dir := testkit.scratch(t, fmt.tprintf("lsp-column-%s", encoding))
		defer testkit.discard(dir)
		testkit.write(t, dir, "a.odin", "🚀é name\n")
		testkit.write(t, dir, "b.odin", "x\nproc 🚀é name\n")
		k: testkit.Kit
		// Columns count 🚀é as 3 units in UTF-16 and 6 in UTF-8.
		open_with(t, &k, dir, "a.odin", fmt.tprintf(`
encoding = "%s"
wide = 3 if encoding == "utf-16" else 6
capabilities = {{"positionEncoding": encoding, "definitionProvider": True}}
def find(p):
    if p["position"] == {{"line": 0, "character": wide + 1}}: return [place("b.odin", 1, 5 + wide + 1, 5 + wide + 5)]
    if p["position"]["line"] == 1: return {{"targetUri": uri("a.odin"), "targetRange": span(0, wide + 1, wide + 2)}}
answers["textDocument/definition"] = find
`, encoding))
		defer close_with(&k)
		testkit.send(&k, "$bgd")
		testing.expect(t, wait(&k, shows, fmt.tprintf("%s/b.odin", dir)), encoding)
		testing.expect_value(t, cursor(&k), [2]int{1, 12})
		testing.expect(t, wait(&k, logged, in_log(dir, "fake", `b.odin", "languageId"`)))
		// The way back is open already.
		testkit.send(&k, "gd")
		testing.expect(t, wait(&k, shows, fmt.tprintf("%s/a.odin", dir)), encoding)
		testing.expect_value(t, cursor(&k), [2]int{0, 7})
		testkit.send(&k, "0gd")
		expect_message(t, &k, "No definition found")
	}
}

@(test)
lists_lead_to_the_column :: proc(t: ^testing.T) {
	for encoding in ([]string{"utf-16", "utf-8"}) {
		dir := testkit.scratch(t, fmt.tprintf("lsp-list-column-%s", encoding))
		defer testkit.discard(dir)
		testkit.write(t, dir, "a.odin", "🚀é name name\nx\n")
		testkit.write(t, dir, "b.odin", "x\nproc 🚀é name\n")
		k: testkit.Kit
		// Columns count 🚀é as 3 units in UTF-16 and 6 in UTF-8.
		open_with(t, &k, dir, "a.odin", fmt.tprintf(`
encoding = "%s"
wide = 3 if encoding == "utf-16" else 6
capabilities = {{"positionEncoding": encoding, "referencesProvider": True, "documentSymbolProvider": True, "workspaceSymbolProvider": True}}
near, far = place("a.odin", 0, wide + 6, wide + 10), place("b.odin", 1, 5 + wide + 1, 5 + wide + 5)
answers["textDocument/references"] = lambda p: [far, near]
answers["textDocument/documentSymbol"] = lambda p: [{{"name": "name", "kind": 12, "location": near}}]
answers["workspace/symbol"] = lambda p: [{{"name": "name", "kind": 12, "location": far}}]
def told(method, params):
    if method != "initialized": return
    report(uri("b.odin"), {{"range": far["range"], "severity": 2, "message": "far off"}})
    report(uri("a.odin"), {{"range": near["range"], "severity": 1, "message": "near by"}})
`, encoding))
		defer close_with(&k)
		a, b := fmt.tprintf("%s/a.odin", dir), fmt.tprintf("%s/b.odin", dir)
		testing.expect(t, wait(&k, notes, "near by"))
		lands :: proc(t: ^testing.T, k: ^testkit.Kit, keys, path: string, at: [2]int, loc := #caller_location) {
			testkit.send(k, keys)
			testing.expectf(t, wait(k, shows, path, 5 * time.Second), "%s is shown, and %q said", k.e.current.path, k.e.message.text, loc = loc)
			testing.expect_value(t, cursor(k), at, loc = loc)
		}

		// b.odin is read from disk for this, as nobody has opened it. Enter does
		// not get ahead of that.
		lands(t, &k, ":lsp-diag\rj\r", b, {1, 12})
		lands(t, &k, "[q", a, {0, 12})
		lands(t, &k, "gr", "[references]", {0, 0})
		lands(t, &k, "\r", a, {0, 12})
		lands(t, &k, "]q", b, {1, 12})
		lands(t, &k, fmt.tprintf(":b %s\r", a), a, {0, 12})
		lands(t, &k, "0:symbols\r", "[symbols]", {0, 0})
		lands(t, &k, "\r", a, {0, 12})
		lands(t, &k, ":symbols name\r", "[symbols]", {0, 0})
		lands(t, &k, "\r", b, {1, 12})

		// The line is shorter now than the place says.
		testkit.send(&k, "0D")
		lands(t, &k, ":b [symbols]\r", "[symbols]", {0, 0})
		lands(t, &k, "\r", b, {1, 0})
	}
}

@(test)
diagnostics_are_gone_through_one_by_one :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-jumps")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "one two\nmissing\nlast")
	testkit.write(t, dir, "b.odin", "x\ny\n")
	testkit.write(t, dir, "clean.odin", "x\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
def told(method, params):
    if method != "initialized": return
    report(uri("b.odin"), problem(1, 0, 1, "a hint", 4), problem(0, 0, 1, "far error\nand more"))
    report(uri("a.odin"), problem(99, 0, 1, "past the end", 3), problem(1, 7, 7, "expected ;"), problem(0, 4, 7, "odd\n  name", 2),
           problem(0, 4, 5, "undefined"), problem(1, 7, 8, "again", 2))
`)
	defer close_with(&k)
	testing.expect(t, wait(&k, notes, "expected ;"))
	step :: proc(t: ^testing.T, k: ^testkit.Kit, keys: string, at: [2]int, message: string, loc := #caller_location) {
		testkit.send(k, keys)
		testing.expect_value(t, cursor(k), at, loc = loc)
		testing.expect_value(t, k.e.message.text, message, loc = loc)
	}
	step(t, &k, "]d", {0, 4}, "error: undefined (and 1 more here)")
	step(t, &k, "]d", {1, 6}, "error: expected ; (and 1 more here)")
	step(t, &k, "]d", {2, 0}, "info: past the end")
	step(t, &k, "]d", {2, 0}, "No diagnostic below")
	step(t, &k, "2[d", {0, 4}, "error: undefined (and 1 more here)")
	step(t, &k, "[d", {0, 4}, "No diagnostic above")
	step(t, &k, "gg9]d", {2, 0}, "info: past the end")
	step(t, &k, ":lsp-diag-next x\r", {2, 0}, "Not a count: x")

	// All files, also those that are not open, errors first.
	testkit.send(&k, ":lsp-diag\r")
	testing.expect_value(t, k.e.current.path, "[diagnostics]")
	testing.expect_value(t, k.e.message.text, "7 diagnostics, 3 errors")
	a, b := fmt.tprintf("%s/a.odin", dir), fmt.tprintf("%s/b.odin", dir)
	testing.expect_value(t, testkit.text(&k), fmt.tprintf(
		"%s:1: [ERROR] undefined\n%s:2: [ERROR] expected ;\n%s:1: [ERROR] far error and more\n%s:1: [WARN] odd name\n%s:2: [WARN] again\n%s:100: [INFO] past the end\n%s:2: [HINT] a hint",
		a, a, b, a, a, a, b,
	))
	testing.expect(t, k.e.current.source.list)
	testkit.send(&k, "G\r")
	testing.expect(t, wait(&k, shows, b))
	testing.expect_value(t, cursor(&k), [2]int{1, 0})
	testing.expect(t, wait(&k, notes, "a hint"), "it is shown there too")

	clean := fmt.tprintf("%s/clean.odin", dir)
	editor.open(&k.e, clean)
	testing.expect(t, wait(&k, shows, clean))
	testkit.send(&k, "]d")
	testing.expect_value(t, k.e.message.text, "No diagnostics in this file")
	testkit.send(&k, ":lsp-stop\r:lsp-diag\r")
	testing.expect_value(t, k.e.message.text, "No diagnostics")
}

@(test)
no_diagnostic_is_left_out_of_the_list :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-many")
	defer testkit.discard(dir)
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 1000 do strings.write_string(&b, "line\n")
	testkit.write(t, dir, "a.odin", strings.to_string(b))
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", `
def told(method, params):
    if method == "initialized": report(uri("a.odin"), *[problem(i, 0, 1, f"w{i}", 2) for i in range(999)], problem(999, 0, 1, "the error"))
`)
	defer close_with(&k)
	testing.expect(t, wait(&k, notes, "the error"), "errors are shown before anything else")
	testkit.send(&k, "999]d")
	testing.expect_value(t, k.e.message.text, "error: the error")
	testkit.send(&k, ":lsp-diag\r")
	testing.expect_value(t, k.e.message.text, "1000 diagnostics, 1 errors")
	testing.expect(t, strings.has_suffix(testkit.text(&k), "[WARN] w998"))
}
