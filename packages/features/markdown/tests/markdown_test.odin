package markdown_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:features/markdown"
import "tzt:testkit"

@(private = "file")
TEXT :: "# Head\n\nA **word**.\n\n```odin\nx := 1\n```\n"

@(private = "file")
rows :: proc(t: ^testing.T, k: ^testkit.Kit, want: ..string, loc := #caller_location) {
	for row, i in want do testing.expect_value(t, testkit.row(k, i), row, loc = loc)
}

@(test)
a_file_is_shown_with_a_form :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "markdown")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.md", TEXT)
	testkit.write(t, dir, "a.txt", TEXT)
	k: testkit.Kit
	testkit.start(&k, 20, 24)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a.md", dir))
	rows(t, &k, "  1 Head", "  2 ────────────────────", "  3 A word.", "  4", "  5 ╭─ odin ────────────","  6 │ x := 1", "  7 ╰───────────────────")
	testkit.press(&k, "i")
	testing.expect_value(t, testkit.row(&k, 0), "  1 # Head")
	testkit.press(&k, "\x1b")
	testing.expect_value(t, testkit.row(&k, 0), "  1 Head")

	// It follows edits, undo, and the width.
	testkit.press(&k, "Gonew *one*\x1bgg")
	testing.expect_value(t, testkit.row(&k, 7), "  8 new one")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.row(&k, 7), "")
	testkit.press(&k, "gg:vsp\r")
	testing.expect_value(t, testkit.row(&k, 1), "  2 ───────│  2 ────────")
	testkit.press(&k, ":only\r")

	testkit.press(&k, ":set decor off\r")
	rows(t, &k, "  1 # Head", "  2", "  3 A **word**.", "  4", "  5 ```odin")
	testkit.press(&k, ":set decor on\r")
	testing.expect_value(t, testkit.row(&k, 2), "  3 A word.")
	testkit.press(&k, "ix\x7f\x1b:w\r")
	testing.expect_value(t, testkit.content(dir, "a.md"), TEXT)

	testkit.open(&k, fmt.tprintf("%s/a.txt", dir))
	testing.expect_value(t, testkit.row(&k, 2), "  3 A **word**.")
	testkit.press(&k, fmt.tprintf(":w %s/b.md\r", dir))
	testing.expect_value(t, testkit.row(&k, 2), "  3 A word.")
}

@(test)
a_long_file_is_shown_as_it_is :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "markdown-long")
	defer testkit.discard(dir)
	line := "some **bold** words\n"
	testkit.write(t, dir, "a.md", strings.repeat(line, markdown.MAX_BYTES / len(line), context.temp_allocator))
	k: testkit.Kit
	testkit.start(&k, 20, 40)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a.md", dir))
	testing.expect_value(t, testkit.row(&k, 3)[5:], "some bold words")
	testkit.press(&k, "yyp")
	testing.expect_value(t, testkit.row(&k, 3)[5:], "some **bold** words")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.row(&k, 3)[5:], "some bold words")
}
