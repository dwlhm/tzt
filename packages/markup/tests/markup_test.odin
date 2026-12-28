package markup_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:layout"
import "tzt:markup"
import "tzt:testkit"

// A stage shows a text as Markdown, with the cursor on an extra last line.
@(private)
Stage :: struct {
	using kit: testkit.Kit,
	pieces:    [dynamic]markup.Piece,
	whole:     markup.Whole,
}

@(private)
show :: proc(s: ^Stage, text: string, columns := 40, indent := "", rows := 40) {
	testkit.start(s, rows, columns)
	testkit.put(s, fmt.tprintf("%s\n\nend", text))
	testkit.press(s, "G")
	d := s.e.current
	d.bare = true
	editor.draw(&s.e)
	again(s, indent)
}

@(private = "file")
again :: proc(s: ^Stage, indent := "") {
	d := s.e.current
	markup.refresh(&s.pieces, testkit.text(s), markup.look_of(&s.e, d, "", indent))
	markup.show_whole(d, &s.whole, s.pieces[:])
}

// expect_like_new checks that changing the decor of d gave the same as making
// all of it anew. cut is where a second part starts, if there is one.
@(private = "file")
expect_like_new :: proc(t: ^testing.T, s: ^Stage, round: int, cut := 0) {
	d := s.e.current
	changed, layers := d.decor, d.layers
	d.decor, d.layers = {}, {}
	defer {
		editor.clear_decor(d)
		for len(d.layers) > 0 do editor.clear_spans(d, d.layers[0].name)
		delete(d.layers)
		d.decor, d.layers = changed, layers
	}
	above, fresh: [dynamic]markup.Piece
	defer markup.pieces_free(&above)
	defer markup.pieces_free(&fresh)
	markup.refresh(&above, testkit.text(s)[:cut], markup.look_of(&s.e, d, ""))
	markup.refresh(&fresh, testkit.text(s)[cut:], markup.look_of(&s.e, d, ""))
	whole: markup.Whole
	markup.show_whole(d, &whole, above[:], fresh[:])
	same :: proc(a, b: $T/[]$E) -> bool {
		if len(a) != len(b) do return false
		for item, i in a do if item != b[i] do return false
		return true
	}
	testing.expectf(t, same(changed.swaps, d.decor.swaps), "round %d: swaps differ", round)
	testing.expectf(t, same(changed.frames, d.decor.frames), "round %d: frames differ", round)
	testing.expectf(t, same(changed.figures, d.decor.figures), "round %d: figures differ", round)
	testing.expectf(t, same(changed.kept.swap_styles[:], d.decor.kept.swap_styles[:]), "round %d: styles differ", round)
	testing.expectf(t, same(changed.kept.looks[:], d.decor.kept.looks[:]), "round %d: looks differ", round)
	testing.expectf(t, changed.kept.used == d.decor.kept.used, "round %d: %d bytes used, not %d", round, changed.kept.used, d.decor.kept.used)
	for runs, i in d.decor.kept.runs do testing.expectf(t, same(changed.kept.runs[i], runs), "round %d: runs differ", round)
	for layer in layers do if layer.version == d.version && layer.name == d.layers[0].name {
		testing.expectf(t, same(layer.spans[:], d.layers[0].spans[:]), "round %d: spans differ", round)
	}
}

@(private)
stop :: proc(s: ^Stage) {
	markup.pieces_free(&s.pieces)
	testkit.stop(s)
}

@(private)
shown :: proc(s: ^Stage) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< s.e.display.rows - 2 {
		row := testkit.row(s, i)
		if row == "end" do break
		fmt.sbprintf(&b, "%s\n", row)
	}
	return strings.trim_right(strings.to_string(b), "\n")
}

@(private = "file")
Case :: struct {
	text, want: string,
}

@(test)
marks_are_not_shown :: proc(t: ^testing.T) {
	cases := []Case {
		{"a **bold** and *slanted* and ***both*** word", "a bold and slanted and both word"},
		{"run `./x *y*` now", "run ./x *y* now"},
		{"`` a ` b `` c", "a ` b c"},
		{"~~gone~~ \\*kept\\*", "gone *kept*"},
		{"see [the **guide**](docs/guide.md).", "see the guide."},
		{"![a plan](plan.png)", "▣ a plan"},
		{"a [x](y(z)) b", "a x b"},
		// These are no marks.
		{"2 * 3 * 4 and snake_case_name", "2 * 3 * 4 and snake_case_name"},
		{"open **bold and `code", "open **bold and `code"},
		{"[a] (b) [c]\\(d)", "[a] (b) [c](d)"},
		{"**", "**"},
		{"*", "*"},
		{"\\", "\\"},
		{"[](x) [x](", "[](x) [x]("},
		// The address stays where the text claims to be one.
		{"[http://a.b](http://c.d)", "http://a.b](http://c.d)"},
		{"### Title #1", "Title #1"},
		{"#hashtag", "#hashtag"},
		{"- one\n  - two\n+ three\n12) four", "• one\n  ◦ two\n• three\n12) four"},
		{"- [ ] to do\n- [x] done", "☐ to do\n☑ done"},
		{"> said\n>> before", "▎ said\n▎ ▎ before"},
	}
	for c in cases {
		s: Stage
		show(&s, c.text, 60)
		testing.expect_value(t, shown(&s), c.want)
		testing.expect_value(t, testkit.text(&s), fmt.tprintf("%s\n\nend", c.text))
		stop(&s)
	}
}

