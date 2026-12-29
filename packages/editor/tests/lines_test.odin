package editor_tests

// What is attached to lines: signs next to them, and which are hidden.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
cursor_line :: proc(k: ^testkit.Kit) -> int {
	d := k.e.current
	return rope.line_of(d.text, d.view.cursor) + 1
}

// ten makes a document of ten lines: l1 to l10.
@(private = "file")
ten :: proc(k: ^testkit.Kit) -> ^editor.Document {
	testkit.put(k, "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n")
	return k.e.current
}

@(private = "file")
hide :: proc(t: ^testing.T, k: ^testkit.Kit, ranges: ..editor.Line_Range, reveal := editor.Reveal.Range, loc := #caller_location) {
	d := k.e.current
	testing.expect(t, editor.set_hidden(&k.e, d, "test", d.version, ranges, reveal), loc = loc)
}

// expect_rows checks the start of the screen, without the space after numbers.
@(private = "file")
expect_rows :: proc(t: ^testing.T, k: ^testkit.Kit, want: ..string, loc := #caller_location) {
	for text, i in want do testing.expect_value(t, strings.trim_space(testkit.row(k, i)), text, loc)
}

@(test)
signs_have_a_column_while_there_are_any :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := ten(&k)
	testing.expect_value(t, testkit.row(&k, 1), "  2 l2")
	add := editor.Sign{1, '+', k.e.theme.sign_add}
	testing.expect(t, !editor.set_signs(d, "git", d.version - 1, {add}))
	testing.expect(t, editor.set_signs(d, "git", d.version, {add, {4, '▎', k.e.theme.sign_change}}))
	testing.expect_value(t, testkit.row(&k, 0), "   1 l1")
	testing.expect_value(t, testkit.row(&k, 1), "+  2 l2")
	testing.expect_value(t, testkit.row(&k, 4), "▎  5 l5")
	testing.expect_value(t, k.e.display.next[k.e.display.columns].style, k.e.theme.sign_add)

	// A click lands where the text is now.
	testing.expect(t, editor.click_at(&k.e, 1, 6))
	testing.expect_value(t, d.view.cursor, 4)

	// They move with their lines and go with them.
	testkit.press(&k, "ggOnew\x1b")
	testing.expect_value(t, testkit.row(&k, 2), "+  3 l2")
	testing.expect_value(t, testkit.row(&k, 5), "▎  6 l5")
	testkit.press(&k, "jjdd")
	testing.expect_value(t, testkit.row(&k, 2), "   3 l3")
	testing.expect_value(t, testkit.row(&k, 4), "▎  5 l5")
	_, ok := editor.sign_at(d, 2)
	testing.expect(t, !ok)

	// The layer added last wins; the others show through where it has none.
	testing.expect(t, editor.set_signs(d, "marks", d.version, {{0, 'm', {}}, {4, 'n', {}}}))
	testing.expect_value(t, testkit.row(&k, 0), "m  1 new")
	testing.expect_value(t, testkit.row(&k, 4), "n  5 l5")
	editor.clear_signs(d, "marks")
	editor.clear_signs(d, "marks")
	testing.expect_value(t, testkit.row(&k, 4), "▎  5 l5")
	testing.expect(t, editor.set_signs(d, "git", d.version, nil))
	testing.expect_value(t, testkit.row(&k, 4), "  5 l5")

	// Only the first row of a wrapped line has the sign, and a narrow pane none.
	testkit.press(&k, ":%d\r")
	testkit.put(&k, "aaaaaaaaaaaaaaaaaaaaaaaa\n")
	testing.expect(t, editor.set_signs(d, "git", d.version, {{0, '~', {}}}))
	editor.set_size(&k.e, 10, 14)
	testing.expect_value(t, testkit.row(&k, 0), "~  1 aaaaaaaaa")
	testing.expect_value(t, testkit.row(&k, 1), "     aaaaaaaaa")
	editor.set_size(&k.e, 10, 10)
	testing.expect_value(t, testkit.row(&k, 0), "  1 aaaaaa")
}

