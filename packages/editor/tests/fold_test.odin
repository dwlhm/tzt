package editor_tests

import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
folds :: proc(t: ^testing.T, k: ^testkit.Kit, want: ..editor.Line_Range, loc := #caller_location) {
	got := editor.hidden_ranges(k.e.current)
	testing.expect_value(t, len(got), len(want), loc = loc)
	for r, i in want do if i < len(got) do testing.expect_value(t, got[i], r, loc = loc)
}

@(test)
features_close_folds_in_every_view :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 40, 40)
	defer testkit.stop(&k)
	testkit.put(&k, "0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
	d := k.e.current
	testkit.press(&k, ":sp\r") // another view, with its cursor on line 0
	testkit.press(&k, "6G")
	editor.fold_lines(&k.e, d, {2, 3})
	folds(t, &k, {2, 3})
	editor.fold_lines(&k.e, d, {5, 6}) // the cursor is there
	folds(t, &k, {2, 3})
	editor.fold_lines(&k.e, d, {8, 8})
	editor.fold_lines(&k.e, d, {3, 4}) // crosses another
	folds(t, &k, {2, 3}, {8, 8})
	editor.fold_lines(&k.e, d, {1, 3}) // around another
	folds(t, &k, {1, 3}, {8, 8})
	for bad in ([]editor.Line_Range{{0, 3}, {4, 3}, {9, 10}, {-1, 2}}) do editor.fold_lines(&k.e, d, bad)
	folds(t, &k, {1, 3}, {8, 8})

	testkit.press(&k, ":pane-up\r")
	testing.expect_value(t, d.view.cursor, 0)
	folds(t, &k, {1, 3}, {8, 8})
	testkit.press(&k, "za")
	folds(t, &k, {8, 8})
	testkit.press(&k, ":pane-down\r")
	folds(t, &k, {1, 3}, {8, 8}) // what the person opens is open in one view
	editor.draw(&k.e)
}

@(test)
folds_leave_the_lines_of_others_alone :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 20, 40)
	defer testkit.stop(&k)
	testkit.put(&k, "0\n1\n2\n3\n4\n5")
	d := k.e.current
	testing.expect(t, editor.set_hidden(&k.e, d, "filter", d.version, {{3, 4}}))
	editor.fold_lines(&k.e, d, {1, 2})
	folds(t, &k, {3, 4})
}
