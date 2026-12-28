package agent_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
undo_all :: proc(s: ^Stage) -> string {
	testkit.send(s, ":agent-undo\r")
	plan := till_asked(s)
	testkit.send(s, "y")
	till_says(s, "Took back changes in")
	return plan
}

// is_named tells whether name is in dir with this very spelling.
@(private = "file")
is_named :: proc(dir, name: string) -> bool {
	entries, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
	for entry in entries do if entry.name == name do return true
	return false
}

@(test)
a_file_moved_out_from_beside_ignored_ones_comes_back :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-beside", `
import subprocess
def turn(text):
    subprocess.run(["git", "mv", "b/m.py", "n.py"], check=True)
    os.remove("c/new.py"); put("d/made.py", "agent\n")
    os.remove("build/kept"); put("build/out", "agent\n")
    return "end_turn"
`)
	defer end(&s)
	for dir in ([?]string{"b", "c", "d", "build"}) {
		os.make_directory(dir)
		testkit.write(t, s.dir, fmt.tprintf("%s/.DS_Store", dir), "j")
	}
	testkit.write(t, s.dir, ".gitignore", ".DS_Store\nbuild/\n")
	testkit.write(t, s.dir, "b/m.py", "code\n")
	testkit.write(t, s.dir, "build/kept", "kept\n")
	git(&s, "add", ".")
	git(&s, "add", "-f", "build/kept")
	git(&s, "commit", "-qm", "x")
	testkit.write(t, s.dir, "c/new.py", "never committed\n")
	say(&s, "go")
	over(&s)
	has(&s, words(talk(&s)), "[5 files changed.")
	has_not(&s, words(talk(&s)), "not covered")
	has_not(&s, undo_all(&s), "build/out")
	for pair in ([?][2]string{
		{"n.py", "<none>"}, {"b/m.py", "code\n"}, {"c/new.py", "never committed\n"}, {"d/made.py", "<none>"},
		{"build/kept", "kept\n"}, {"build/out", "agent\n"}, // not covered
	}) {
		testing.expect_value(t, testkit.content(s.dir, pair[0]), pair[1])
	}
}

@(test)
a_name_in_other_case_comes_back :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-case", `
import subprocess
def turn(text):
    subprocess.run(["git", "mv", "Foo.txt", "foo.txt"], check=True)
    os.rename("Notes.txt", "notes.txt"); put("notes.txt", "agent\n")
    os.rename("Dir", "dir")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, ".gitignore", "*.log\n")
	testkit.write(t, s.dir, "Foo.txt", "foo\n")
	git(&s, "add", ".")
	git(&s, "commit", "-qm", "x")
	testkit.write(t, s.dir, "Notes.txt", "never committed\n")
	os.make_directory("Dir")
	testkit.write(t, s.dir, "Dir/a", "never committed\n")
	testkit.write(t, s.dir, "Dir/b.log", "ignored\n") // so the directory never gets empty
	say(&s, "go")
	over(&s)
	has(&s, words(talk(&s)), "[6 files changed.")

	// Only one of the two names: the only copy would go.
	for name in ([?]string{"created foo", "deleted Foo"}) {
		testkit.send(&s, ":agent-review\r")
		till_shown(&s, "agent://demo/review/1")
		testkit.send(&s, fmt.tprintf("gg/%s\r3dd:w\r", name))
		till_says(&s, "take back both or neither. Nothing was taken back")
		testing.expect(t, is_named(s.dir, "foo.txt"))
		testing.expect_value(t, testkit.content(s.dir, "foo.txt"), "foo\n")
	}

	undo_all(&s)
	for pair in ([?][2]string{{"Foo.txt", "foo\n"}, {"Notes.txt", "never committed\n"}, {"Dir/a", "never committed\n"}, {"Dir/b.log", "ignored\n"}}) {
		testing.expect_value(t, testkit.content(s.dir, pair[0]), pair[1])
	}
	for name in ([?]string{"Foo.txt", "Notes.txt", "Dir"}) do testing.expect(t, is_named(s.dir, name), name)
}

@(test)
names_in_other_case_stay_when_the_undo_fails :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-case-half", `
def turn(text): os.rename("Dir", "dir"); put("shut/z.txt", "agent\n"); return "end_turn"
`)
	defer end(&s)
	os.make_directory("Dir")
	os.make_directory("shut")
	testkit.write(t, s.dir, "Dir/a", "a\n")
	testkit.write(t, s.dir, "shut/z.txt", "z\n")
	say(&s, "go")
	over(&s)
	posix.chmod("shut", {.IRUSR, .IXUSR})
	defer posix.chmod("shut", {.IRUSR, .IWUSR, .IXUSR})
	testkit.send(&s, ":agent-undo\r")
	till_asked(&s)
	testkit.send(&s, "y")
	till_says(&s, "Nothing was taken back")
	testing.expect(t, is_named(s.dir, "dir"), "the directory has another name")
	testing.expect_value(t, testkit.content(s.dir, "dir/a"), "a\n")
	testing.expect_value(t, testkit.content(s.dir, "shut/z.txt"), "agent\n")
}

@(test)
what_is_new_and_not_covered_is_named :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-names", `
def turn(text):
    if text == "one":
        put("odd\nname", "x"); put("made.log", "x")
        with open("big", "wb") as f: f.truncate(65 << 20)
    else: put("Icon\r", "x"); put("a.txt", "agent\n")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, ".gitignore", "*.log\n")
	say(&s, "one")
	over(&s)
	text := words(talk(&s))
	has(&s, text, "[not covered by the snapshot: big: new, but it is larger than 64 MiB]")
	has(&s, text, "name: new, but its name has a line break]")
	has_not(&s, text, "made.log")

	os.remove("big")
	say(&s, "two")
	till(&s, "[1 file changed.")
	over(&s)
	text = words(talk(&s))
	has(&s, text, "[not covered by the snapshot: Icon<U+000D>: new, but its name has a line break]")
	has_not(&s, text, "cannot be told")
	testing.expect_value(t, strings.count(text, "name: new"), 1)
}

