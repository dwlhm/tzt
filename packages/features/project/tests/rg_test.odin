package project_tests

// :find and :grep with the real rg, and with a script in its place where the
// moment matters.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
Place :: struct {
	dir, before: string,
	k:           testkit.Kit,
}

@(private = "file")
enter :: proc(t: ^testing.T, p: ^Place, name: string) {
	p.before, _ = os.get_working_directory(context.temp_allocator)
	p.dir = testkit.scratch(t, name)
	posix.chdir(strings.clone_to_cstring(p.dir, context.temp_allocator))
	testkit.start(&p.k, columns = 200)
}

@(private = "file")
leave :: proc(p: ^Place) {
	testkit.stop(&p.k)
	posix.chdir(strings.clone_to_cstring(p.before, context.temp_allocator))
	testkit.discard(p.dir)
}

@(private = "file")
expect_list :: proc(t: ^testing.T, k: ^testkit.Kit, command: string, want: ..string, loc := #caller_location) {
	testkit.press(k, fmt.tprintf(":%s\r", command))
	testing.expectf(t, !k.e.message.error, "%s", k.e.message.text, loc = loc)
	testing.expect_value(t, testkit.text(k), strings.join(want, "\n", context.temp_allocator), loc)
}

@(private = "file")
expect_fail :: proc(t: ^testing.T, k: ^testkit.Kit, keys, message: string, loc := #caller_location) {
	testkit.press(k, keys)
	testing.expectf(t, k.e.message.error, "no error, but: %s", k.e.message.text, loc = loc)
	testing.expect_value(t, k.e.message.text, message, loc)
}

// save saves the list and answers the question; keys are typed before.
@(private = "file")
save :: proc(t: ^testing.T, k: ^testkit.Kit, keys: string, answer := "y", loc := #caller_location) {
	testkit.press(k, keys)
	testkit.press(k, ":w\r")
	testing.expectf(t, k.e.consent.active, "nothing asked: %s", k.e.message.text, loc = loc)
	testkit.press(k, answer)
}

@(private = "file")
mkdir :: proc(dir, name: string) {
	os.make_directory_all(fmt.tprintf("%s/%s", dir, name))
}

@(test)
the_same_files_for_all_three :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-ignore")
	defer leave(&p)
	k := &p.k
	mkdir(p.dir, "src/gen")
	mkdir(p.dir, ".github")
	testkit.write(t, p.dir, ".gitignore", "*.log\n/src/gen/\n!keep.log\n")
	for name in ([]string{"a.txt", "a.log", "keep.log", "src/b.txt", "src/gen/c.txt", ".github/ci.yml", "with space.txt"}) {
		testkit.write(t, p.dir, name, "word\n")
	}

	want := []string{".github/ci.yml", ".gitignore", "a.txt", "keep.log", "src/b.txt", "with space.txt"}
	expect_list(t, k, "find", ..want)
	testkit.press(k, ":pick\r")
	testing.expect_value(t, strings.join(k.e.popup.items[:], " | ", context.temp_allocator), strings.join(want, " | ", context.temp_allocator))
	testkit.press(k, "\x1b")
	expect_list(t, k, "grep word", ".github/ci.yml:1: word", "a.txt:1: word", "keep.log:1: word", "src/b.txt:1: word", "with space.txt:1: word")
	testing.expect_value(t, k.e.message.text, "5 matches in 5 files")

	// Only some places: paths, globs, both, and what a glob leaves out.
	expect_list(t, k, "grep word -- src", "src/b.txt:1: word")
	expect_list(t, k, "grep word -- *.txt !with*", "a.txt:1: word", "src/b.txt:1: word")
	expect_list(t, k, "grep word -- src .github *.yml", ".github/ci.yml:1: word")
	expect_list(t, k, "find b -- src", "src/b.txt")
	expect_list(t, k, "find -- .github", ".github/ci.yml")
	// A glob that names ignored files is the way to them.
	expect_list(t, k, "find -- *.log", "a.log", "keep.log")
	// A name is looked for as it is written, and a capital counts.
	expect_list(t, k, "find b.t", "src/b.txt")
	expect_fail(t, k, ":find B.t\r", "No matches for B.t")
}

