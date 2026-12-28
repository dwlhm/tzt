package lsp_tests

// Signature help: what the screen shows while the arguments of a call are typed.

import "core:strings"
import "core:testing"
import "core:time"
import "tzt:testkit"

// It finds the call around the cursor by itself, so moving matters.
@(private = "file")
CALLS :: `
text, slow = "", False
capabilities = {"signatureHelpProvider": {"triggerCharacters": ["(", ","]}, "completionProvider": {"triggerCharacters": ["."]}}
def told(method, params):
    global text
    if method == "textDocument/didOpen": text = params["textDocument"]["text"]
    if method == "textDocument/didChange": text = params["contentChanges"][0]["text"]
def help(p):
    before = text.split("\n")[p["position"]["line"]][:p["position"]["character"]]
    depth, commas = 0, 0
    for i in range(len(before) - 1, -1, -1):
        c = before[i]
        if c == ")": depth += 1
        elif c == "(" and depth: depth -= 1
        elif c == ",": commas += not depth
        elif c == "(":
            called = before[:i]
            break
    else: return None
    if called.endswith("bad"): return Exception("no such function")
    if called.endswith("wide"):
        names = [f"parameter_number_{i}: int" for i in range(9)]
        return {"signatures": [{"label": f"wide({', '.join(names)})", "parameters": [{"label": n} for n in names]}], "activeParameter": commas}
    return {"signatures": [{"label": "other()"}, {"label": "sum(é: int,\n\tn: int)", "parameters": [{"label": [4, 10]}, {"label": "n: int"}]}],
            "activeSignature": 1, "activeParameter": commas}
answers["textDocument/signatureHelp"] = help
answers["textDocument/completion"] = lambda p: [{"label": "alpha"}, {"label": "alpine"}, {"label": "also"}]
`

@(private = "file")
SUM :: "(2/2) sum(é: int, n: int)"

@(private = "file")
marked :: proc(k: ^testkit.Kit) -> string {
	return k.e.hint.text[k.e.hint.mark[0]:k.e.hint.mark[1]]
}

@(private = "file")
marks :: proc(k: ^testkit.Kit, want: string) -> bool {
	return k.e.hint.active && marked(k) == want
}

@(private = "file")
pops_up :: proc(k: ^testkit.Kit, _: string) -> bool {
	return k.e.popup.active
}

@(private = "file")
settled :: proc(k: ^testkit.Kit, _: string) -> bool {
	server := k.features.lsp.servers[0]
	return len(server.pending) == 0 && k.features.lsp.signature.document == nil
}

@(test)
the_argument_in_turn_stands_out :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-signature")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "first\nsecond\nthird\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", CALLS)
	defer close_with(&k)
	k.e.options.auto_pair = false // the calls here stay open

	testkit.send(&k, "jAsum(")
	testing.expect(t, wait(&k, marks, "é: int"))
	testing.expectf(t, strings.contains(testkit.row(&k, 0), SUM), "%q", testkit.row(&k, 0))
	testing.expect(t, strings.contains(testkit.row(&k, 1), "secondsum("), "the line itself stays readable")
	testkit.send(&k, "1, ")
	testing.expect(t, wait(&k, marks, "n: int"))

	// Going back into the first argument, without changing anything.
	testkit.send(&k, "\x1b[D\x1b[D\x1b[D")
	testing.expect(t, wait(&k, marks, "é: int"))
	testkit.send(&k, "\x1b[F")
	testing.expect(t, wait(&k, marks, "n: int"))

	// An inner call that ends gives way to the outer one, and that to nothing.
	testkit.send(&k, "sum(")
	testing.expect(t, wait(&k, marks, "é: int"))
	testkit.send(&k, ")")
	testing.expect(t, wait(&k, marks, "n: int"))
	testkit.send(&k, ")")
	testing.expect(t, wait(&k, hints, ""), "the call is left")
	testing.expect(t, !strings.contains(testkit.row(&k, 0), "sum"))

	// Before where it began is outside too, at once.
	testkit.send(&k, " sum(")
	testing.expect(t, wait(&k, marks, "é: int"))
	testkit.send(&k, "\x7f")
	testing.expect(t, !k.e.hint.active)

	testkit.send(&k, "(")
	testing.expect(t, wait(&k, marks, "é: int"))
	testkit.send(&k, "\x1b")
	testing.expect(t, !k.e.hint.active, "Escape ends it")
	testing.expect(t, wait(&k, settled, ""))
	testing.expect(t, !k.e.hint.active, "for good")
}

@(test)
signature_and_completion_live_together :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-both")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "1\n2\n3\n4\n5\n6\n7\n8\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", CALLS)
	defer close_with(&k)

	k.e.options.auto_pair = false // the call here stays open
	testkit.send(&k, "4GAsum(al")
	testing.expect(t, wait(&k, pops_up, "") && wait(&k, hints, "sum("))
	testing.expect(t, strings.contains(testkit.row(&k, 2), SUM))
	testing.expect(t, strings.contains(testkit.row(&k, 3), "4sum(al"))
	testing.expect(t, strings.contains(testkit.row(&k, 4), "alpha"))
	testing.expect(t, strings.contains(testkit.row(&k, 6), "also"))
	// Taking a choice keeps the help.
	testkit.send(&k, "\t")
	testing.expect_value(t, testkit.text(&k), "1\n2\n3\n4sum(alpha\n5\n6\n7\n8\n")
	testing.expect(t, !k.e.popup.active && k.e.hint.active)
	testkit.send(&k, ",al")
	testing.expect(t, wait(&k, pops_up, "") && wait(&k, marks, "n: int"))
	// Escape ends both.
	testkit.send(&k, "\x1b")
	testing.expect(t, !k.e.popup.active && !k.e.hint.active)
}

@(test)
signature_at_the_edges_of_the_screen :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-edges")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.odin", "1\n2\n3\n")
	k: testkit.Kit
	open_with(t, &k, dir, "a.odin", CALLS)
	defer close_with(&k)

	// On the first row it goes below, and the choices below that.
	testkit.send(&k, "Asum(al")
	testing.expect(t, wait(&k, pops_up, "") && wait(&k, hints, "sum("))
	testing.expect(t, strings.contains(testkit.row(&k, 0), "1sum(al"))
	testing.expect(t, strings.contains(testkit.row(&k, 1), SUM))
	testing.expect(t, strings.contains(testkit.row(&k, 2), "alpha"))

	// Of a long one the part in turn is shown.
	testkit.send(&k, "\x1bGowide(")
	testing.expect(t, wait(&k, marks, "parameter_number_0: int"))
	for _ in 0 ..< 6 do testkit.send(&k, "1,")
	testing.expect(t, wait(&k, marks, "parameter_number_6: int"))
	row := testkit.row(&k, 3 - 1)
	testing.expectf(t, strings.has_prefix(row, "…") && strings.contains(row, "parameter_number_6: int"), "%q", row)

	// A server that fails here is not worth a message.
	testkit.send(&k, "\x1bobad(")
	testing.expect(t, wait(&k, settled, ""))
	testing.expect_value(t, k.e.message.text, "")
	testing.expect(t, !k.e.hint.active)

	// Nothing waits once it is over.
	wait(&k, says, "nothing says this", 300 * time.Millisecond)
	testing.expect_value(t, k.e.jobs.running, 1) // the server itself
}
