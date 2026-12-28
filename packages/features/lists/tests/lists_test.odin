package lists_tests

// Lists made here, by nobody tzt ships: what goes through them must work for
// any feature.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
line :: proc(k: ^testkit.Kit) -> int {
	d := k.e.current
	return rope.line_of(d.text, d.view.cursor) + 1
}

// make_list shows lines; those like "a:3" name line 3 of the file a.
@(private = "file")
make_list :: proc(k: ^testkit.Kit, name, text: string) -> ^editor.Document {
	source := editor.Source {
		list        = true,
		dismissable = true,
		follow      = proc(_: rawptr, _, line: string, _: int) -> editor.Follow_Target {
			path, colon, number := strings.partition(line, ":")
			if colon == "" do return {}
			return {path = path, line = int(number[0] - '1')}
		},
	}
	return editor.new_scratch(&k.e, name, source, nil, transmute([]u8)text)
}

@(private = "file")
expect_at :: proc(t: ^testing.T, k: ^testkit.Kit, name: string, number: int, loc := #caller_location) {
	testing.expectf(t, strings.has_suffix(k.e.current.path, name), "in %s, not %s", k.e.current.path, name, loc = loc)
	testing.expect_value(t, line(k), number, loc)
}

@(private = "file")
files :: proc(t: ^testing.T, name: string) -> string {
	dir := testkit.scratch(t, name)
	for file in ([]string{"a", "b", "c"}) do testkit.write(t, dir, file, "1\n2\n3\n4\n")
	return dir
}

// listed is a list of places in dir with lines between them that are none.
@(private = "file")
listed :: proc(dir: string) -> string {
	return fmt.tprintf("two in a\n%s/a:2\n%s/a:4\n\none in b\n%s/b:1\n%s/c:3\n", dir, dir, dir, dir)
}

@(test)
places_one_by_one :: proc(t: ^testing.T) {
	dir := files(t, "lists-step")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	for keys in ([]string{"]q", "[q", "gb"}) {
		testkit.press(&k, keys)
		testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "no list yet"), k.e.message.text)
	}

	list := make_list(&k, "[places]", listed(dir))
	testkit.press(&k, "[q")
	testing.expect(t, k.e.message.error)
	testing.expect(t, k.e.current == list)

	// The heading is passed over, and the first place is the first step.
	testkit.press(&k, "]q")
	expect_at(t, &k, "/a", 2)
	testkit.press(&k, "]q")
	expect_at(t, &k, "/a", 4)
	testkit.press(&k, "]q")
	expect_at(t, &k, "/b", 1)
	testkit.press(&k, "2[q")
	expect_at(t, &k, "/a", 2)
	testkit.press(&k, "3]q")
	expect_at(t, &k, "/c", 3)

	// At the end nothing moves.
	testkit.press(&k, "gg]q")
	testing.expect_value(t, k.e.message.text, "No further place in [places]")
	expect_at(t, &k, "/c", 1)
	testkit.press(&k, "9[q")
	expect_at(t, &k, "/a", 2)

	// Ctrl-o knows where it was, and gb shows the place last gone to.
	testkit.press(&k, "\x0f")
	expect_at(t, &k, "/c", 1)
	testkit.press(&k, "gb")
	testing.expect(t, k.e.current == list)
	testing.expect_value(t, line(&k), 2)

	// Enter counts as going there too.
	testkit.press(&k, "j\r")
	expect_at(t, &k, "/a", 4)
	testkit.press(&k, "]q")
	expect_at(t, &k, "/b", 1)

	// A list made anew starts again.
	make_list(&k, "[places]", listed(dir))
	testkit.press(&k, "]q")
	expect_at(t, &k, "/a", 2)

	// Typed ahead, each waits for the file before it.
	testkit.press(&k, "gb]q]q[q")
	expect_at(t, &k, "/a", 4)
}

@(test)
the_last_list_is_the_one_seen_last :: proc(t: ^testing.T) {
	dir := files(t, "lists-last")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	one := make_list(&k, "[one]", fmt.tprintf("%s/a:1", dir))
	two := make_list(&k, "[two]", fmt.tprintf("%s/b:1", dir))
	testkit.press(&k, "]q")
	expect_at(t, &k, "/b", 1)
	// Going back to a list makes it the last one.
	testkit.press(&k, ":b [one]\r]q")
	expect_at(t, &k, "/a", 1)
	testkit.press(&k, "gb")
	testing.expect(t, k.e.current == one)
	// Esc closes it, and the one before is the last again.
	testkit.press(&k, "\x1b")
	testkit.press(&k, "gb")
	testing.expect(t, k.e.current == two)
	testkit.press(&k, "\x1bgb")
	testing.expect(t, k.e.message.error, "no list is left")
}

