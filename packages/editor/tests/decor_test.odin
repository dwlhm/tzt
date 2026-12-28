package editor_tests

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
RED :: editor.Style{fg = 2}
@(private = "file")
BLUE :: editor.Style{fg = 5}

@(private = "file")
TEXT :: "# Title\nsome **bold** words\nlast"

@(private = "file")
begin :: proc(t: ^testing.T, k: ^testkit.Kit, columns: int) -> ^editor.Document {
	testkit.start(k, 24, columns)
	testkit.put(k, TEXT)
	testkit.press(k, "G") // the last line is the one that is edited
	d := k.e.current
	d.bare = true
	ok := editor.set_decor(d, d.version, {{0, 2, "", {}}, {13, 15, "", {}}, {19, 21, "", {}}, {28, 32, "END", RED}}, {
		{line = 0, first = "━ ", fill = "━", tail = " 3 s", style = BLUE},
		{line = 1, first = "> ", rest = "| ", style = RED},
	})
	testing.expect(t, ok)
	return d
}

@(test)
decor_is_as_wide_as_it_looks :: proc(t: ^testing.T) {
	for wanted in ([]struct {
		text:  string,
		cells: int,
	}{{"", 0}, {"a", 1}, {"a ~", 3}, {"ae\u0301b", 3}, {"漢a", 3}, {"a漢", 3}, {"── x", 4}, {"a\x01", 3}, {"👍🏽!", 3}}) {
		testing.expectf(t, editor.cells_of(wanted.text) == wanted.cells, "%q: %d", wanted.text, editor.cells_of(wanted.text))
	}

	// As many bytes with the same end, but not the same width.
	k: testkit.Kit
	testkit.start(&k, 24, 40)
	defer testkit.stop(&k)
	testkit.put(&k, "12345678")
	d := k.e.current
	testing.expect(t, editor.set_decor(d, d.version, {{0, 1, "漢a", {}}, {1, 2, "bcda", {}}, {2, 3, "漢a", {}}, {3, 4, "", {}}}, {}))
	for cells, i in ([]int{3, 4, 3, 0}) do testing.expect_value(t, d.decor.swaps[i].cells, cells)
	testing.expect_value(t, d.decor.swaps[2].text, "漢a")
}

@(test)
decor_is_drawn_and_the_text_stays :: proc(t: ^testing.T) {
	k: testkit.Kit
	d := begin(t, &k, 20)
	defer testkit.stop(&k)
	testing.expect_value(t, testkit.row(&k, 0), "━ Title━━━━━━━━━ 3 s")
	testing.expect_value(t, testkit.row(&k, 1), "> some bold words")
	testing.expect_value(t, testkit.row(&k, 2), "END") // the cursor is there
	testing.expect_value(t, k.e.display.next[0].style, BLUE)
	testing.expect_value(t, k.e.display.next[20].style, RED)
	testing.expect_value(t, testkit.text(&k), TEXT)

	testkit.press(&k, "k")
	testing.expect_value(t, testkit.row(&k, 1), "> some bold words")
	testkit.press(&k, "v")
	testing.expect_value(t, testkit.row(&k, 1), "> some bold words")
	testkit.press(&k, "\x1bi") // only what is typed in shows its text
	testing.expect_value(t, testkit.row(&k, 0), "━ Title━━━━━━━━━ 3 s")
	testing.expect_value(t, testkit.row(&k, 1), "> some **bold**")
	testing.expect_value(t, testkit.row(&k, 2), "| words")
	testing.expect_value(t, testkit.row(&k, 3), "END")
	testkit.press(&k, "\x1b")
	testing.expect_value(t, testkit.row(&k, 1), "> some bold words")

	// What is copied is the text.
	testkit.press(&k, "yyGp")
	testing.expect_value(t, testkit.text(&k), TEXT + "\nsome **bold** words")
	testing.expect_value(t, testkit.row(&k, 0), "# Title") // it was for the text before
	testing.expect(t, !editor.set_decor(d, d.version - 1, {}, {}))
}

@(test)
decor_follows_the_width :: proc(t: ^testing.T) {
	k: testkit.Kit
	d := begin(t, &k, 11)
	defer testkit.stop(&k)
	testing.expect_value(t, testkit.row(&k, 0), "━ Title 3 s")
	testing.expect_value(t, testkit.row(&k, 1), "> some bold")
	testing.expect_value(t, testkit.row(&k, 2), "| words")
	editor.set_size(&k.e, 24, 9)
	testing.expect_value(t, testkit.row(&k, 0), "━ Title━━") // no room for the tail
	editor.set_size(&k.e, 24, 3)
	testing.expect_value(t, testkit.row(&k, 0), "Tit") // nor for what is before
	editor.set_size(&k.e, 24, 60)
	d.measure = 20
	testing.expect_value(t, testkit.row(&k, 0), "━ Title━━━━━━━━━ 3 s")
	testkit.press(&k, ":set wrap off\r")
	testing.expect_value(t, testkit.row(&k, 0), "# Title")
}