@(test)
blocks_have_lines_around_them :: proc(t: ^testing.T) {
	cases := []Case {
		{"## Head\n\ntext", "Head\n──────────────────────────────\ntext"},
		{"a\n\n---\n\nb", "a\n\n──────────────────────────────\n\nb"},
		{"```python\nx = 1\n\n**no**\n```", "╭─ python ────────────────────\n│ x = 1\n│\n│ **no**\n╰─────────────────────────────"},
		{"```\nopen", "╭─────────────────────────────\n│ open\n│\n│ end"},
		{
			"t\n\n| A | Bcd |\n|---|:-:|\n| `long` | x |\n| | **y** | \n\nb",
			"t\n┌──────┬─────┐\n│ A    │ Bcd │\n├──────┼─────┤\n│ long │  x  │\n│      │  y  │\n└──────┴─────┘\nb",
		},
		{ // as wide as the screen
			"t\n\n| A | B |\n|---|---|\n| 123456789012345 | 12345678 |\n\nb",
			"t\n┌─────────────────┬──────────┐\n│ A               │ B        │\n├─────────────────┼──────────┤\n│ 123456789012345 │ 12345678 │\n└─────────────────┴──────────┘\nb",
		},
		{"A | B\n--|--\n1 | 2\n3", "│ A │ B │\n├───┼───┤\n│ 1 │ 2 │\n3"},
		{"a \\| `|` | b\n---|---\nx|", "│ a | | │ b │\n├───────┼───┤\n│ x     │   │"},
		// Not a table, and one that is wider than the screen.
		{"a | b\nc | d", "a | b\nc | d"},
		{"| a | b |\n|---|---|\n| 12345678901234567 | 1234567890 |", "| a | b |\n|---|---|\n| 12345678901234567 |\n1234567890 |"},
	}
	for c in cases {
		s: Stage
		show(&s, c.text, 30)
		got := shown(&s)
		testing.expectf(t, strings.has_prefix(got, c.want), "%q is shown as\n%s\nand not\n%s", c.text, got, c.want)
		stop(&s)
	}
}

@(test)
rows_hang_below_their_start :: proc(t: ^testing.T) {
	s: Stage
	show(&s, "- one two three\n\n> four five six", 13, indent = "  ")
	defer stop(&s)
	testing.expect_value(t, shown(&s), "  • one two\n    three\n\n  ▎ four five\n  ▎ six\n\n  end")
}

// Whatever is typed, edits that are followed piece by piece give the same as a
// fresh look at the whole, and the kernel accepts it.
@(test)
random_edits :: proc(t: ^testing.T) {
	PARTS := []string {
		"**", "*", "_", "`", "```\n", "```odin\n", "~~~\n", "\n", "\n\n", "| a | b |\n", "|---|:-:|\n", "|", "# ", "> ", "- ",
		"1. ", "[x](y)", "![", "](", "\\", "word ", "漢字 ", "\t", "    ", "https://a.b/c ", "[ ] ", "\r\n", "\xff", "---\n", "~~",
		"```mermaid\ngraph TD\nA --> B\n```\n", "```mermaid\n", "sequenceDiagram\n", "a ->> b: c\n",
	}
	s: Stage
	show(&s, "")
	defer stop(&s)
	for round in 0 ..< 1500 {
		d := s.e.current
		size := len(testkit.text(&s))
		start := rand.int_max(size + 1)
		end := min(size, start + rand.int_max(12)) if rand.int_max(3) == 0 else start
		if size > 1500 do start, end = 0, size / 2
		editor.insert(&s.e, start, end, rand.choice(PARTS))
		again(&s)
		fresh: [dynamic]markup.Piece
		markup.refresh(&fresh, testkit.text(&s), markup.look_of(&s.e, d, ""))
		testing.expect_value(t, len(fresh), len(s.pieces))
		for piece, i in fresh {
			same := len(piece.swaps) == len(s.pieces[i].swaps) && len(piece.spans) == len(s.pieces[i].spans) && piece.bytes == s.pieces[i].bytes
			testing.expectf(t, same, "round %d: piece %d differs", round, i)
		}
		markup.pieces_free(&fresh)
		expect_like_new(t, &s, round)
		for swap in d.decor.swaps {
			line := strings.count(testkit.text(&s)[swap.start:swap.end], "\n")
			testing.expect(t, line == 0, "a swap goes over the end of a line")
		}
		if round % 10 == 0 do editor.draw(&s.e)
		free_all(context.temp_allocator)
	}
}

