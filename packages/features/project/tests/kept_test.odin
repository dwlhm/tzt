package project_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
c :: proc(s: string) -> cstring {return strings.clone_to_cstring(s, context.temp_allocator)}

@(test)
replacing_goes_through_a_link :: proc(t: ^testing.T) {
	before, _ := os.get_working_directory(context.temp_allocator)
	dir := testkit.scratch(t, "grep-link")
	defer testkit.discard(dir)
	testkit.write(t, dir, "real.txt", "foo one\n")
	posix.symlink("real.txt", c(fmt.tprintf("%s/link.txt", dir)))
	posix.chdir(c(dir))
	defer posix.chdir(c(before))
	k: testkit.Kit
	testkit.start(&k, columns = 200)
	defer testkit.stop(&k)
	testkit.press(&k, ":grep foo -- link.txt\r")
	testing.expect_value(t, testkit.text(&k), "link.txt:1: foo one")
	testkit.press(&k, ":s/foo/bar/\r")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.consent.active, k.e.message.text)
	testkit.press(&k, "y")
	info: posix.stat_t
	posix.lstat(c(fmt.tprintf("%s/link.txt", dir)), &info)
	testing.expect(t, posix.S_ISLNK(info.st_mode), "the link is gone")
	testing.expect_value(t, testkit.content(dir, "real.txt"), "bar one\n")
}

@(test)
a_new_search_keeps_unsaved_changes_in_the_list :: proc(t: ^testing.T) {
	before, _ := os.get_working_directory(context.temp_allocator)
	dir := testkit.scratch(t, "grep-over")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "foo one\nbar two\n")
	posix.chdir(c(dir))
	defer posix.chdir(c(before))
	k: testkit.Kit
	testkit.start(&k, columns = 200)
	defer testkit.stop(&k)
	testkit.press(&k, ":grep foo\r")
	testkit.press(&k, ":s/foo/edited/\r")
	testkit.press(&k, ":grep bar\r")
	testing.expect_value(t, testkit.text(&k), "a.txt:1: edited one")
	testing.expect(t, k.e.message.error && editor.modified(k.e.current))
	// They can still be saved, and then a search goes on as ever.
	testkit.press(&k, ":w\r")
	testkit.press(&k, "y")
	testing.expect_value(t, testkit.content(dir, "a.txt"), "edited one\nbar two\n")
	testkit.press(&k, ":grep bar\r")
	testing.expect_value(t, testkit.text(&k), "a.txt:2: bar two")
}
