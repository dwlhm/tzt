package lsp_tests

// Changes to several files at once: each of them, or none.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:disk"
import "tzt:editor"
import "tzt:testkit"

// The server finds "target" in the text it was given, and on disk in files it
// was given nothing of.
@(private = "file")
RENAMES :: `
import re
capabilities = {"renameProvider": True, "codeActionProvider": True}
texts, versions = {}, {}
def told(method, p):
    about = p.get("textDocument", {})
    where = about.get("uri")
    if method == "textDocument/didOpen": texts[where], versions[where] = about["text"], about["version"]
    if method == "textDocument/didChange": texts[where], versions[where] = p["contentChanges"][0]["text"], about["version"]
    if method == "textDocument/didClose": texts.pop(where)
def edits(path, new):
    text = texts.get(uri(path))
    if text is None: text = open(f"{here}/{path}").read()
    return [{"range": span(i, m.start(), m.end()), "newText": new} for i, line in enumerate(text.split("\n")) for m in re.finditer("target", line)]
def changes(files, new): return {"changes": {uri(f): edits(f, new) for f in files}}
answers["textDocument/rename"] = lambda p: changes(["a.odin", "b.odin"], p["newName"])
`

@(private = "file")
A :: "target :: 1\nother\n"

@(private = "file")
B :: "first\nuse(target)\nthe last line\n"

@(private = "file")
start :: proc(t: ^testing.T, k: ^testkit.Kit, dir: string, script := "") {
	testkit.write(t, dir, "a.odin", A)
	testkit.write(t, dir, "b.odin", B)
	open_with(t, k, dir, "a.odin", fmt.tprintf("%s%s", RENAMES, script))
}

@(private = "file")
asks :: proc(k: ^testkit.Kit, _: string) -> bool {
	return k.e.consent.active
}

// settled waits for a save to end, one way or another.
@(private = "file")
settled :: proc(k: ^testkit.Kit, _: string) -> bool {
	return !k.e.current.saving
}

@(private = "file")
plan :: proc(t: ^testing.T, k: ^testkit.Kit, keys: string, name := "[rename]", loc := #caller_location) {
	testkit.send(k, keys)
	testing.expectf(t, wait(k, shows, name, 5 * time.Second), "no %s: %q", name, k.e.message.text, loc = loc)
}

// apply saves the plan in view and says yes.
@(private = "file")
apply :: proc(t: ^testing.T, k: ^testkit.Kit, loc := #caller_location) {
	testkit.send(k, ":w\r")
	testing.expect(t, wait(k, settled, ""), loc = loc)
	testing.expectf(t, k.e.consent.active, "it is not asked: %q", k.e.message.text, loc = loc)
	testkit.send(k, "y")
	expect_message(t, k, "Changed 2 files", loc)
}

@(private = "file")
refused :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) -> bool {
	testing.expect(t, wait(k, settled, ""), loc = loc)
	if !testing.expect(t, !k.e.consent.active, "nothing is asked", loc = loc) {
		testkit.send(k, "y") // shows what it would have done
		wait(k, settled, "")
	}
	return testing.expectf(t, k.e.message.error && strings.contains(k.e.message.text, want), "%q is said, not %q", want, k.e.message.text, loc = loc)
}

@(private = "file")
go_to :: proc(t: ^testing.T, k: ^testkit.Kit, dir, name: string, loc := #caller_location) {
	path := fmt.tprintf("%s/%s", dir, name)
	editor.open(&k.e, path)
	testing.expect(t, wait(k, shows, path), loc = loc)
	told := in_log(dir, "fake", fmt.tprintf(`textDocument/didOpen {{"textDocument": {{"uri": "file://%s"`, path))
	testing.expect(t, wait(k, logged, told), "the server knows it", loc = loc)
}

@(private = "file")
untouched :: proc(t: ^testing.T, dir: string, loc := #caller_location) {
	testing.expect_value(t, testkit.content(dir, "a.odin"), A, loc)
	testing.expect_value(t, testkit.content(dir, "b.odin"), B, loc)
}

