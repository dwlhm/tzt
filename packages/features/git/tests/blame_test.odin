package git_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
lines :: proc(k: ^testkit.Kit) -> []string {
	return strings.split_lines(strings.trim_suffix(testkit.text(k), "\n"), context.temp_allocator)
}

@(test)
blame_names_the_commit_of_each_line :: proc(t: ^testing.T) {
	repo := init_repo(t, "blame")
	defer testkit.discard(repo)
	first := git_exec(t, repo, {"rev-parse", "HEAD"})
	testkit.write(t, repo, "hello.txt", "line 1\nline two\nline 3\nline 4\n")
	git_exec(t, repo, {"config", "user.name", "A Very Long Name Indeed"})
	git_exec(t, repo, {"commit", "-qam", "second commit"})
	second := git_exec(t, repo, {"rev-parse", "HEAD"})
	git_exec(t, repo, {"mv", "hello.txt", "moved é.txt"})
	git_exec(t, repo, {"commit", "-qm", "move"})

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/moved é.txt", repo))
	d := k.e.current
	testkit.press(&k, "jj:blame\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://blame%s?moved é.txt", repo))
	shown := lines(&k)
	testing.expect_value(t, len(shown), 5)
	testing.expect(t, !strings.contains(shown[0], "unsaved"), shown[0])
	date := git_exec(t, repo, {"show", "-s", "--format=%as", "HEAD"})
	testing.expect_value(t, shown[1], fmt.tprintf("%s Test User        %s  line 1", first[:10], date))
	testing.expect_value(t, shown[2], fmt.tprintf("%s A Very Long Name %s  line two", second[:10], date))
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 3)

	// It is only to be read.
	testkit.press(&k, "x:w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "read-only"), k.e.message.text)
	testkit.press(&k, "u")

	// Enter shows the commit, with the file under the name it had then.
	testkit.press(&k, "k\r")
	testing.expect(t, strings.has_prefix(k.e.current.path, "git://show/"), k.e.current.path)
	testing.expect(t, strings.contains(testkit.text(&k), "second commit"))
	testing.expect(t, strings.contains(testkit.text(&k), "+line two"), testkit.text(&k))
	testkit.press(&k, "\x0f")
	testing.expect(t, strings.has_prefix(k.e.current.path, "git://blame"), k.e.current.path)
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current, d)
}

@(test)
blame_is_about_the_unsaved_text :: proc(t: ^testing.T) {
	repo := init_repo(t, "blame-unsaved")
	defer testkit.discard(repo)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/hello.txt", repo))
	testkit.press(&k, "omine\x1b:blame\r")
	shown := lines(&k)
	testing.expect_value(t, len(shown), 6)
	testing.expect(t, strings.contains(shown[0], "with the unsaved changes"), shown[0])
	testing.expect(t, strings.has_prefix(shown[2], "0000000000 not committed "), shown[2])
	testing.expect(t, strings.has_suffix(shown[2], "  mine"), shown[2])
	testing.expect(t, strings.has_suffix(shown[3], "  line 2"), shown[3])

	// A line that is in no commit leads to itself.
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 2)
	testkit.press(&k, "\r")
	testing.expect(t, strings.has_suffix(k.e.current.path, "/hello.txt"), k.e.current.path)
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)
	testing.expect(t, editor.modified(k.e.current))

	// Asked again after more typing, it is about the text of now.
	testkit.press(&k, "omore\x1b:blame\r")
	testing.expect_value(t, len(lines(&k)), 7)

	// Loaded again by its name, it knows only the file, and says so.
	testkit.press(&k, ":e!\r")
	shown = lines(&k)
	testing.expect(t, strings.contains(shown[0], "as on the disk"), shown[0])
	testing.expect_value(t, len(shown), 5)
}

@(test)
blame_that_cannot_be :: proc(t: ^testing.T) {
	repo := init_repo(t, "blame-none")
	defer testkit.discard(repo)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	Case :: struct {
		keys, says: string,
	}
	testkit.write(t, repo, "new.txt", "x\n")
	testkit.write(t, repo, "empty.txt", "")
	for c in ([?]Case {
		{":blame\r", "Not a file in a git repository"},
		{fmt.tprintf(":e %s/new.txt\r:blame\r", repo), "git blame: "},
		{fmt.tprintf(":e %s/empty.txt\r:blame\r", repo), "is empty"},
	}) {
		testkit.press(&k, c.keys)
		testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, c.says), k.e.message.text)
		testing.expect(t, !strings.has_prefix(k.e.current.path, "git://"))
	}

	// Given up: no buffer turns up later.
	testkit.press(&k, fmt.tprintf(":e %s/hello.txt\r", repo))
	testkit.send(&k, ":blame\r")
	testing.expect(t, k.e.hold.active)
	testkit.send(&k, "\x1b")
	testkit.press(&k, "")
	testing.expect(t, strings.has_suffix(k.e.current.path, "/hello.txt"), k.e.current.path)
}