@(test)
only_gitignore_says_what_is_skipped :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-build")
	defer leave(&p)
	k := &p.k
	for name in ([]string{"build", "node_modules", ".ruff_cache", "sub/.git"}) {
		mkdir(p.dir, name)
		testkit.write(t, p.dir, fmt.tprintf("%s/f", name), "word\n")
	}
	testkit.write(t, p.dir, ".git", "gitdir: /word\n") // a worktree has a file

	want := []string{".ruff_cache/f", "build/f", "node_modules/f"}
	expect_list(t, k, "find", ..want)
	testkit.press(k, ":pick\r")
	testing.expect_value(t, strings.join(k.e.popup.items[:], " | ", context.temp_allocator), strings.join(want, " | ", context.temp_allocator))
	testkit.press(k, "\x1b")
	expect_list(t, k, "grep word", ".ruff_cache/f:1: word", "build/f:1: word", "node_modules/f:1: word")
	expect_list(t, k, "grep word -- build", "build/f:1: word")

	// The same names, once .gitignore has them.
	testkit.write(t, p.dir, ".gitignore", "/build/\nnode_modules\n")
	expect_list(t, k, "find", ".gitignore", ".ruff_cache/f")
	expect_list(t, k, "grep word", ".ruff_cache/f:1: word")
}

@(test)
queries_are_expressions_and_never_options :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-query")
	defer leave(&p)
	k := &p.k
	testkit.write(t, p.dir, "f", "Foo1\nfoo22\n--files here\n-- src\na -- b\n$(touch oops); 'x' \"y\"\nfoo(\n\\d\nlast\n")

	expect_list(t, k, "grep foo\\d+", "f:1: Foo1", "f:2: foo22")
	expect_list(t, k, "grep Foo\\d", "f:1: Foo1")
	expect_list(t, k, "grep ^last$", "f:9: last")
	expect_list(t, k, "grep --files", "f:3: --files here")
	expect_list(t, k, "grep -- src", "f:4: -- src")
	expect_list(t, k, "grep a -- b --", "f:5: a -- b")
	expect_list(t, k, "grep \\$\\(touch oops\\); 'x' \"y\"", "f:6: $(touch oops); 'x' \"y\"")
	testing.expect_value(t, testkit.content(p.dir, "oops"), "<none>")

	// What rg says about a mistake is shown, and the last list stays.
	testkit.press(k, ":grep foo(\r")
	testing.expect(t, k.e.message.error)
	testing.expect(t, strings.contains(k.e.message.text, "regex parse error") && strings.contains(k.e.message.text, "unclosed group"), k.e.message.text)
	testing.expect_value(t, testkit.text(k), "f:6: $(touch oops); 'x' \"y\"")
	testkit.press(k, ":grep foo -- nowhere\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "nowhere"), k.e.message.text)
	expect_fail(t, k, ":grep nothing like it\r", "No matches for nothing like it")
	expect_fail(t, k, ":grep\r", "Usage: :grep <expression> [-- <path or glob>...]")
}

@(test)
keys_search_for_what_is_there :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-keys")
	defer leave(&p)
	k := &p.k
	testkit.write(t, p.dir, "f", "one a.b(c\naxb(c a.b(c\n")
	testkit.put(k, "see a.b( here\r\nsecond\n")

	// The selection is looked for as it is, and the selection ends there.
	testkit.press(k, "wv3lg*")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.text(k), "f:1: one a.b(c\nf:2: axb(c a.b(c")
	testing.expect_value(t, k.e.mode, "NORMAL")

	// The word: "one" in the first line of the list.
	testkit.press(k, "ggwwwwg*")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.text(k), "f:1: one a.b(c")

	testkit.press(k, ":b 1\r")
	expect_fail(t, k, "ggvjg*", "A search is for part of one line; the selection has more")
	testkit.press(k, "\x1b")
	expect_fail(t, k, "ggVg*", "No matches for see a.b( here")
	testkit.press(k, "\x1b")
	testkit.press(k, "ggdGg*")
	testing.expect_value(t, k.e.message.text, "No word under the cursor")

	// g/ leaves the query to be typed.
	testkit.press(k, "g/")
	testing.expect_value(t, string(k.e.prompt.text[:]), "grep ")
	testkit.press(k, "axb\r")
	testing.expect_value(t, testkit.text(k), "f:2: axb(c a.b(c")
	// The results can be gone through.
	testkit.press(k, "]q")
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)
	testkit.press(k, "gb")
	testing.expect_value(t, k.e.current.path, "[grep]")
}