@(test)
hidden_lines_are_stepped_over :: proc(t: ^testing.T) {
	for wrap in ([]bool{true, false}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		d := ten(&k)
		k.e.options.wrap = wrap
		hide(t, &k, {2, 4}, {7, 7})
		before := testkit.text(&k)
		expect_rows(t, &k, "1 l1", "2 l2", "6 l6", "7 l7", "9 l9", "10 l10", "")
		testing.expect_value(t, editor.hidden_owner(d.view), "test")

		Step :: struct {
			keys: string,
			line: int,
		}
		for step in ([]Step {
			{"j", 2}, {"j", 6}, {"2j", 9}, {"k", 7}, {"3k", 1}, {"3\r", 7},
			{"gg", 1}, {"G", 10}, {"2Gw", 6}, {"b", 2}, {"$w", 6}, {"}", 10}, {"{", 1},
			{"2Gl", 2}, {"\x04", 10}, {"\x15", 1},
		}) {
			testkit.press(&k, step.keys)
			testing.expectf(t, cursor_line(&k) == step.line, "%q (wrap %v): line %d, want %d", step.keys, wrap, cursor_line(&k), step.line)
		}
		testing.expect_value(t, len(editor.hidden_ranges(d)), 2)

		// Clicks and scrolling follow the rows on screen, here three.
		editor.set_size(&k.e, 5, 80)
		editor.click_at(&k.e, 2, 5)
		testing.expect_value(t, cursor_line(&k), 6)
		editor.scroll(&k.e, 3)
		testing.expect_value(t, cursor_line(&k), 10)
		expect_rows(t, &k, "7 l7", "9 l9", "10 l10")
		editor.scroll(&k.e, 3)
		expect_rows(t, &k, "7 l7", "9 l9", "10 l10")
		testing.expect_value(t, testkit.text(&k), before)
		editor.set_size(&k.e, 24, 80)

		// Relative numbers count what j and k count.
		k.e.options.relative_number = true
		testkit.press(&k, "gg")
		editor.draw(&k.e)
		testkit.press(&k, "6G")
		expect_rows(t, &k, "2 l1", "1 l2", "6 l6", "1 l7", "2 l9")
	}
}

@(test)
hidden_lines_live_with_edits :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := ten(&k)
	hide(t, &k, {2, 4}, {7, 7})

	// Edits elsewhere move the ranges; undo moves them back.
	testkit.press(&k, "ggOnew\x1b")
	expect_rows(t, &k, "1 new", "2 l1", "3 l2", "7 l6", "8 l7", "10 l9")
	testkit.press(&k, "u")
	expect_rows(t, &k, "1 l1", "2 l2", "6 l6", "7 l7", "9 l9")

	// A word or a line next to them goes alone; j takes what is between along.
	testkit.press(&k, "2Gdw")
	testing.expect(t, strings.has_prefix(testkit.text(&k), "l1\n\nl3\n"))
	testkit.press(&k, "udd")
	testing.expect(t, strings.has_prefix(testkit.text(&k), "l1\nl3\nl4\nl5\nl6\n"))
	expect_rows(t, &k, "1 l1", "5 l6")
	testkit.press(&k, "u2Gdj")
	testing.expect_value(t, testkit.text(&k), "l1\nl7\nl8\nl9\nl10\n")
	expect_rows(t, &k, "1 l1", "2 l7", "4 l9")
	testkit.press(&k, "u")
	expect_rows(t, &k, "1 l1", "2 l2", "3 l3", "4 l4", "5 l5", "6 l6", "7 l7", "9 l9") // touched: shown

	// An edit inside a range shows it, and no text is ever lost to sight.
	hide(t, &k, {0, 8})
	testing.expect_value(t, cursor_line(&k), 10)
	testkit.press(&k, "dd")
	testing.expect_value(t, len(editor.hidden_ranges(d)), 0)
	expect_rows(t, &k, "1 l1", "2 l2")
	testing.expect(t, !editor.set_hidden(&k.e, d, "test", d.version, {{0, 8}}), "nothing would be left")
	testing.expect(t, !editor.set_hidden(&k.e, d, "test", d.version, {{3, 20}}))
	testing.expect(t, !editor.set_hidden(&k.e, d, "test", d.version - 1, {{3, 4}}))
}

