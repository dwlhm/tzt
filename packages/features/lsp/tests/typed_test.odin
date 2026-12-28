package lsp_tests

// What a server types: it is repeated like what a person typed, and the cursor
// stays where it was.

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
SERVER :: `
capabilities = {"completionProvider": {}, "documentFormattingProvider": True}
answers["textDocument/completion"] = lambda p: [{"label": "call", "insertTextFormat": 2, "insertText": "call(${1:a}, ${2:b})$0"}] \
    if len(told_texts[-1].split("ca")) == 2 else [{"label": "word"}, {"label": "work"}]
answers["textDocument/formatting"] = lambda p: [
    {"range": span(0, 0, 4), "newText": ""},
    {"range": {"start": {"line": 1, "character": 0}, "end": {"line": 2, "character": 0}}, "newText": ""}]
told_texts = [""]
def told(method, params):
    if method == "textDocument/didChange": told_texts.append(params["contentChanges"][-1]["text"])
`

@(private = "file")
has :: proc(k: ^testkit.Kit, want: string) -> bool {
	return strings.contains(testkit.text(k), want)
}

// The answer comes after Ctrl-n, and is part of what . and macros repeat.
@(test)
dot_and_macros_type_the_answer_of_a_server :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-typed")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", SERVER)
	defer close_with(&k)
	k.e.options.auto_complete = .Manual

	testkit.send(&k, "qaiwo\x0e")
	testing.expect(t, wait(&k, has, "word"))
	testkit.send(&k, "\x0e;\x1bq")
	testing.expect_value(t, testkit.text(&k), "work;\n")
	testkit.send(&k, "o\x1b.")
	testing.expect_value(t, testkit.text(&k), "work;\n\n\n")
	testkit.send(&k, "@a")
	testing.expect_value(t, testkit.text(&k), "work;\n\nwork;\n")
	testkit.send(&k, ".")
	testing.expect_value(t, testkit.text(&k), "work;\n\nworkwork;;\n")

	// A snippet, and what was typed into it.
	testkit.send(&k, "ggdGica\x0e")
	testing.expect(t, wait(&k, has, "call("))
	testkit.send(&k, "x\ty\t!\x1b")
	testing.expect_value(t, testkit.text(&k), "call(x, y)!")
	testkit.send(&k, ".")
	testing.expect_value(t, testkit.text(&k), "call(x, y)call(x, y)!!")
}

@(test)
formatting_leaves_the_cursor_on_its_text :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-format-cursor")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "    one\n\ntwo three\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", SERVER)
	defer close_with(&k)
	testkit.send(&k, "Gw:fmt\r")
	testing.expect(t, wait(&k, says, "Formatted"))
	testing.expect_value(t, testkit.text(&k), "one\ntwo three\n")
	testing.expect_value(t, editor.word_at_cursor(k.e.current), "three")
}