@(test)
odd_lines :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-odd")
	defer leave(&p)
	k := &p.k
	mkdir(p.dir, "x")
	long := strings.repeat("é", 5000, context.temp_allocator)
	testkit.write(t, p.dir, "bytes", "mark \xff\xc3 end\r\nmark two\r\n")
	testkit.write(t, p.dir, "long", fmt.tprintf("%smark%s\nmark short\n", long, long))
	testkit.write(t, p.dir, "x/a:3: b", "1\n2\nmark\n")
	testkit.write(t, p.dir, "new\nline", "mark\n")

	testkit.press(k, ":grep mark\r")
	lines := strings.split(testkit.text(k), "\n", context.temp_allocator)
	testing.expect_value(t, len(lines), 5)
	testing.expect_value(t, lines[0], "bytes:1: mark \xff\xc3 end")
	testing.expect(t, strings.has_prefix(lines[2], "long:1: …é") && strings.has_suffix(lines[2], "é…") && strings.contains(lines[2], "mark"))
	testing.expect(t, len(lines[2]) < 4200)
	testing.expect_value(t, lines[4], "x/a:3: b:3: mark")
	testing.expect(t, strings.contains(k.e.message.text, "1 with a line break in the file name"), k.e.message.text)

	// A path that looks like a place is followed as what it is.
	testkit.press(k, "G\r")
	testing.expect(t, strings.has_suffix(k.e.current.path, "x/a:3: b"), k.e.current.path)
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 2)

	// Bytes that are no text survive a replacement, and so do line ends.
	testkit.press(k, "gb:%s/mark/MARK/\r")
	expect_fail(t, k, ":w\r", "long:1 is too long to be changed in the list; nothing was written")
	save(t, k, "ggjjdd")
	testing.expect_value(t, k.e.message.text, "Updated 4 lines in 3 files")
	testing.expect_value(t, testkit.content(p.dir, "bytes"), "MARK \xff\xc3 end\r\nMARK two\r\n")
	testing.expect_value(t, testkit.content(p.dir, "x/a:3: b"), "1\n2\nMARK\n")
	testing.expect(t, strings.has_suffix(testkit.content(p.dir, "long"), "\nMARK short\n"))
}

@(test)
a_result_leads_to_its_match :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-column")
	defer leave(&p)
	k := &p.k
	lands :: proc(t: ^testing.T, k: ^testkit.Kit, keys, name: string, line, column: int, loc := #caller_location) {
		testkit.press(k, keys)
		d := k.e.current
		testing.expectf(t, strings.has_suffix(d.path, name), "%s is shown", d.path, loc = loc)
		at := rope.line_of(d.text, d.view.cursor)
		testing.expect_value(t, [2]int{at, d.view.cursor - rope.line_start(d.text, at)}, [2]int{line, column}, loc = loc)
	}
	long := strings.repeat("é", 5000, context.temp_allocator)
	testkit.write(t, p.dir, "a", "\n\t🚀é mark mark\n")
	testkit.write(t, p.dir, "b", fmt.tprintf("%smark%s\n", long, long))
	testkit.write(t, p.dir, "c", "one\nmark\nand mark\n")
	testkit.press(k, ":grep mark\r")
	lands(t, k, "\r", "/a", 1, 8) // the first of two
	lands(t, k, "]q", "/b", 0, 10_000) // the list shows only a part of this line
	lands(t, k, "2]q", "/c", 2, 4)
	lands(t, k, "[q", "/c", 1, 0)
	lands(t, k, "2[q", "/a", 1, 8) // open already

	// The line gets shorter, and then the text.
	testkit.press(k, "0D")
	lands(t, k, "gb\r", "/a", 1, 0)
	testkit.write(t, p.dir, "c", "x")
	testkit.press(k, fmt.tprintf(":bd %s/c\r", p.dir))
	testing.expectf(t, !k.e.message.error, "%s", k.e.message.text)
	lands(t, k, "3]q", "/c", 0, 0)
}