@(test)
the_list_follows_in_its_own_pane :: proc(t: ^testing.T) {
	dir := files(t, "lists-pane")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	list := make_list(&k, "[places]", listed(dir))
	testkit.press(&k, ":vsp\r")
	testkit.press(&k, fmt.tprintf(":e %s/a\r", dir))
	testkit.press(&k, "]q]q]q")
	expect_at(t, &k, "/b", 1)
	testkit.press(&k, "\x17h")
	testing.expect(t, k.e.current == list, "the other pane still has the list")
	testing.expect_value(t, line(&k), 6)
}

@(test)
a_filter_hides_and_leaves_the_text :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "alpha\nbeta\nAlpine\ngamma\nalps\n")
	before := testkit.text(&k)

	// It follows the typing.
	testkit.press(&k, "4GgFal")
	testing.expect(t, k.e.prompt.active)
	testing.expect_value(t, testkit.row(&k, 0), "  1 alpha")
	testing.expect_value(t, testkit.row(&k, 1), "  3 Alpine")
	testing.expect_value(t, testkit.row(&k, 2), "  5 alps")
	testkit.press(&k, "ps")
	testing.expect_value(t, testkit.row(&k, 0), "  5 alps")
	// What matches nothing leaves the last view while typing.
	testkit.press(&k, "xx")
	testing.expect_value(t, testkit.row(&k, 0), "  5 alps")
	// Esc gives it up, cursor and all.
	testkit.press(&k, "\x1b")
	testing.expect_value(t, testkit.row(&k, 1), "  2 beta")
	testing.expect_value(t, line(&k), 4)

	// Enter keeps it, and the status line says so.
	testkit.press(&k, "gF^al\r")
	testing.expect_value(t, k.e.message.text, "3 of 5 lines match ^al")
	testing.expect(t, strings.contains(testkit.row(&k, 22), "[filter: ^al, gF Enter clears]"), testkit.row(&k, 22))
	testkit.press(&k, "ggj")
	testing.expect_value(t, line(&k), 3)
	testing.expect_value(t, testkit.text(&k), before)
	testing.expect(t, !editor.modified(k.e.current) || k.e.current.path == "")

	// No match: the filter from before comes back, also in the status line.
	testkit.press(&k, "gFzzz\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.message.text, "No line matches zzz")
	testing.expect_value(t, testkit.row(&k, 1), "  3 Alpine")
	testkit.press(&k, "gFgam\x1b")
	testing.expect_value(t, testkit.row(&k, 1), "  3 Alpine")

	// An expression that is none is plain text, and capitals count once typed.
	testkit.press(&k, "gFAlp\r")
	testing.expect_value(t, testkit.row(&k, 0), "  3 Alpine")
	testkit.press(&k, ":filter (al\r")
	testing.expect_value(t, k.e.message.text, "No line matches (al")

	testkit.press(&k, "gF\r")
	testing.expect_value(t, k.e.message.text, "All lines are shown")
	testing.expect_value(t, testkit.row(&k, 1), "  2 beta")
	testing.expect(t, !strings.contains(testkit.row(&k, 22), "filter"))
	testkit.press(&k, "gF\r")
	testing.expect_value(t, k.e.message.text, "No filter")
}

@(test)
saving_a_filtered_directory_sees_every_line :: proc(t: ^testing.T) {
	dir := files(t, "lists-directory")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, dir)

	// The hidden number before a name is not what is matched.
	testkit.press(&k, ":filter 1\r")
	testing.expect(t, k.e.message.error, k.e.message.text)
	testkit.press(&k, "gFb\r")
	testing.expect_value(t, testkit.row(&k, 0), "  2 b")
	testing.expect_value(t, testkit.row(&k, 1), "")
	testkit.press(&k, "Abb\x1b:w\r")
	testing.expect(t, k.e.consent.active)
	testing.expect_value(t, testkit.row(&k, 0), "rename  b  ->  bbb")
	testing.expect_value(t, testkit.row(&k, 1), "")
	testkit.press(&k, "y")
	for name in ([]string{"a", "bbb", "c"}) do testing.expect_value(t, testkit.content(dir, name), "1\n2\n3\n4\n")

	// Enter goes on from the filtered line.
	testkit.press(&k, "gFc\r\r")
	expect_at(t, &k, "/c", 1)
}