@(test)
places_in_unsaved_text_are_not_written_to_disk :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-unsaved")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir)
	defer close_with(&k)
	go_to(t, &k, dir, "b.odin")
	testkit.send(&k, "Onew line\x1b")
	go_to(t, &k, dir, "a.odin")

	plan(t, &k, ":lsp-rename renamed\r")
	testkit.send(&k, ":w\r")
	stopped := refused(t, &k, "b.odin has unsaved changes")
	untouched(t, dir)
	if !stopped do return
	go_to(t, &k, dir, "b.odin")
	testing.expect_value(t, testkit.text(&k), "new line\nfirst\nuse(target)\nthe last line\n")

	// Once it is saved the places are right.
	testkit.send(&k, ":w\r")
	testing.expect(t, wait(&k, settled, ""))
	testkit.send(&k, ":b [rename]\r")
	apply(t, &k)
	testing.expect_value(t, testkit.content(dir, "a.odin"), "renamed :: 1\nother\n")
	testing.expect_value(t, testkit.content(dir, "b.odin"), "new line\nfirst\nuse(renamed)\nthe last line\n")
}

@(test)
a_rename_shows_in_the_open_buffers :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-rename-open")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir)
	defer close_with(&k)
	go_to(t, &k, dir, "b.odin")
	testkit.send(&k, "G")
	go_to(t, &k, dir, "a.odin")
	plan(t, &k, ":lsp-rename renamed\r")
	testing.expect_value(t, testkit.text(&k), fmt.tprintf("%s/a.odin (1 edits)\n%s/b.odin (1 edits)", dir, dir))
	untouched(t, dir)
	told := make([dynamic]string, context.temp_allocator)
	editor.add_hook(&k.e, {
		on_write = proc(_: ^editor.Editor, data: rawptr, paths: []string) {
			for path in paths do append((^[dynamic]string)(data), strings.clone(path, context.temp_allocator))
		},
		data = &told,
	})
	apply(t, &k)
	testing.expect_value(t, strings.join(told[:], " ", context.temp_allocator), fmt.tprintf("%s/a.odin %s/b.odin", dir, dir))
	testkit.send(&k, ":w\r")
	refused(t, &k, "applied already")

	testing.expect(t, wait(&k, proc(k: ^testkit.Kit, _: string) -> bool {
		for d in k.e.documents do if strings.has_suffix(d.path, ".odin") && editor.modified(d) do return false
		return k.e.jobs.running <= 1 // the server
	}, ""))
	go_to(t, &k, dir, "b.odin")
	testing.expect_value(t, testkit.text(&k), "first\nuse(renamed)\nthe last line\n")
	testing.expect_value(t, cursor(&k)[0], 2)
	testing.expect(t, !editor.modified(k.e.current))
	testkit.send(&k, "u")
	testing.expect_value(t, testkit.text(&k), B)
	go_to(t, &k, dir, "a.odin")
	testing.expect_value(t, testkit.text(&k), "renamed :: 1\nother\n")
}

@(test)
a_file_that_changed_since_stops_a_rename :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-rename-changed")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir)
	defer close_with(&k)
	plan(t, &k, ":lsp-rename renamed\r")

	// b.odin is not open here.
	testkit.write(t, dir, "b.odin", "above\nfirst\nuse(target)\n")
	testkit.send(&k, ":w\r")
	refused(t, &k, "b.odin was changed since: ask again; nothing was written")
	testing.expect_value(t, testkit.content(dir, "a.odin"), A)
	testing.expect_value(t, testkit.content(dir, "b.odin"), "above\nfirst\nuse(target)\n")

	testing.expect(t, os.remove(fmt.tprintf("%s/b.odin", dir)) == nil)
	testkit.send(&k, ":w\r")
	refused(t, &k, "b.odin: No such file")
	testing.expect_value(t, testkit.content(dir, "a.odin"), A)

	// a.odin is, and the buffer does not know of the change.
	testkit.write(t, dir, "b.odin", B)
	go_to(t, &k, dir, "a.odin")
	plan(t, &k, ":lsp-rename renamed\r")
	testkit.write(t, dir, "a.odin", "\ntarget :: 1\nother\n")
	testkit.send(&k, ":w\r")
	refused(t, &k, "a.odin on disk is not the text the server knows")
	testing.expect_value(t, testkit.content(dir, "a.odin"), "\ntarget :: 1\nother\n")
	testing.expect_value(t, testkit.content(dir, "b.odin"), B)
}

