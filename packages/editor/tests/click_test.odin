package editor_tests

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

// Behind the end there is nothing to see, so the last row stops at the bottom.
@(test)
scrolling_down_ends_with_the_text :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 20) // 10 rows of text
	defer testkit.stop(&k)
	d := k.e.current
	lines :: proc(count: int) -> string {
		return strings.trim_right(strings.repeat("line\n", count, context.temp_allocator), "\n")
	}
	line :: proc(d: ^editor.Document, at: int) -> int {return rope.line_of(d.text, at)}
	for step in ([]int{1, 3, 8, 100}) {
		testkit.put(&k, lines(25))
		for _ in 0 ..< 40 {
			editor.scroll(&k.e, step)
			editor.draw(&k.e)
		}
		testing.expect_value(t, line(d, d.view.top), 15)
		testing.expect_value(t, line(d, d.view.cursor), 24) // the cursor still gets there
		testing.expect_value(t, testkit.row(&k, 9), " 25 line")
		editor.scroll(&k.e, -step)
		testing.expect_value(t, line(d, d.view.top), max(15 - step, 0))
	}

	// All of it is in view already.
	testkit.put(&k, lines(4))
	editor.scroll(&k.e, 3)
	testing.expect_value(t, d.view.top, 0)
	testing.expect_value(t, line(d, d.view.cursor), 3)
	testkit.put(&k, "")
	editor.scroll(&k.e, 3)
	testing.expect_value(t, d.view.top, 0)

	// What was put at the top on purpose does not jump back.
	testkit.put(&k, lines(25))
	testkit.press(&k, "Gzt")
	editor.scroll(&k.e, 3)
	editor.draw(&k.e)
	testing.expect_value(t, line(d, d.view.top), 24)

	// Rows count, not lines: the last line fills two and a half screens.
	testkit.put(&k, strings.concatenate({"one\n", strings.repeat("0123456789abcdef", 25, context.temp_allocator)}, context.temp_allocator))
	for _ in 0 ..< 20 do editor.scroll(&k.e, 3)
	editor.draw(&k.e)
	testing.expect_value(t, d.view.top, 4 + 15 * 16)
}

// The rows are "one two ","three 漢字 " and "x"; the gutter has 4 columns.
@(test)
a_click_goes_to_the_character_under_it :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 24, 16)
	defer testkit.stop(&k)
	testkit.put(&k, "one two three 漢字 x\ty")
	editor.set_size(&k.e, 24, 14)
	testing.expect_value(t, testkit.row(&k, 0), "  1 one two")
	testing.expect_value(t, testkit.row(&k, 1), "    three 漢字")
	testing.expect_value(t, testkit.row(&k, 2), "    x       y")
	Case :: struct {
		row, column, want: int,
	}
	cases := []Case {
		{0, 4, 0},
		{0, 9, 5}, // in the middle of a word
		{0, 11, 7}, // the blank at the end of the row
		{0, 13, 7}, // right of it: not on the next row
		{0, 0, 0}, // in the gutter
		{1, 4, 8},
		{1, 7, 11},
		{1, 10, 14}, // both halves of a wide character
		{1, 11, 14},
		{1, 12, 17},
		{2, 4, 21},
		{2, 8, 22}, // in a tab
		{2, 12, 23},
	}
	for c in cases {
		testing.expect(t, editor.click_at(&k.e, c.row, c.column))
		testing.expectf(t, k.e.current.view.cursor == c.want, "a click on %d, %d goes to %d, not %d", c.row, c.column, k.e.current.view.cursor, c.want)
	}
}
