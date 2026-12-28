package lsp_tests

// Snippets from a server and from the person's own files.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
SERVER :: `
capabilities = {"completionProvider": {"triggerCharacters": ["."]}}
def item(label, text, a=0, b=2, **more): return {"label": label, "insertTextFormat": 2, "textEdit": {"range": span(0, a, b), "newText": text}, **more}
answers["textDocument/completion"] = lambda p: [
    item("call(a, b)", "call(${1:a}, ${2:b})$0", filterText="call"),
    {"label": "cab", "insertTextFormat": 2, "insertText": "cab"},
    {"label": "case", "insertTextFormat": 2, "insertText": "case $1:"},
    item("cat", "elsewhere($1)", a=1, insertText="cat"),
    {"label": "car $x", "insertText": "car $x"}]
`

@(private = "file")
pops_up :: proc(k: ^testkit.Kit, _: string) -> bool {
	return k.e.popup.active
}

@(test)
a_server_completes_with_snippets :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-snippets")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", SERVER)
	defer close_with(&k)
	testing.expect(t, strings.contains(testkit.content(dir, "fake.log"), `"snippetSupport": true`))

	// While typing: Tab takes the choice, and then goes through the snippet.
	testkit.send(&k, "ica")
	testing.expect(t, wait(&k, pops_up, ""))
	testing.expect_value(t, strings.join(k.e.popup.items[:], "|", context.temp_allocator), "call …|cab|case …|cat|car $x")
	testkit.send(&k, "\tx\ty\t;\x1b")
	testing.expect_value(t, testkit.text(&k), "call(x, y);\n")
	testkit.send(&k, "u")
	testing.expect_value(t, testkit.text(&k), "\n")

	// Going through them types names only, until Enter.
	testkit.send(&k, "ica\x0e")
	testing.expect(t, wait(&k, pops_up, ""))
	testing.expect_value(t, testkit.text(&k), "call\n")
	testkit.send(&k, "\x0e\x0e")
	testing.expect_value(t, testkit.text(&k), "case\n")
	testkit.send(&k, "\rz\x1b")
	testing.expect_value(t, testkit.text(&k), "case z:\n")
	testkit.send(&k, "u")

	// What is plain stays as it is, with a $ too.
	testkit.send(&k, "ica")
	testing.expect(t, wait(&k, pops_up, ""))
	testkit.send(&k, "\x1b[A\t\x1b")
	testing.expect_value(t, testkit.text(&k), "car $x\n")
}

// with_snippets makes dir the place of the configuration.
@(private = "file")
with_snippets :: proc(t: ^testing.T, name, file, content: string) -> (dir, before: string) {
	dir = testkit.scratch(t, name)
	os.make_directory_all(fmt.tprintf("%s/tzt/snippets", dir))
	testkit.write(t, dir, fmt.tprintf("tzt/snippets/%s", file), content)
	before = os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	os.set_env("XDG_CONFIG_HOME", dir)
	return
}

@(test)
own_snippets_expand :: proc(t: ^testing.T) {
	dir, before := with_snippets(t, "lsp-own-snippets", "go.json", `// comments are fine
{
	"If": {"prefix": "iff", "body": ["if $1 {", "\t$0", "}"], "description": "if"},
	"Two": {"prefix": ["pr", "#p"], "body": "print($1)"}, /* and so
	are commas */
}
`)
	defer testkit.discard(dir)
	defer os.set_env("XDG_CONFIG_HOME", before)
	testkit.write(t, dir, "a.go", "\n")
	testkit.write(t, dir, "b.rs", "\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a.go", dir))
	for c in ([][2]string{
		{"iiff\ta\tb\x1b", "if a {\n\tb\n}\n"}, // Tab before the popup is there
		{"ix #p\ty\x1b", "x print(y)\n"},
		{"ixpr\t.\x1b", "xpr\t.\n"}, // in a word it is none
		{"iother\t.\x1b", "other\t.\n"},
		{"i\t.\x1b", "\t.\n"},
		{"iif\x0e\x1b", "if  {\n\t\n}\n"}, // the only choice there is
		{"iiffy x if\x0e\x1b", "iffy x iff\n"}, // its name, until it is taken
		{"iiffy x if\x0e\tq\x1b", "iffy x if q {\n\t\n}\n"},
		{"ipr\ta\x1bA pr\tb\x1b", "print(a) print(b)\n"},
	}) {
		testkit.press(&k, c[0])
		testing.expectf(t, testkit.text(&k) == c[1], "%q: %q, not %q", c[0], testkit.text(&k), c[1])
		testkit.press(&k, "uuu")
		testing.expect_value(t, testkit.text(&k), "\n")
	}

	// The popup offers them, also when the word is whole.
	testkit.press(&k, "ipr")
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.popup.active)
	testing.expect_value(t, k.e.popup.items[0], "pr …")
	testkit.press(&k, "\tz\t!\x1b")
	testing.expect_value(t, testkit.text(&k), "print(z)!\n")
	testkit.press(&k, "u")

	// One taken inside another ends the outer one: Tab then leaves the inner.
	testkit.press(&k, "ipr\tpr")
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.popup.active)
	testkit.press(&k, "\tz\t.\x1b")
	testing.expect_value(t, testkit.text(&k), "print(print(z).)\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "\n")

	// Another language has others, here none; a missing file is no problem.
	k.e.message.error = false
	testkit.open(&k, fmt.tprintf("%s/b.rs", dir))
	testkit.press(&k, "ipr\t\x1b")
	testing.expect_value(t, testkit.text(&k), "pr\t\n")
	testing.expect(t, !k.e.message.error)
}

@(test)
a_broken_snippet_file_says_where :: proc(t: ^testing.T) {
	dir, before := with_snippets(t, "lsp-broken-snippets", "go.json", "{}")
	defer testkit.discard(dir)
	defer os.set_env("XDG_CONFIG_HOME", before)
	testkit.write(t, dir, "a.go", "\n")
	path := fmt.tprintf("%s/tzt/snippets/go.json", dir)
	for c in ([][2]string{
		{"{\n\t\"a\": {\"prefix\" \"x\"}\n}\n", ":2:17: expected colon after key"},
		{"{\"a\": {\"prefix\": \"x\", \"body\": \"y\"}\n", ":2:1: "},
		{"[]", ":1:1: it is no object of snippets"},
		{"", ":1:1: "},
		{"{} x", ":1:4: "},
		{"{\n \"a\": {\"prefix\": \"x\"}}", ":2:2: \"a\" needs a prefix and a body"},
		{"{\"a\": {\"prefix\": \"x\", \"body\": [1]}}", ":1:2: \"a\" needs a prefix and a body"},
		{strings.repeat(" ", 1 << 20 + 1, context.temp_allocator), ": it is longer than 1024 KiB"},
	}) {
		testkit.write(t, dir, "tzt/snippets/go.json", c[0])
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.open(&k, fmt.tprintf("%s/a.go", dir))
		want := fmt.tprintf("Snippets %s%s", path, c[1])
		testing.expectf(t, k.e.message.error && strings.has_prefix(k.e.message.text, want), "%q: %q, not %q", c[0], k.e.message.text, want)
	}

	// Mended here, it counts at once.
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a.go", dir))
	testkit.open(&k, path)
	testkit.press(&k, ":set auto-pair off\rggdGi{\"a\": {\"prefix\": \"x\", \"body\": \"mended\"}}\x1b:w\r")
	testkit.open(&k, fmt.tprintf("%s/a.go", dir))
	testkit.press(&k, "ix\t\x1b")
	testing.expect_value(t, testkit.text(&k), "mended\n")
}