@(test)
too_many_results :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-limit")
	defer leave(&p)
	k := &p.k
	testkit.write(t, p.dir, "exact", strings.repeat("yes\n", 10_000, context.temp_allocator))
	testkit.write(t, p.dir, "more", strings.repeat("no yes\n", 50_000, context.temp_allocator))
	testkit.press(k, ":grep yes -- exact\r")
	testing.expect_value(t, k.e.message.text, "10000 matches in 1 files")
	testkit.press(k, ":grep yes\r")
	testing.expect(t, strings.has_prefix(k.e.message.text, "Stopped at the limit: 10000 matches in 1 files"), k.e.message.text)
	testkit.press(k, ":grep yes -- more\r")
	testing.expect(t, strings.has_prefix(k.e.message.text, "Stopped at the limit: 10000 matches"), k.e.message.text)
	testing.expect_value(t, strings.count(testkit.text(k), "\n"), 9_999)
}

@(test)
replacing_refuses_what_it_does_not_know :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-replace")
	defer leave(&p)
	k := &p.k
	testkit.write(t, p.dir, "a", "red\nblue\nred")
	testkit.write(t, p.dir, "b", "red\n")

	// Saying no writes nothing.
	save(t, k, ":grep red\r:%s/red/green/\r", "n")
	testing.expect_value(t, testkit.content(p.dir, "a"), "red\nblue\nred")
	testing.expect_value(t, testkit.content(p.dir, "b"), "red\n")

	// Open with changes that are not saved: refused, also with force.
	testkit.press(k, ":e b\r")
	testkit.press(k, "Ax\x1b") // Esc while the file loads would give it up
	testkit.press(k, "gb")
	for write in ([]string{":w\r", ":w!\r"}) {
		expect_fail(t, k, write, "b is open with unsaved changes; nothing was written")
		testing.expect(t, !k.e.consent.active)
		testing.expect_value(t, testkit.content(p.dir, "a"), "red\nblue\nred")
	}
	// Open without changes is fine.
	testkit.press(k, ":b /b\ru")
	save(t, k, "gb")
	testing.expect_value(t, k.e.message.text, "Updated 3 lines in 2 files")
	testing.expect_value(t, testkit.content(p.dir, "a"), "green\nblue\ngreen")
	testing.expect_value(t, testkit.content(p.dir, "b"), "green\n")

	// Another line of a file that was just written can still be changed.
	save(t, k, "ggj:s/green/pink/\r")
	testing.expect_value(t, testkit.content(p.dir, "a"), "green\nblue\npink")

	// Changed since then, or gone: refused before anything is asked.
	testkit.write(t, p.dir, "b", "green\nmore\n")
	testkit.press(k, ":%s/green/red/\r")
	expect_fail(t, k, ":w\r", "b was changed since the search (search again); nothing was written")
	testing.expect_value(t, testkit.content(p.dir, "a"), "green\nblue\npink")
	os.remove(fmt.tprintf("%s/b", p.dir))
	expect_fail(t, k, ":w\r", "b disappeared; nothing was written")

	// Between the plan and the yes.
	testkit.press(k, "Gdd:w\r")
	testing.expect(t, k.e.consent.active, k.e.message.text)
	testkit.write(t, p.dir, "a", "somebody else\n")
	expect_fail(t, k, "y", "a was changed since the search (search again); nothing was written")
	testing.expect_value(t, testkit.content(p.dir, "a"), "somebody else\n")
}

