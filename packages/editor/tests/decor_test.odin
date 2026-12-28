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
decor_is_drawn_and_the_text_stays :: proc(t: ^testing.T) {
	k: testkit.Kit
	d := begin(t, &k, 20)
	defer testkit.stop(&k)
	testing.expect_value(t, testkit.row(&k, 0), "━ Title━━━━━━━━━ 3 s")
	testing.expect_value(t, testkit.row(&k, 1), "> some bold words")
	testing.expect_value(t, testkit.row(&k, 2), "last") // the cursor is there
	testing.expect_value(t, k.e.display.next[0].style, BLUE)
	testing.expect_value(t, k.e.display.next[20].style, RED)
	testing.expect_value(t, testkit.text(&k), TEXT)

	testkit.press(&k, "k")
	testing.expect_value(t, testkit.row(&k, 1), "> some **bold**")
	testing.expect_value(t, testkit.row(&k, 2), "| words")
	testing.expect_value(t, testkit.row(&k, 3), "END")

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