@(test)
enter_finds_the_line_whatever_ends_it :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-crlf", `
def turn(text):
    for name, end in (("lf", "\n"), ("cr", "\r\n")): put(name, "".join(("nine" + name if i == 9 else str(i)) + end for i in range(1, 20)))
    return "end_turn"
`)
	defer end(&s)
	ends := [?][2]string{{"lf", "\n"}, {"cr", "\r\n"}}
	for pair in ends {
		text, _ := strings.replace_all(numbered(19), "\n", pair[1], context.temp_allocator)
		testkit.write(t, s.dir, pair[0], text)
	}
	say(&s, "go")
	over(&s)
	for pair in ends {
		testkit.send(&s, ":agent-review\r")
		till_shown(&s, "agent://demo/review/1")
		testkit.send(&s, fmt.tprintf("gg/+nine%s\r\r", pair[0]))
		if !till_shown(&s, fmt.tprintf("%s/%s", s.dir, pair[0])) do continue
		testing.expect_value(t, s.e.current.view.cursor, 8 * (1 + len(pair[1])))
	}
}

@(test)
only_so_many_lines_of_a_review_are_colored :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-colors", `
def turn(text): put("long", "x\n" * 100100); return "end_turn"
`)
	defer end(&s)
	say(&s, "go")
	over(&s)
	testkit.send(&s, ":agent-review\r")
	till_shown(&s, "agent://demo/review/1")
	testing.expect(t, strings.count(words(s.e.current), "\n+x") == 100_100, "it is shown as a whole")
	for layer in s.e.current.layers do if layer.name == "agent-review" {
		testing.expectf(t, len(layer.spans) > 99_000 && len(layer.spans) <= 100_000, "%d spans", len(layer.spans))
		return
	}
	testing.expect(t, false, "it has no colors")
}

// change_in replaces old in the document at path and saves it, with a yes.
@(private = "file")
change_in :: proc(s: ^Stage, path, old, new: string, loc := #caller_location) {
	if s.e.current.path != path do editor.open(&s.e, path)
	if !till_shown(s, path, loc) do return
	at := strings.index(words(s.e.current), old)
	if !testing.expectf(s.t, at >= 0, "no %q in:\n%s", old, words(s.e.current), loc = loc) do return
	editor.insert(&s.e, at, at + len(old), new)
	testkit.send(s, ":w\r")
	till_asked(s, loc)
	testkit.send(s, "y")
	till_true(s, proc(s: ^Stage, _: string) -> bool {return !s.e.current.saving}, "saved", loc)
	testing.expect(s.t, !s.e.message.error, s.e.message.text, loc = loc)
}

@(test)
every_file_that_a_save_writes_is_named :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-saves", `
def turn(text): say("ready\n"); until("go"); put("other", "x"); return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "found.txt", "alpha\n")
	for name in ([?]string{"moved.txt", "back.txt"}) do testkit.write(t, s.dir, name, "text\n")
	git(&s, "add", ".")
	git(&s, "commit", "-qm", "x")
	testkit.write(t, s.dir, "back.txt", "edited\n")
	say(&s, "go")
	till(&s, "ready")

	testkit.send(&s, ":grep alpha\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(words(s.e.current), "found.txt:1: ")}, "the list")
	till_says(&s, "matches in") // the list cannot be saved before that
	change_in(&s, s.e.current.path, "found.txt:1: alpha", "found.txt:1: beta")
	change_in(&s, s.dir, "moved.txt", "named.txt")
	status := fmt.tprintf("git://status%s", s.dir)
	editor.open(&s.e, status)
	till_shown(&s, status)
	text := words(s.e.current)
	at := strings.index(text, "back.txt")
	if testing.expect(t, at > 0, text) {
		line := text[strings.last_index_byte(text[:at], '\n') + 1:]
		change_in(&s, status, line[:strings.index_byte(line, '\n') + 1], "")
	}
	testing.expect_value(t, testkit.content(s.dir, "found.txt"), "beta\n")
	testing.expect_value(t, testkit.content(s.dir, "back.txt"), "text\n")
	tell(&s, "go")
	over(&s)
	testkit.send(&s, ":agent-undo\r")
	plan := till_asked(&s)
	for name in ([?]string{"found.txt", "moved.txt", "named.txt", "back.txt"}) do has(&s, plan, fmt.tprintf("\n  %s/%s\n", s.dir, name))
	testkit.send(&s, "n")
}

@(test)
a_switch_of_the_branch_names_the_repository :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-switch", `
def turn(text): say("ready\n"); until("go"); put("other", "x"); return "end_turn"
`)
	defer end(&s)
	git(&s, "commit", "-qm", "x", "--allow-empty")
	git(&s, "branch", "side")
	say(&s, "go")
	till(&s, "ready")
	branches := fmt.tprintf("git://branches%s", s.dir)
	editor.open(&s.e, branches)
	till_shown(&s, branches)
	old := words(s.e.current)
	new, _ := strings.replace(old, "* main", "  main", 1, context.temp_allocator)
	new, _ = strings.replace(new, "  side", "* side", 1, context.temp_allocator)
	change_in(&s, branches, old, new)
	testing.expect_value(t, git(&s, "branch", "--show-current"), "side\n")
	tell(&s, "go")
	over(&s)
	testkit.send(&s, ":agent-undo\r")
	has(&s, till_asked(&s), fmt.tprintf("\n  %s\n", s.dir))
	testkit.send(&s, "n")
}
