package editor_tests

import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// The rows are "one two ", "three 漢字 " and "x"; the gutter has 4 columns.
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
