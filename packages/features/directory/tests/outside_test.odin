package directory_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
CALM :: 350 * time.Millisecond

@(private = "file")
pass :: proc(k: ^testkit.Kit) {
	testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {return false}, CALM)
}

@(private = "file")
begin :: proc(t: ^testing.T, k: ^testkit.Kit, name: string) -> string {
	dir := testkit.scratch(t, name)
	for file in ([]string{"a", "b", "c"}) do testkit.write(t, dir, file, file)
	testkit.start(k)
	testkit.open(k, dir)
	pass(k)
	return dir
}

// shown is the listing in one line, as the screen has it.
@(private = "file")
shown :: proc(k: ^testkit.Kit) -> string {
	b := strings.builder_make(context.temp_allocator)
	rest := testkit.text(k)
	for line in strings.split_lines_iterator(&rest) {
		_, tab, name := strings.partition(line, "\t")
		fmt.sbprintf(&b, "%s ", name if tab != "" else line)
	}
	return strings.trim_space(strings.to_string(b))
}

@(private = "file")
becomes :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
	want := want
	context.user_ptr = &want
	ok := testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return shown(k) == (^string)(context.user_ptr)^})
	testing.expectf(t, ok, "it is still %q", shown(k), loc = loc)
}

@(private = "file")
rename :: proc(dir, from, to: string) {
	posix.rename(fmt.ctprintf("%s/%s", dir, from), fmt.ctprintf("%s/%s", dir, to))
}

@(private = "file")
plan :: proc(k: ^testkit.Kit) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 4 do if row := testkit.row(k, i); row != "" do fmt.sbprintf(&b, "%s|", row)
	return strings.join(strings.fields(strings.to_string(b), context.temp_allocator), " ", context.temp_allocator)
}

@(test)
a_clean_listing_follows_the_directory :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "dir-follow")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "j")
	testkit.write(t, dir, "ab", "new")
	becomes(t, &k, "a ab b c")
	testing.expect(t, !editor.modified(k.e.current))
	os.remove(fmt.tprintf("%s/b", dir))
	becomes(t, &k, "a ab c")

	// An older listing still means the same files: this one was renamed.
	rename(dir, "a", "z")
	becomes(t, &k, "ab c z")
	testkit.press(&k, "u")
	testing.expect_value(t, shown(&k), "a ab c")
	testkit.press(&k, ":w\r")
	testing.expect_value(t, plan(&k), "rename z -> a|")
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "a"), "a")
	pass(&k)
	testing.expect_value(t, shown(&k), "a ab c")
	testing.expect_value(t, k.e.current.notice, "")

	// What an even older one names is gone for good, and that is said.
	testkit.press(&k, ":e!\r")
	steps := len(k.e.current.undo)
	os.remove(fmt.tprintf("%s/c", dir))
	becomes(t, &k, "a ab")
	testing.expect_value(t, len(k.e.current.undo), steps + 1)
	testkit.press(&k, "u:w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "c was changed outside"), k.e.message.text)
}

@(test)
an_edited_listing_is_left_alone :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "dir-keep")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	d := k.e.current
	testkit.press(&k, "ccrenamed\x1b")

	// A file saved by us or somebody else makes no difference to the names.
	testkit.press(&k, fmt.tprintf(":e %s/c\r", dir))
	testkit.press(&k, "ix\x1b:w\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	pass(&k)
	testing.expect_value(t, d.notice, "")

	testkit.write(t, dir, "new", "new")
	editor.show(&k.e, d)
	testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return k.e.current.notice != ""})
	testing.expect(t, strings.contains(d.notice, "changed outside"), d.notice)
	testing.expect_value(t, shown(&k), "renamed b c")
	testkit.press(&k, ":changes\r")
	text := testkit.text(&k)
	testing.expect(t, strings.contains(text, "\n-a\n+renamed\n b\n c\n-new\n"), text)
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current, d)

	testkit.press(&k, ":w\r")
	testing.expect_value(t, plan(&k), "rename a -> renamed|")
	testkit.press(&k, "y")
	testing.expect_value(t, shown(&k), "b c new renamed")
	testing.expect_value(t, d.notice, "")
}

@(test)
a_file_saved_by_replacing_it_is_no_step :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "dir-replace")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	// Made beside the directory: a slow machine could list it before the rename.
	beside := fmt.tprintf("%s.new", dir)
	for i in 0 ..< 3 {
		testkit.write(t, "", beside[1:], fmt.tprint(i))
		testing.expect_value(t, posix.rename(fmt.ctprint(beside), fmt.ctprintf("%s/b", dir)), 0)
		pass(&k)
	}
	testing.expect_value(t, shown(&k), "a b c")
	testing.expect_value(t, len(k.e.current.undo), 0)

	// It is the new file that a change is about now.
	testkit.press(&k, "jccd\x1b:w\r")
	testing.expect_value(t, plan(&k), "rename b -> d|")
	testkit.press(&k, "y")
	testing.expect_value(t, testkit.content(dir, "d"), "2")
}

@(test)
a_directory_that_goes_away :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "dir-gone")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	os.make_directory(fmt.tprintf("%s/sub", dir))
	testkit.write(t, dir, "sub/x", "x")
	testkit.open(&k, fmt.tprintf("%s/sub", dir))
	pass(&k)
	os.remove_all(fmt.tprintf("%s/sub", dir))
	testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return k.e.current.notice != "" && shown(k) != ""})
	testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return k.e.current.notice == "removed outside"})
	testing.expect_value(t, k.e.current.notice, "removed outside")

	// A file with its name is no listing; asking for it shows the file.
	testkit.write(t, dir, "sub", "a file now\n")
	testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return strings.contains(k.e.current.notice, "not read")})
	testkit.press(&k, ":e!\r")
	testing.expect_value(t, testkit.text(&k), "a file now\n")
	testkit.press(&k, "x:w\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "sub"), " file now\n")
}
