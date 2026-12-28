package git_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"
import "tzt:testkit"

// CALM is long enough for everything that is due to have happened.
@(private = "file")
CALM :: 500 * time.Millisecond

@(private = "file")
pass :: proc(k: ^testkit.Kit) {
	testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {return false}, CALM)
}

// signs has one character for each line, a space for none.
@(private = "file")
signs :: proc(k: ^testkit.Kit) -> string {
	d := k.e.current
	b := strings.builder_make(context.temp_allocator)
	for line in 0 ..= layout.last_line(d.text) {
		sign, ok := editor.sign_at(d, line)
		strings.write_rune(&b, sign.char if ok else ' ')
	}
	return strings.to_string(b)
}

@(private = "file")
become :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
	want := want
	context.user_ptr = &want
	ok := testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return signs(k) == (^string)(context.user_ptr)^})
	testing.expectf(t, ok, "the signs are still %q, not %q", signs(k), want, loc = loc)
}

@(private = "file")
stay_empty :: proc(t: ^testing.T, k: ^testkit.Kit, loc := #caller_location) {
	pass(k)
	testing.expect_value(t, strings.trim_space(signs(k)), "", loc)
}

@(private = "file")
says :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(k.e.message.text, want), "it says %q", k.e.message.text, loc = loc)
}

@(private = "file")
line :: proc(k: ^testkit.Kit) -> int {
	return rope.line_of(k.e.current.text, k.e.current.view.cursor)
}

@(private = "file")
begin :: proc(t: ^testing.T, k: ^testkit.Kit, name: string, file := "hello.txt") -> string {
	repo := init_repo(t, name)
	testkit.start(k)
	testkit.open(k, fmt.tprintf("%s/%s", repo, file))
	return repo
}

@(test)
signs_follow_what_is_typed :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-typed")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	stay_empty(t, &k)

	// Unsaved text is compared: changed, added, and taken away.
	testkit.press(&k, "x")
	become(t, &k, "~   ")
	testing.expect(t, strings.has_prefix(testkit.row(&k, 0), "~"), testkit.row(&k, 0))
	testkit.press(&k, "jonew\x1b")
	become(t, &k, "~ +  ")
	testkit.press(&k, "Gdd")
	become(t, &k, "~ +-")
	testkit.press(&k, "ggdd")
	become(t, &k, "-+-")
	testkit.press(&k, "uuuu")
	stay_empty(t, &k)
	testing.expect(t, !editor.modified(k.e.current))

	// Everything gone is one mark, and the empty text has no line to end.
	testkit.press(&k, "ggdG")
	become(t, &k, "-")
}

@(test)
signs_follow_the_index :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-index")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	testkit.press(&k, "x:w\r")
	become(t, &k, "~   ")

	// Staged from outside: no difference from the index any more.
	git_exec(t, repo, {"add", "hello.txt"})
	become(t, &k, "    ")
	git_exec(t, repo, {"reset", "-q"})
	become(t, &k, "~   ")
	git_exec(t, repo, {"rm", "-q", "--cached", "hello.txt"})
	become(t, &k, "    ")
	testkit.press(&k, "]h")
	says(t, &k, "hello.txt is not tracked by git")
	git_exec(t, repo, {"add", "hello.txt"})
	pass(&k)
	testkit.press(&k, "]h")
	says(t, &k, "no changes against the git index")
}

