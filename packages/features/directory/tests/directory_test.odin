package directory_tests

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "tzt:testkit"

@(private = "file")
names :: proc(dir: string) -> string {
	entries, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
	list := make([dynamic]string, context.temp_allocator)
	for entry in entries do append(&list, entry.name)
	slice.sort(list[:])
	return strings.join(list[:], " ", context.temp_allocator)
}

@(private = "file")
begin :: proc(t: ^testing.T, k: ^testkit.Kit, name: string) -> string {
	dir := testkit.scratch(t, name)
	for file in ([]string{"a", "b", "c"}) do testkit.write(t, dir, file, file)
	os.make_directory(fmt.tprintf("%s/sub", dir))
	testkit.write(t, dir, "sub/inner", "inner")
	testkit.start(k)
	testkit.open(k, dir)
	return dir
}

@(private = "file")
plan :: proc(k: ^testkit.Kit) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 8 do if row := testkit.row(k, i); row != "" do fmt.sbprintf(&b, "%s|", row)
	return strings.join(strings.fields(strings.to_string(b), context.temp_allocator), " ", context.temp_allocator)
}

@(test)
the_listing_hides_its_numbers :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "listing")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testing.expect_value(t, testkit.row(&k, 0), "  1 sub/")
	testing.expect_value(t, testkit.row(&k, 1), "  2 a")
	testkit.press(&k, "0iX\x1b")
	testing.expect_value(t, testkit.row(&k, 0), "  1 Xsub/")
	testkit.press(&k, "ugg\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/sub", dir))
	testing.expect_value(t, testkit.row(&k, 0), "  1 inner")
	testkit.press(&k, "\r")
	testing.expect_value(t, testkit.text(&k), "inner")
	testkit.press(&k, "--")
	testing.expect_value(t, k.e.current.path, dir)
}

@(test)
nothing_happens_without_a_yes :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "consent")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "jccnew name\x1bjddonewdir/\x1b:w\r")
	testing.expect_value(t, plan(&k), "create newdir/|rename a -> new name|trash b|")
	testing.expect_value(t, names(dir), "a b c sub")
	testkit.press(&k, "n")
	testing.expect_value(t, names(dir), "a b c sub")
	testkit.press(&k, ":w\r")
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, names(dir), "c new name newdir sub")
	testing.expect_value(t, testkit.content(dir, "new name"), "a")
	testkit.press(&k, ":q\r")
	testing.expect(t, k.e.quit)
}

@(test)
names_can_be_swapped_copied_and_recased :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "swap")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "jccb\x1bjcca\x1bjccC\x1byypcccopy\x1bggyypccsub2/\x1b:w\r")
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, names(dir), "C a b copy sub sub2")
	testing.expect_value(t, testkit.content(dir, "a"), "b")
	testing.expect_value(t, testkit.content(dir, "b"), "a")
	testing.expect_value(t, testkit.content(dir, "copy"), "c")
	testing.expect_value(t, testkit.content(dir, "sub2/inner"), "inner")
}

@(test)
undo_then_save_renames_back :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "undo")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "jccz\x1b:w\r")
	testkit.press(&k, "y")
	testing.expect_value(t, names(dir), "b c sub z")
	testkit.press(&k, "uu:w\r")
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, names(dir), "a b c sub")
}

@(test)
refusals_change_nothing :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"jccb\x1b", "Two lines"},
		{"jcc../x\x1b", "is not a name"},
		{"jccno/x\x1b", "no directory"},
		{"jcca/\x1b", "not a directory"},
	}
	for c, i in cases {
		k: testkit.Kit
		dir := begin(t, &k, fmt.tprintf("refuse%d", i))
		testkit.press(&k, c[0])
		testkit.press(&k, ":w\r")
		testing.expectf(t, k.e.message.error && strings.contains(k.e.message.text, c[1]), "%s: %s", c[0], k.e.message.text)
		testing.expect_value(t, names(dir), "a b c sub")
		testkit.stop(&k)
		testkit.discard(dir)
	}
}

// The hidden number of a line means nothing in another listing, where it could
// be that of another file.
@(test)
a_line_of_another_listing_is_refused :: proc(t: ^testing.T) {
	for keys in ([]string{"yy", "dd", "\"ayy"}) {
		k: testkit.Kit
		dir := begin(t, &k, "foreign")
		defer testkit.discard(dir)
		defer testkit.stop(&k)
		testkit.write(t, dir, "sub/x", "x")
		testkit.press(&k, "gg\rG")
		testing.expect_value(t, testkit.row(&k, 1), "  2 x")
		testkit.press(&k, keys)
		testkit.open(&k, dir)
		testkit.press(&k, "\"ap" if keys[0] == '"' else "p")
		testing.expect(t, strings.contains(testkit.text(&k), "\tx\n"), testkit.text(&k))
		testkit.press(&k, ":w\r")
		testing.expectf(t, k.e.message.error && strings.contains(k.e.message.text, "another listing"), "%s: %s", keys, k.e.message.text)
		testkit.press(&k, "y")
		testing.expect_value(t, names(dir), "a b c sub")
		testing.expect_value(t, testkit.content(dir, "sub/x"), "x")
	}
}

// Listed anew, a directory may give a number to another file.
@(test)
a_line_from_before_the_listing_was_closed_is_refused :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "reopened")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "Gyy:bd\r")
	testkit.write(t, dir, "a0", "a0")
	testkit.open(&k, dir)
	testkit.press(&k, "Gpccnew\x1b:w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "another listing"), k.e.message.text)
	testing.expect_value(t, names(dir), "a a0 b c sub")
}

// Another program takes a name between the plan and the yes.
@(test)
a_failure_halfway_is_taken_back :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := begin(t, &k, "halfway")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "jccx\x1bjdd:w\r")
	testkit.write(t, dir, "x", "someone else's")
	testkit.press(&k, "y")
	testing.expect(t, k.e.message.error, k.e.message.text)
	testing.expect_value(t, names(dir), "a b c sub x")
	testing.expect_value(t, testkit.content(dir, "x"), "someone else's")
	testing.expect_value(t, testkit.content(dir, "a"), "a")
	testing.expect_value(t, testkit.content(dir, "b"), "b")
}
