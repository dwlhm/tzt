package editor_tests

// The hint: one line of help that never covers the line it is about.

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
expect_row :: proc(t: ^testing.T, k: ^testkit.Kit, row: int, want: string, loc := #caller_location) {
	got := testkit.row(k, row)
	testing.expectf(t, strings.contains(got, want), "row %d: %q, not %q", row, got, want, loc = loc)
}

@(test)
hint_keeps_off_a_wrapped_line :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, rows = 10, columns = 24)
	defer testkit.stop(&k)
	// Twenty columns are left for the text, so the second line takes three rows.
	testkit.put(&k, "above\n0123456789012345678901234567890123456789end\nbelow")
	testkit.press(&k, "jfe")
	editor.hint_show(&k.e, "f(a, b)", {2, 3})
	expect_row(t, &k, 0, "f(a, b)")
	expect_row(t, &k, 1, "0123456789")
	expect_row(t, &k, 3, "end")
	mark := k.e.display.next[k.e.display.cursor.column + 2]
	testing.expect(t, .Underline in mark.style.attrs, "the mark stands out")
	testing.expect(t, .Underline not_in k.e.display.next[k.e.display.cursor.column].style.attrs)

	// At the top it goes below the last row of the line, and a popup below it.
	testkit.press(&k, "ggdd$")
	editor.hint_show(&k.e, "f(a, b)", {2, 3})
	editor.popup_show(&k.e, .Cursor, {"one", "two", "three", "four", "five", "six"})
	expect_row(t, &k, 0, "0123456789")
	expect_row(t, &k, 2, "end")
	expect_row(t, &k, 3, "f(a, b)")
	expect_row(t, &k, 4, "one")
	expect_row(t, &k, 7, "four") // as many as there is room for
	editor.popup_close(&k.e)
	editor.hint_close(&k.e)
	expect_row(t, &k, 3, "below")
}

@(test)
hint_and_popup_share_little_room :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, rows = 7, columns = 30)
	defer testkit.stop(&k)
	testkit.put(&k, "1\n2\n3\n4\n5")
	testkit.press(&k, "G")
	editor.hint_show(&k.e, "hint", {})
	editor.popup_show(&k.e, .Cursor, {"one", "two", "three", "four", "five", "six"})
	expect_row(t, &k, 0, "one")
	expect_row(t, &k, 2, "three")
	expect_row(t, &k, 3, "hint")
	expect_row(t, &k, 4, "5")

	// One row for text: nothing may be drawn over it.
	editor.set_size(&k.e, 3, 30)
	expect_row(t, &k, 0, "5")
	editor.set_size(&k.e, 7, 30)
	editor.popup_close(&k.e)
	testkit.press(&k, "gg")

	// Wider than the screen, the mark stays in view.
	editor.hint_show(&k.e, "0123456789012345678901234567890123456789é, last)", {40, 42})
	expect_row(t, &k, 1, "9é")
	testing.expect(t, strings.has_prefix(testkit.row(&k, 1), "…"))
	editor.hint_show(&k.e, "0123456789012345678901234567890123456789", {0, 40})
	expect_row(t, &k, 1, "012345678901234567890123456789")
}

@(test)
settle_hook_runs_after_every_key :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	seen := -1
	editor.add_hook(&k.e, {data = &seen, on_settle = proc(e: ^editor.Editor, data: rawptr) {(^int)(data)^ = e.current.view.cursor}})
	testkit.put(&k, "abc")
	testkit.press(&k, "l")
	testing.expect_value(t, seen, 1)
	testkit.press(&k, "$")
	testing.expect_value(t, seen, 2)
}