@(test)
a_file_that_changes_during_the_question_stops_a_rename :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-rename-asked")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir)
	defer close_with(&k)
	plan(t, &k, ":lsp-rename renamed\r")
	testkit.send(&k, ":w\r")
	testing.expect(t, wait(&k, asks, ""))
	testkit.write(t, dir, "b.odin", "use(target)\n")
	testkit.send(&k, "y")
	refused(t, &k, "b.odin was changed since")
	testing.expect_value(t, testkit.content(dir, "a.odin"), A)
	testing.expect_value(t, testkit.content(dir, "b.odin"), "use(target)\n")
}

// ask_with runs a rename to which the server answers something else, and
// expects that nothing comes of it.
@(private = "file")
ask_with :: proc(t: ^testing.T, name, answer, want: string, before := "", loc := #caller_location) {
	dir := testkit.scratch(t, name)
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir, fmt.tprintf("answers[\"textDocument/rename\"] = lambda p: %s\n", answer))
	defer close_with(&k)
	go_to(t, &k, dir, "b.odin", loc)
	go_to(t, &k, dir, "a.odin", loc)
	testkit.send(&k, ":lsp-rename renamed\r")
	if before != "" do testkit.send(&k, before)
	expect_message(t, &k, want, loc)
	testing.expect(t, k.e.message.error, loc = loc)
	testing.expect(t, strings.contains(k.e.message.text, "nothing was changed"), loc = loc)
	testing.expect(t, shows(&k, fmt.tprintf("%s/a.odin", dir)), "there is no plan", loc = loc)
	testing.expect_value(t, testkit.text(&k), A, loc)
	untouched(t, dir, loc)
}

@(test)
an_answer_about_an_older_text_is_refused :: proc(t: ^testing.T) {
	ask_with(
		t, "lsp-old-version",
		`{"documentChanges": [{"textDocument": {"uri": uri(f), "version": versions[uri(f)] - (f == "b.odin")}, "edits": edits(f, "x")} for f in ["a.odin", "b.odin"]]}`,
		"the text has changed since, ask again",
	)
	ask_with(
		t, "lsp-old-version-alone",
		`{"documentChanges": [{"textDocument": {"uri": uri("a.odin"), "version": versions[uri("a.odin")] + 1}, "edits": edits("a.odin", "x")}]}`,
		"the text has changed since, ask again",
	)
	// The server learns that b.odin is closed only after it has answered.
	ask_with(t, "lsp-closed-since", `[time.sleep(0.5), changes(["a.odin", "b.odin"], "x")][1]`, "the text has changed since, ask again", ":bd b.odin\r")
}

@(test)
what_cannot_be_done_whole_is_not_done :: proc(t: ^testing.T) {
	ask_with(
		t, "lsp-file-operations",
		`{"documentChanges": [{"textDocument": {"uri": uri("a.odin"), "version": None}, "edits": edits("a.odin", "x")}, {"kind": "rename", "oldUri": uri("b.odin"), "newUri": uri("c.odin")}]}`,
		"create, rename or delete files",
	)
	ask_with(t, "lsp-no-file", `{"changes": {uri("a.odin"): edits("a.odin", "x"), "jdt://x": edits("a.odin", "x")}}`, "no file")
	ask_with(t, "lsp-garbled", `{"changes": {uri("a.odin"): edits("a.odin", "x") + [{"range": 1}]}}`, "cannot be read")
	ask_with(t, "lsp-outside", `{"changes": {uri("a.odin"): [{"range": span(9, 0, 2), "newText": "x"}]}}`, "not in the text")
	ask_with(t, "lsp-overlap", `{"changes": {uri("a.odin"): [{"range": span(0, 0, 4), "newText": "x"}, {"range": span(0, 2, 6), "newText": "y"}]}}`, "overlap")
	ask_with(t, "lsp-missing", `{"changes": {uri(f): edits("a.odin", "x") for f in ["a.odin", "c.odin"]}}`, "c.odin: No such file")
}

