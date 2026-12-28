package editor_tests

import "core:testing"
import "tzt:buffer"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
Replaced :: struct {
	start, end: int,
	text:       string,
}

@(private = "file")
change :: proc(k: ^testkit.Kit, d: ^editor.Document, changes: []Replaced) {
	edits := make([]buffer.Edit, len(changes), context.temp_allocator)
	for c, i in changes do edits[i] = {c.start, c.end, rope.from_bytes(&k.e.pool, transmute([]u8)c.text)}
	editor.change_document(&k.e, d, edits)
	for edit in edits do rope.release(&k.e.pool, edit.text)
}

@(test)
cursors_stay_with_the_text_that_a_program_changes :: proc(t: ^testing.T) {
	Case :: struct {
		cursor:  int,
		changes: []Replaced,
		after:   int,
	}
	TEXT :: "one\n  two\nthree\n" // t of two: 6
	for c in ([]Case{
		{6, {{0, 3, "1"}}, 4},
		{6, {{0, 0, "new\n"}, {4, 6, "\t"}}, 9}, // the t behind the tab
		{6, {{6, 6, "x"}}, 7}, // right before it
		{6, {{7, 9, ""}, {10, 15, "3"}}, 6}, // only behind it
		{6, {}, 6},
		// What it is on is replaced: it keeps the line and the column.
		{6, {{0, 16, "ONE\n  TWO\nTHREE\n"}}, 6},
		{6, {{0, 16, "one longer\n  TWO\n"}}, 13},
		{12, {{0, 16, "a\nb\nc\nd\n"}}, 5}, // the end of a shorter line
		{12, {{0, 16, "one\n"}}, 4}, // there are fewer lines
		{12, {{0, 16, ""}}, 0},
		{7, {{0, 0, "ab"}, {6, 9, "漢"}}, 8}, // not in a character
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, TEXT)
		editor.move(k.e.current, c.cursor)
		change(&k, k.e.current, c.changes)
		testing.expectf(t, k.e.current.view.cursor == c.after, "%v: %d in %q", c, k.e.current.view.cursor, testkit.text(&k))
	}
}

// Another document changes while somebody types in this one.
@(test)
a_change_elsewhere_does_not_touch_the_one_in_focus :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "one\ntwo\nthree\n")
	d := k.e.current
	testkit.press(&k, "jj:split\r")
	third := editor.new_scratch(&k.e, "third", {}, nil, nil)
	here := editor.new_scratch(&k.e, "here", {}, nil, nil)
	testing.expect(t, k.e.previous == third)

	testkit.press(&k, "iab")
	change(&k, d, {{0, 0, "zero\n"}})
	testing.expect(t, k.e.current == here && k.e.previous == third, "focus and Ctrl-^ stay")
	testkit.press(&k, "cd\e")
	testing.expect_value(t, testkit.text(&k), "abcd")
	testkit.press(&k, "u") // still one step
	testing.expect_value(t, testkit.text(&k), "")

	// Both the document's own cursor and that of the pane went along.
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 3)
	panes := 0
	for node in ([]^editor.Split_Node{k.e.root_pane.first, k.e.root_pane.second}) do if node.pane.document == d {
		testing.expect_value(t, rope.line_of(d.text, node.pane.view.cursor), 3)
		panes += 1
	}
	testing.expect_value(t, panes, 1)
	editor.show(&k.e, d)
	testing.expect_value(t, testkit.text(&k), "zero\none\ntwo\nthree\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "one\ntwo\nthree\n")
}