@(test)
lines_of_the_list_that_make_no_sense :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-lines")
	defer leave(&p)
	k := &p.k
	testkit.write(t, p.dir, "a", "x1\nx2\n")
	testkit.press(k, ":grep x\r")
	testkit.press(k, "onot a result\x1b")
	expect_fail(t, k, ":w\r", "Line 2 of the list is not a result any more: keep the path and the number; nothing was written")
	testkit.press(k, "ddggyypA9\x1b")
	expect_fail(t, k, ":w\r", "a:1 is in the list twice, with different text; nothing was written")
	// Twice the same is no question, an empty line neither.
	save(t, k, "ggdd")
	testing.expect_value(t, testkit.content(p.dir, "a"), "x19\nx2\n")
	// A line can be emptied, with or without the space.
	save(t, k, "gg$xxx")
	testing.expect_value(t, testkit.content(p.dir, "a"), "\nx2\n")
	testkit.press(k, ":w\r")
	testing.expect_value(t, k.e.message.text, "No changes")
}

// fake puts a script where rg is looked for first, or nothing when it is "".
// It returns the PATH from before.
@(private = "file")
fake :: proc(t: ^testing.T, dir, script: string) -> string {
	before := os.get_env("PATH", context.temp_allocator)
	mkdir(dir, "bin")
	if script == "" {
		os.set_env("PATH", fmt.tprintf("%s/bin", dir))
		return before
	}
	testkit.write(t, dir, "bin/rg", fmt.tprintf("#!/bin/sh\n%s\n", script))
	posix.chmod(strings.clone_to_cstring(fmt.tprintf("%s/bin/rg", dir), context.temp_allocator), posix.S_IRWXU)
	os.set_env("PATH", fmt.tprintf("%s/bin:%s", dir, before))
	return before
}

@(private = "file")
BEGIN :: `{"type":"begin","data":{"path":{"text":"./f"}}}`
@(private = "file")
FIRST :: `{"type":"match","data":{"path":{"text":"./f"},"lines":{"text":"first\n"},"line_number":1,"submatches":[{"start":0}]}}`
@(private = "file")
SECOND :: `{"type":"match","data":{"path":{"text":"./f"},"lines":{"text":"second\n"},"line_number":2,"submatches":[{"start":0}]}}`

@(test)
rg_is_not_there :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-missing")
	defer leave(&p)
	path := fake(t, p.dir, "")
	defer os.set_env("PATH", path)
	for command in ([]string{"grep x", "find", "pick"}) {
		testkit.press(&p.k, fmt.tprintf(":%s\r", command))
		testing.expect(t, p.k.e.message.error)
		testing.expect(t, strings.contains(p.k.e.message.text, "not installed") && strings.contains(p.k.e.message.text, "brew install ripgrep"), p.k.e.message.text)
	}
}

@(test)
results_while_it_runs :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-slow")
	defer leave(&p)
	k := &p.k
	testkit.write(t, p.dir, "f", "first\nsecond\n")
	path := fake(t, p.dir, fmt.tprintf("printf '%%s\\n' '%s' '%s'\nwhile [ ! -e go ]; do sleep 0.01; done\nprintf '%%s\\n' '%s'\n[ -e end ] || exec sleep 100", BEGIN, FIRST, SECOND))
	defer os.set_env("PATH", path)

	one :: proc(k: ^testkit.Kit) -> bool {return testkit.text(k) == "f:1: first"}
	two :: proc(k: ^testkit.Kit) -> bool {return testkit.text(k) == "f:1: first\nf:2: second"}
	over :: proc(k: ^testkit.Kit) -> bool {return k.e.jobs.running == 0}

	testkit.send(k, ":grep x\r")
	testing.expect(t, testkit.wait_until(k, one), testkit.text(k))
	testing.expect_value(t, k.e.message.text, "Searching x: 1 so far (Esc stops)")
	list := k.e.current

	// Keys work meanwhile, but the list cannot be saved yet.
	testkit.send(k, "A!\x1b:w\r")
	testing.expect(t, testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return !k.e.current.saving}))
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "still coming in"), k.e.message.text)
	testkit.send(k, "u")

	// More comes in below, and the cursor stays.
	testkit.write(t, p.dir, "go", "")
	testing.expect(t, testkit.wait_until(k, two), testkit.text(k))
	testing.expect_value(t, rope.line_of(list.text, list.view.cursor), 0)
	testing.expect(t, k.e.jobs.running > 0)

	// Esc ends rg and keeps what there is; the next one closes the list.
	testkit.send(k, "\x1b")
	testing.expect(t, testkit.wait_until(k, over))
	testing.expect_value(t, k.e.message.text, "Stopped: 2 matches in 1 files so far")
	testing.expect(t, k.e.current == list && two(k))
	save(t, k, ":%s/first/FIRST/\r")
	testing.expect_value(t, testkit.content(p.dir, "f"), "FIRST\nsecond\n")
	testkit.press(k, "\x1b")
	testing.expect_value(t, k.e.current.path, "")

	// A new search ends the one that runs. Closing the list does too.
	os.remove(fmt.tprintf("%s/go", p.dir))
	testkit.send(k, ":grep x\r")
	testing.expect(t, testkit.wait_until(k, one), testkit.text(k))
	testkit.send(k, ":grep y\r")
	testing.expect(t, testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return k.e.jobs.running == 1 && k.e.message.text == "Searching y: 1 so far (Esc stops)"}), k.e.message.text)
	testkit.send(k, ":bd\r")
	testing.expect(t, testkit.wait_until(k, over))
	testing.expect_value(t, k.e.current.path, "")

	// Esc before there is anything, and leaving while it runs.
	testkit.write(t, p.dir, "bin/rg", "#!/bin/sh\nexec sleep 100\n")
	testkit.send(k, ":grep x\rihidden")
	testing.expect(t, k.e.hold.active)
	testkit.send(k, "\x1b")
	testing.expect_value(t, k.e.message.text, "Cancelled")
	testing.expect(t, testkit.wait_until(k, over))
	testing.expect_value(t, testkit.text(k), "")
}