@(test)
a_jump_shows_where_it_ends :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := ten(&k)
	hide(t, &k, {2, 4}, {7, 7})
	testkit.press(&k, "/l4\r")
	testing.expect_value(t, cursor_line(&k), 4)
	expect_rows(t, &k, "1 l1", "2 l2", "3 l3", "4 l4", "5 l5", "6 l6", "7 l7", "9 l9")

	hide(t, &k, {1, 8}, reveal = .Line)
	testing.expect_value(t, cursor_line(&k), 1)
	testkit.press(&k, "5G")
	expect_rows(t, &k, "1 l1", "5 l5", "10 l10", "")
	testing.expect(t, editor.reveal_line(&k.e, 7))
	testing.expect(t, !editor.reveal_line(&k.e, 7))
	testing.expect(t, !editor.reveal_cursor(&k.e))
	expect_rows(t, &k, "1 l1", "5 l5", "8 l8", "10 l10", "")

	editor.clear_hidden(&k.e, d, "somebody else")
	testing.expect_value(t, editor.hidden_owner(d.view), "test")
	editor.clear_hidden(&k.e, d)
	testing.expect_value(t, editor.hidden_owner(d.view), "")
	testing.expect_value(t, len(d.hidden_sets), 0)
	expect_rows(t, &k, "1 l1", "2 l2")
}

@(test)
each_pane_hides_its_own_lines :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, rows = 22)
	defer testkit.stop(&k)
	d := ten(&k)
	hide(t, &k, {1, 8})
	testkit.press(&k, ":split\r")
	second := k.e.active_pane.pane.rect.row
	expect_rows(t, &k, "1 l1", "10 l10")
	testing.expect_value(t, testkit.row(&k, second + 1), " 10 l10")

	// Shown in one, still hidden in the other; edits reach both.
	testkit.press(&k, "5G")
	expect_rows(t, &k, "1 l1", "10 l10")
	testing.expect_value(t, testkit.row(&k, second + 1), "  2 l2")
	hide(t, &k, {4, 5})
	testkit.press(&k, "ggdd")
	expect_rows(t, &k, "9 l10")
	testing.expect_value(t, testkit.row(&k, second + 3), "  6 l7")
	testing.expect_value(t, len(d.hidden_sets), 2)

	testkit.press(&k, ":only\r")
	expect_rows(t, &k, "1 l2", "2 l3", "3 l4", "6 l7")
	hide(t, &k, {1, 1})
	testing.expect_value(t, len(d.hidden_sets), 1)
	// Not in focus: refused.
	editor.new_scratch(&k.e, "log://x", {}, nil, nil)
	testing.expect(t, !editor.set_hidden(&k.e, d, "test", d.version, {{1, 1}}))
	testing.expect(t, editor.close_document(&k.e, d))
}

@(test)
a_frame_costs_the_same_with_many_ranges :: proc(t: ^testing.T) {
	LINES :: 1_000_000
	k: testkit.Kit
	testkit.start(&k, rows = 60)
	defer testkit.stop(&k)
	bytes := make([]u8, LINES * 4)
	defer delete(bytes)
	for &b, i in bytes do b = '\n' if i % 4 == 3 else 'a' + u8(i % 3)
	d := editor.new_scratch(&k.e, "log://big", {}, nil, bytes)
	measure :: proc(k: ^testkit.Kit) -> time.Duration {
		testkit.press(k, "500000G")
		editor.draw(&k.e)
		ROUNDS :: 200
		begin := time.tick_now()
		for i in 0 ..< ROUNDS {
			testkit.send(k, "j" if i % 50 != 49 else "\x06")
			editor.draw(&k.e)
		}
		return time.tick_since(begin) / ROUNDS
	}
	plain := measure(&k)
	ranges := make([]editor.Line_Range, LINES / 10)
	defer delete(ranges)
	for &r, i in ranges do r = {i * 10 + 3, i * 10 + 8}
	testing.expect(t, editor.set_hidden(&k.e, d, "test", d.version, ranges))
	many := measure(&k)
	testing.expect_value(t, len(editor.hidden_ranges(d)), LINES / 10)
	begin := time.tick_now()
	testkit.send(&k, "500000Gix")
	for _ in 0 ..< 100 do testkit.send(&k, "y")
	typed := time.tick_since(begin) / 101
	fmt.printfln("key and frame: %v, with 100k hidden ranges %v; a typed key %v", plain, many, typed)
	testing.expect(t, many < 10 * plain)
	testing.expect(t, typed < 10 * plain)
}