@(test)
hunks_are_walked_with_a_count :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-walk", "many.txt")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 40 do fmt.sbprintln(&b, i)
	testkit.write(t, repo, "many.txt", strings.to_string(b))
	git_exec(t, repo, {"add", "many.txt"})
	testkit.press(&k, ":e!\r")
	testkit.press(&k, ":6\rx:16\rdd:25\ronew\x1bgg")

	// Asked right after typing: it waits for the comparison, and is right.
	testkit.press(&k, "]h")
	testing.expect_value(t, line(&k), 5)
	testkit.press(&k, "]h")
	testing.expect_value(t, line(&k), 14) // above what is gone
	testkit.press(&k, "]h")
	testing.expect_value(t, line(&k), 25)
	testkit.press(&k, "]h")
	testing.expect_value(t, line(&k), 25)
	testing.expect(t, k.e.message.error)
	says(t, &k, "No change below this line")
	testkit.press(&k, "2[h")
	testing.expect_value(t, line(&k), 5)
	testkit.press(&k, "[h")
	says(t, &k, "No change above this line")
	testkit.press(&k, "gg2]h")
	testing.expect_value(t, line(&k), 14)
	testkit.press(&k, "gg99]h")
	testing.expect_value(t, line(&k), 25)
	testkit.press(&k, "\x0f") // Ctrl-o: it was a jump
	testing.expect_value(t, line(&k), 0)
}

@(test)
a_walk_can_be_cancelled :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-cancel")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	testkit.press(&k, "Gkx0gg")
	testkit.send(&k, "]h")
	testing.expect(t, k.e.hold.active)
	testkit.send(&k, "\x1b")
	testing.expect(t, !k.e.hold.active)
	testkit.press(&k, "")
	testing.expect_value(t, line(&k), 0)
	testing.expect_value(t, k.e.message.text, "Cancelled")
	testkit.press(&k, "]h")
	testing.expect(t, line(&k) > 0)

	// Closing the document while it is compared.
	testkit.press(&k, "x")
	testkit.send(&k, "]h\x1b:bd!\r")
	testkit.press(&k, "")
	pass(&k)
}

@(test)
what_has_no_signs_says_why :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-none", "new.txt")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	testkit.write(t, repo, ".gitignore", "ignored\n")
	testkit.press(&k, "ione\x1b")
	stay_empty(t, &k)
	testkit.press(&k, "]h")
	says(t, &k, "new.txt is not tracked by git")

	testkit.write(t, repo, "ignored", "x\n")
	testkit.press(&k, fmt.tprintf(":w\r:e %s/ignored\rx", repo))
	stay_empty(t, &k)
	testkit.press(&k, "]h")
	says(t, &k, "ignored is not tracked by git")

	testkit.press(&k, fmt.tprintf(":e! %s\r]h", repo))
	says(t, &k, "Not a file in a git repository")

	plain := testkit.scratch(t, "signs-plain")
	defer testkit.discard(plain)
	testkit.write(t, plain, "f", "x\n")
	testkit.press(&k, fmt.tprintf(":e %s/f\rx", plain))
	stay_empty(t, &k)
	testkit.press(&k, "]h")
	says(t, &k, "f is not in a git repository")

	// The directory becomes a repository; saving is when that is noticed.
	git_exec(t, plain, {"init", "-q"})
	testkit.press(&k, "ione\x1b:w\r")
	pass(&k)
	testkit.press(&k, "]h")
	says(t, &k, "f is not tracked by git")
}

@(test)
a_conflicted_file_has_no_signs :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-conflict")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	git_exec(t, repo, {"checkout", "-q", "-b", "other"})
	testkit.write(t, repo, "hello.txt", "theirs\nline 2\nline 3\nline 4\n")
	git_exec(t, repo, {"commit", "-qam", "theirs"})
	git_exec(t, repo, {"checkout", "-q", "main"})
	testkit.write(t, repo, "hello.txt", "ours\nline 2\nline 3\nline 4\n")
	git_exec(t, repo, {"commit", "-qam", "ours"})
	// It fails with a conflict, as it should.
	run(t, repo, {"git", "merge", "-q", "other"})
	testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return strings.contains(testkit.text(k), "<<<<<<<")})
	stay_empty(t, &k)
	testkit.press(&k, "]h")
	says(t, &k, "hello.txt has merge conflicts")
	testkit.press(&k, "ggdG3iours\r\x1b:w\r")
	git_exec(t, repo, {"add", "hello.txt"})
	pass(&k)
	testkit.press(&k, "]h")
	says(t, &k, "no changes against the git index")
}