@(test)
git_buffers_can_be_filtered :: proc(t: ^testing.T) {
	dir := files(t, "lists-git")
	defer testkit.discard(dir)
	result := disk.run_command({"git", "init", "-q", dir})
	testing.expect(t, result.ok && result.exit_code == 0, "git init")
	disk.free_process_result(&result)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, dir)
	testkit.press(&k, "gs")
	testing.expect(t, strings.has_prefix(k.e.current.path, "git://"), k.e.current.path)
	before := testkit.text(&k)
	testkit.press(&k, "gFb$\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect(t, strings.has_suffix(testkit.row(&k, 0), "b"), testkit.row(&k, 0))
	testing.expect_value(t, testkit.row(&k, 1), "")
	testing.expect_value(t, testkit.text(&k), before)
}

@(test)
hidden_places_are_passed_over :: proc(t: ^testing.T) {
	dir := files(t, "lists-hidden")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	make_list(&k, "[places]", listed(dir))
	testkit.press(&k, "gFa:4|c:3\r]q")
	expect_at(t, &k, "/a", 4)
	testkit.press(&k, "]q")
	expect_at(t, &k, "/c", 3)
	testkit.press(&k, "]q")
	testing.expect(t, k.e.message.error)
	// The filter is still there on the way back.
	testkit.press(&k, "gb")
	testing.expect(t, strings.contains(testkit.row(&k, 22), "filter: a:4|c:3"))
}

@(private = "file")
shown :: proc(k: ^testkit.Kit) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 20 {
		text := strings.trim_space(testkit.row(k, i))
		if text == "" do break
		_, _, rest := strings.partition(text, " ")
		fmt.sbprintf(&b, "%s ", rest)
	}
	return strings.to_string(b)
}

// comes_to_rest tells whether every timer runs out. Other features may have one
// pending for a file just opened; one that is armed again and again never ends.
comes_to_rest :: proc(k: ^testkit.Kit) -> bool {
	return testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return editor.timeout_ms(&k.e) == -1})
}

@(test)
a_growing_list_stays_filtered :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	list := make_list(&k, "[grows]", "a1\nb1")
	testkit.press(&k, "gFa\r")
	testing.expect_value(t, shown(&k), "a1 ")

	editor.append_text(&k.e, list, "\na2\nb2")
	grown :: proc(k: ^testkit.Kit) -> bool {return shown(k) == "a1 a2 "}
	editor.collect(&k.e)
	testing.expect(t, testkit.wait_until(&k, grown), shown(&k))
	testing.expect_value(t, editor.timeout_ms(&k.e), -1)

	// Not in focus while it grows.
	testkit.press(&k, ":e other\r")
	editor.append_text(&k.e, list, "\nb3\na3")
	editor.collect(&k.e)
	testkit.row(&k, 0)
	testing.expect(t, comes_to_rest(&k))
	testkit.press(&k, "gb")
	testing.expect(t, testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return shown(k) == "a1 a2 a3 "}), shown(&k))

	// A line under edit stays in view, however the list grows, and nothing
	// runs because of it.
	testkit.press(&k, "ggcwzz\x1b")
	editor.append_text(&k.e, list, "\na4\nb4")
	editor.collect(&k.e)
	testing.expect_value(t, shown(&k), "zz a2 a3 a4 b4 ")
	testing.expect(t, comes_to_rest(&k))

	// An open prompt is no reason to wake up again and again either.
	testkit.press(&k, "u:")
	testkit.row(&k, 0)
	testing.expect(t, comes_to_rest(&k))
	testkit.press(&k, "\x1b")

	// A new list under the same name starts without the filter.
	make_list(&k, "[grows]", "c\nd")
	testkit.press(&k, "")
	testing.expect_value(t, shown(&k), "c d ")
}

@(test)
keys_wait_for_the_filter_of_a_long_text :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200_000 do fmt.sbprintf(&b, "line %d\n", i)
	testkit.put(&k, strings.to_string(b))

	begin := time.tick_now()
	testkit.send(&k, "gF9999$\r")
	testing.expect(t, time.tick_since(begin) < 500 * time.Millisecond, "the keys themselves are quick")
	testkit.press(&k, "gg2j")
	testing.expect_value(t, line(&k), 30_000)

	// Esc gives up the wait, and what was there before stays.
	testkit.send(&k, ":filter 7\r")
	testing.expect(t, k.e.hold.active)
	testkit.send(&k, "\x1b")
	testing.expect_value(t, k.e.message.text, "Cancelled")
	testkit.press(&k, "")
	testing.expect(t, strings.has_suffix(testkit.row(&k, 1), "line 19999"), testkit.row(&k, 1))

	// Leaving in the middle of it is fine.
	testkit.send(&k, "gFline 12")
}