// Two parts are taken apart on their own, as those of a conversation are. When
// what is between them was deleted, the second starts inside a line.
@(test)
parts_can_meet_inside_a_line :: proc(t: ^testing.T) {
	PARTS := []string{
		"\n", "\n\n", "> ", "- ", "# ", "word ", "**a** ", "```\n", "| a | b |\n|---|---|\n",
		"\n```mermaid\ngraph TD\nA --> B\n```", "```mermaid\ngraph TD\nA --> B\n```\n",
	}
	s: Stage
	show(&s, "")
	defer stop(&s)
	above: [dynamic]markup.Piece
	defer markup.pieces_free(&above)
	cut := 0
	for round in 0 ..< 1500 {
		size := len(testkit.text(&s))
		start := rand.int_max(size + 1)
		// Often right where they meet.
		if rand.int_max(3) == 0 do start = clamp(cut + rand.int_max(5) - 2, 0, size)
		end := min(size, start + rand.int_max(12)) if rand.int_max(2) == 0 else start
		if size > 600 do start, end = 0, size / 2
		text := rand.choice(PARTS)
		editor.insert(&s.e, start, end, text)
		if cut >= end && cut > start do cut += len(text) - (end - start)
		else if cut > start do cut = start + len(text)
		if round % 50 == 0 do cut = rand.int_max(len(testkit.text(&s)) + 1)

		d := s.e.current
		look := markup.look_of(&s.e, d, "")
		markup.refresh(&above, testkit.text(&s)[:cut], look)
		markup.refresh(&s.pieces, testkit.text(&s)[cut:], look)
		markup.show_whole(d, &s.whole, above[:], s.pieces[:])
		expect_like_new(t, &s, round, cut)
		if round % 10 == 0 do editor.draw(&s.e)
		free_all(context.temp_allocator)
	}
}

// What did not change is not worked out again: that takes time, and a picture
// would be read again.
@(test)
the_piece_before_an_edit_is_kept :: proc(t: ^testing.T) {
	s: Stage
	show(&s, "```odin\nx := 1\n```\n\nwords")
	defer stop(&s)
	calls := 0
	look := markup.look_of(&s.e, s.e.current, "")
	look.highlight = {proc(data: rawptr, _: string, _: []u8, _: ^[dynamic]editor.Span) {(^int)(data)^ += 1}, &calls}
	pieces: [dynamic]markup.Piece
	defer markup.pieces_free(&pieces)
	markup.refresh(&pieces, "```odin\nx := 1\n```\n\nwords\n\nmore", look)
	testing.expect_value(t, calls, 1)
	for text in ([]string{"```odin\nx := 1\n```\n\nwords!\n\nmore", "```odin\nx := 1\n```\n\nwords!\n\nmore of it", "```odin\nx := 1\n```\n\nmore of it"}) {
		markup.refresh(&pieces, text, look)
		testing.expect_value(t, calls, 1)
	}
	markup.refresh(&pieces, "```odin\nx := 2\n```\n\nmore of it", look)
	testing.expect_value(t, calls, 2)
}

@(test)
long_lines_are_left_alone :: proc(t: ^testing.T) {
	s: Stage
	long := strings.repeat("**a** | ", layout.SEGMENT / 8 + 1, context.temp_allocator)
	show(&s, fmt.tprintf("%s\n--- | ---\n\n# %s\n\n> %s\n\n- %s", long, long, long, long))
	defer stop(&s)
	testing.expect(t, len(s.e.current.decor.swaps) < 3)
	editor.draw(&s.e)
}

// Typing at the end of a long text must stay far below a frame.
@(test)
typing_in_a_long_text_is_fast :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 700 {
		fmt.sbprintf(&b, "## Part %d\n\nSome **words** with `code` and a [link](x.md) in them.\n\n- one\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n", i)
	}
	s: Stage
	show(&s, strings.to_string(b))
	defer stop(&s)
	best := time.Duration(max(i64))
	for _ in 0 ..< 10 {
		testkit.press(&s, "ix\x1b")
		begin := time.tick_now()
		again(&s)
		best = min(best, time.tick_since(begin))
	}
	fmt.printfln("decor of %d KiB after a key: %v", strings.builder_len(b) >> 10, best)
}