@(private = "file")
run :: proc(t: ^testing.T, dir: string, command: []string) {
	child, err := os.process_start({working_dir = dir, command = command})
	testing.expect(t, err == nil)
	_, err = os.process_wait(child)
	testing.expect(t, err == nil)
}

@(test)
names_and_filters_that_are_special :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-special", "[a]*\"ñ.txt")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	testkit.write(t, repo, ".gitattributes", "crlf.txt text eol=crlf\n")
	testkit.write(t, repo, "[a]*\"ñ.txt", "one\ntwo\n")
	testkit.write(t, repo, "crlf.txt", "one\r\ntwo\r\n")
	testkit.write(t, repo, "ab", "another\n")
	git_exec(t, repo, {"add", "."})
	testkit.press(&k, ":e!\rjx")
	become(t, &k, " ~")

	// The index has it with other line breaks; that is no difference.
	testkit.press(&k, fmt.tprintf(":e %s/crlf.txt\r", repo))
	stay_empty(t, &k)
	testkit.press(&k, "x")
	become(t, &k, "~ ")

	// A link stands for the file it leads to.
	link := fmt.ctprintf("%s-link", repo)
	posix.unlink(link)
	testing.expect_value(t, posix.symlink(fmt.ctprintf("%s/hello.txt", repo), link), posix.result.OK)
	defer posix.unlink(link)
	testkit.press(&k, fmt.tprintf(":w\r:e %s\rjx", link))
	become(t, &k, " ~  ")
}

// The index stays the same when a branch is made, so HEAD is watched as well.
@(test)
the_branch_is_shown_and_followed :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-branch")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	at :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
		want := want
		context.user_ptr = &want
		ok := testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return k.e.current.place == (^string)(context.user_ptr)^})
		testing.expectf(t, ok, "the branch is %q, not %q", k.e.current.place, want, loc = loc)
	}
	git_exec(t, repo, {"checkout", "-q", "-b", "feat/one"})
	at(t, &k, "feat/one")
	git_exec(t, repo, {"checkout", "-q", "-b", "two"})
	at(t, &k, "two")

	// Without a branch the commit is shown.
	git_exec(t, repo, {"checkout", "-q", "--detach"})
	testing.expect(t, testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return k.e.current.place != "two"}))
	testing.expect_value(t, len(k.e.current.place), 7)

	// Out of the repository there is none.
	outside := testkit.scratch(t, "signs-branch-outside")
	defer testkit.discard(outside)
	testkit.press(&k, fmt.tprintf(":w %s/copy.txt\r", outside))
	at(t, &k, "")
}

// Git is asked once, however much is typed: with its index unreadable from
// then on, signs still follow the text.
@(test)
typing_starts_no_git :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-quiet")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	testkit.press(&k, "x")
	become(t, &k, "~   ")
	objects := fmt.tprintf("%s/.git/objects", repo)
	testing.expect_value(t, posix.rename(fmt.ctprint(objects), fmt.ctprintf("%s-away", objects)), 0)
	testkit.press(&k, "jx")
	become(t, &k, "~~  ")

	// When git has to be asked and cannot answer, there are no old signs left.
	testkit.write(t, repo, ".git/index", "broken")
	become(t, &k, "    ")
	testkit.press(&k, "]h")
	testing.expect(t, k.e.message.error)
	says(t, &k, "git ")
}

@(test)
a_large_text_is_not_compared :: proc(t: ^testing.T) {
	k: testkit.Kit
	repo := begin(t, &k, "signs-large")
	defer testkit.discard(repo)
	defer testkit.stop(&k)
	testkit.press(&k, "x")
	become(t, &k, "~   ")
	large := strings.repeat("0123456789abcde\n", 1024 * 1024 + 1, context.temp_allocator)
	replace_doc(&k, large)
	testkit.press(&k, "]h")
	says(t, &k, "too large to be compared")
	_, any := editor.sign_at(k.e.current, 0)
	testing.expect(t, !any)
	testkit.press(&k, "u")
	become(t, &k, "~   ")
}