@(test)
a_server_that_reads_the_disk_does_not_change_unsaved_text :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-no-sync")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir, `
capabilities["textDocumentSync"] = {"openClose": False, "change": 0}
answers["textDocument/rename"] = lambda p: changes(["a.odin"], p["newName"])
`)
	defer close_with(&k)
	testkit.send(&k, "Otarget above\x1b:lsp-rename renamed\r")
	expect_message(t, &k, "it does not know the unsaved changes, save them first; nothing was changed")
	testing.expect_value(t, testkit.text(&k), "target above\ntarget :: 1\nother\n")

	testkit.send(&k, ":w\r")
	testing.expect(t, wait(&k, settled, ""))
	testkit.send(&k, ":lsp-rename renamed\r")
	expect_message(t, &k, "Renamed (2 edits)")
	testing.expect_value(t, testkit.text(&k), "renamed above\nrenamed :: 1\nother\n")
}

@(test)
places_the_server_remembers_wrongly_are_refused :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-stale-index")
	defer testkit.discard(dir)
	k: testkit.Kit
	// It read b.odin when that had one line less.
	start(t, &k, dir, `
answers["textDocument/rename"] = lambda p: {"changes": {uri("a.odin"): edits("a.odin", p["newName"]), uri("b.odin"): [{"range": span(0, 0, 4), "newText": p["newName"]}]}}
`)
	defer close_with(&k)
	plan(t, &k, ":lsp-rename renamed\r")
	testkit.send(&k, ":w\r")
	refused(t, &k, "b.odin is not the text the server knows: there is no target at line 1; nothing was written")
	untouched(t, dir)
}

@(test)
a_code_action_for_several_files_is_a_plan_too :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-actions")
	defer testkit.discard(dir)
	k: testkit.Kit
	// Newer servers send both forms; only one of them counts.
	start(t, &k, dir, `
answers["textDocument/codeAction"] = lambda p: [
    {"title": "Only here", "edit": {"changes": {uri("a.odin"): [{"range": {"start": span(1, 0)["start"], "end": span(2, 0)["start"]}, "newText": ""}]}}},
    {"title": "Move it", "edit": {
        "changes": changes(["a.odin", "b.odin"], "wrong")["changes"],
        "documentChanges": [{"textDocument": {"uri": uri(f), "version": None}, "edits": edits(f, "moved") * 2} for f in ["b.odin", "a.odin"]]}},
    {"title": "Command", "command": {"command": "x"}}]
`)
	defer close_with(&k)
	plan(t, &k, "ga", "[actions]")
	testing.expect_value(t, testkit.text(&k), "1  Only here\n2  Move it")
	plan(t, &k, "j\r", "[fix]")
	untouched(t, dir)
	apply(t, &k)
	testing.expect_value(t, testkit.content(dir, "a.odin"), "moved :: 1\nother\n")
	testing.expect_value(t, testkit.content(dir, "b.odin"), "first\nuse(moved)\nthe last line\n")

	// In a.odin alone it is done at once, to the end of the text.
	go_to(t, &k, dir, "a.odin")
	testing.expect(t, wait(&k, proc(k: ^testkit.Kit, want: string) -> bool {return testkit.text(k) == want}, "moved :: 1\nother\n"))
	testkit.send(&k, "ga") // the other action finds nothing to do any more
	expect_message(t, &k, "Applied: Only here (1 edits)")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/a.odin", dir))
	testing.expect_value(t, testkit.text(&k), "moved :: 1\n")
	testing.expect_value(t, testkit.content(dir, "a.odin"), "moved :: 1\nother\n")
}

@(test)
links_stay_and_what_cannot_be_written_stops_it_all :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-rename-links")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir)
	defer close_with(&k)
	real, link := fmt.tprintf("%s/real.odin", dir), fmt.tprintf("%s/b.odin", dir)
	testing.expect(t, os.rename(link, real) == nil)
	testing.expect(t, posix.symlink(disk.c_path(real), disk.c_path(link)) == .OK)

	plan(t, &k, ":lsp-rename renamed\r")
	testing.expect(t, posix.chmod(disk.c_path(real), {.IRUSR}) == .OK)
	testkit.send(&k, ":w\r")
	refused(t, &k, "b.odin: Permission denied")
	untouched(t, dir)
	testing.expect(t, posix.chmod(disk.c_path(real), {.IRUSR, .IWUSR}) == .OK)
	apply(t, &k)
	testing.expect_value(t, testkit.content(dir, "real.odin"), "first\nuse(renamed)\nthe last line\n")
	info, _ := disk.look(link)
	testing.expect(t, posix.S_ISLNK(info.st_mode))
}