@(test)
figures_stand_in_for_their_lines :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 30)
	defer testkit.stop(&k)
	testkit.put(&k, "top\n[fig\nure]\nend\n")
	d := k.e.current
	testkit.press(&k, "gg")
	runs := []editor.Decor_Run{{0, "one", RED}, {0, "!", BLUE}, {2, "three", RED}, {5, "six", BLUE}}
	testing.expect(t, editor.set_decor(d, d.version, nil, nil, {{first = 1, last = 2, rows = 6, runs = runs}}))
	expect :: proc(t: ^testing.T, k: ^testkit.Kit, want: ..string, loc := #caller_location) {
		for row, i in want do testing.expect_value(t, testkit.row(k, i), row, loc = loc)
	}
	expect(t, &k, "  1 top", "  2 one!", "", "    three", "", "", "    six", "  4 end")
	testing.expect_value(t, k.e.display.next[30 + 4].style, RED)
	testing.expect_value(t, k.e.display.next[30 + 7].style, BLUE)
	testkit.press(&k, "vG")
	editor.draw(&k.e)
	testing.expect_value(t, k.e.display.next[30 + 4].style.bg, k.e.theme.selection.bg)
	testkit.press(&k, "\x1bgg")

	// It stays while the cursor goes through it, three rows for each line, and
	// opens to be typed in.
	for row in ([]int{1, 4, 7}) {
		testkit.press(&k, "j")
		editor.draw(&k.e)
		testing.expect_value(t, k.e.display.cursor.row, row)
		expect(t, &k, "  1 top", "  2 one!", "", "    three", "", "", "    six", "  4 end")
	}
	testing.expect(t, editor.click_at(&k.e, 5, 9))
	editor.draw(&k.e)
	testing.expect_value(t, k.e.display.cursor.row, 5)
	testkit.press(&k, "i")
	expect(t, &k, "  1 top", "  2 [fig", "  3 ure]", "  4 end")
	testkit.press(&k, "\x1b")
	expect(t, &k, "  1 top", "  2 one!")
	testkit.press(&k, "G")

	// In another pane it stays, and in a low one its rows scroll.
	testkit.press(&k, ":sp\rk")
	editor.draw(&k.e)
	shown := 0
	for i in 0 ..< 10 do if strings.contains(testkit.row(&k, i), "six") do shown += 1
	testing.expect_value(t, shown, 1)
	testkit.press(&k, ":only\rG")
	editor.set_size(&k.e, 5, 30)
	expect(t, &k, "    six", "  4 end")
}

// Scrolling passes a figure that is taller than the pane, both ways, whatever
// its text is: some of its rows have no character of their own.
@(test)
scrolling_passes_a_tall_figure :: proc(t: ^testing.T) {
	for source in ([]string{"![a picture](with/a/long/name.png)", "漢字漢字漢字漢字漢字漢字", "```x\na -> b -> c -> d -> e\n\n```"}) {
		for step in ([]int{1, 3, 5}) {
			k: testkit.Kit
			testkit.start(&k, 12, 40)
			defer testkit.stop(&k)
			testkit.put(&k, strings.concatenate({"top\n", source, "\nend\n"}, context.temp_allocator))
			d := k.e.current
			lines := strings.count(source, "\n")
			testing.expect(t, editor.set_decor(d, d.version, nil, nil, {{first = 1, last = 1 + lines, rows = 25, runs = {{0, "first", RED}, {24, "last", RED}}}}))
			testkit.press(&k, "gg")
			for direction in ([]int{1, -1}) {
				seen: [2]bool
				for _ in 0 ..< 30 {
					for row in 0 ..< 10 {
						seen[0] |= strings.contains(testkit.row(&k, row), "first")
						seen[1] |= strings.contains(testkit.row(&k, row), "last")
					}
					editor.scroll(&k.e, direction * step)
					editor.draw(&k.e)
				}
				testing.expectf(t, seen == {true, true}, "%q by %d: %v", source, direction * step, seen)
				at := strings.index(testkit.text(&k), "end") if direction > 0 else 0
				testing.expectf(t, d.view.cursor >= at if direction > 0 else d.view.cursor < 4, "%q by %d: stuck at %d", source, direction * step, d.view.cursor)
			}
		}
	}
}

@(test)
clicks_and_selections_see_through_decor :: proc(t: ^testing.T) {
	k: testkit.Kit
	d := begin(t, &k, 20)
	defer testkit.stop(&k)
	editor.draw(&k.e)
	testing.expect(t, editor.click_at(&k.e, 1, 8)) // the o of bold
	testing.expect_value(t, d.view.cursor, strings.index(TEXT, "old"))
	testkit.press(&k, "ggvG")
	editor.draw(&k.e)
	testing.expect_value(t, k.e.display.next[20 + 7].style, k.e.theme.selection)
	editor.clear_decor(d)
	testing.expect_value(t, testkit.row(&k, 0), "# Title")
}