@(test)
rg_misbehaves :: proc(t: ^testing.T) {
	p: Place
	enter(t, &p, "rg-broken")
	defer leave(&p)
	k := &p.k
	name := "Li93/9w=" // "./w" and two bytes that are no text
	path := fake(t, p.dir, fmt.tprintf("printf '%%s\\n' '%s' '%s' 'no json'\necho 'rg: secret: Permission denied' >&2\nexit 2", BEGIN, FIRST))
	defer os.set_env("PATH", path)
	testkit.press(k, ":grep x\r")
	testing.expect_value(t, testkit.text(k), "f:1: first")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "1 matches in 1 files"), k.e.message.text)
	testing.expect(t, strings.contains(k.e.message.text, "Permission denied"), k.e.message.text)

	testkit.write(t, p.dir, "bin/rg", fmt.tprintf("#!/bin/sh\nprintf '%%s\\n' '{{\"type\":\"begin\",\"data\":{{\"path\":{{\"bytes\":\"%s\"}}}}}}' '%s'\nkill -9 $$\n", name, FIRST))
	testkit.press(k, ":grep x\r")
	testing.expect_value(t, testkit.text(k), "w\xff\xdc:1: first")
	testing.expect(t, strings.contains(k.e.message.text, "rg was ended by signal 9"), k.e.message.text)

	testkit.write(t, p.dir, "bin/rg", "#!/bin/sh\nexit 7\n")
	expect_fail(t, k, ":grep x\r", "rg failed with exit code 7")

	// A message without end does not fill the memory.
	testkit.write(t, p.dir, "bin/rg", fmt.tprintf("#!/bin/sh\nhead -c 20000000 /dev/zero | tr '\\0' x\necho\nprintf '%%s\\n' '%s' '%s'\n", BEGIN, FIRST))
	testkit.press(k, ":grep x\r")
	testing.expect_value(t, testkit.text(k), "f:1: first")
	testing.expect(t, strings.contains(k.e.message.text, "1 lines that are too long"), k.e.message.text)
}

@(test)
leaving_while_it_runs :: proc(t: ^testing.T) {
	for shown in ([]bool{false, true}) {
		p: Place
		enter(t, &p, "rg-leave")
		path := fake(t, p.dir, fmt.tprintf("%s\nexec sleep 1", fmt.tprintf("printf '%%s\\n' '%s' '%s'", BEGIN, FIRST) if shown else ""))
		testkit.send(&p.k, ":grep x\r")
		if shown do testing.expect(t, testkit.wait_until(&p.k, proc(k: ^testkit.Kit) -> bool {return k.e.current.path == "[grep]"}))
		os.set_env("PATH", path)
		leave(&p)
	}
}
