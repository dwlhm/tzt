package layout_tests

import "core:math/rand"
import "core:slice"
import "core:testing"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

@(private = "file")
PIECES := []string{"a", "b", " ", "\t", "\n", "漢", "é", "👨‍👩‍👧", "\xff", "word"}

@(private = "file")
leading_tab :: proc(line: []u8) -> int {
	return 1 if len(line) > 0 && line[0] == '\t' else 0
}

// Walking down, walking up and asking for a row directly must agree, and the
// rows together must show every visible byte once.
@(private = "file")
expect_rows_agree :: proc(t: ^testing.T, f: layout.Flow) {
	starts: [dynamic]int
	defer delete(starts)
	start := layout.text_start(f, 0)
	for {
		append(&starts, start)
		end, _ := layout.row_end(f, start)
		testing.expect_value(t, layout.row_start(f, start), start)
		if end > start do testing.expect_value(t, layout.row_start(f, glyph.prev(f.text, end)), start)
		below, ok := layout.row_below(f, start)
		if !ok do break
		if below <= start {
			testing.expect(t, false, "row_below does not move down")
			return
		}
		start = below
	}
	#reverse for want, i in starts {
		above, ok := layout.row_above(f, want)
		testing.expect_value(t, ok, i > 0)
		if ok do testing.expect_value(t, above, starts[i - 1])
		for rows in ([]int{-200, -7, -2, -1, 0, 1, 3}) {
			testing.expect_value(t, layout.rows_from(f, want, rows), starts[clamp(i + rows, 0, len(starts) - 1)])
		}
	}
}

@(test)
rows_agree_on_random_text :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	for round in 0 ..< 200 {
		bytes: [dynamic]u8
		defer delete(bytes)
		for _ in 0 ..< rand.int_max(120) do append(&bytes, rand.choice(PIECES))
		text := rope.from_bytes(&pool, bytes[:])
		defer rope.release(&pool, text)
		expect_rows_agree(t, {text = text, width = 4 + rand.int_max(30), margin = leading_tab if round % 2 == 0 else nil})
	}
}

@(test)
words_stay_whole :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	Case :: struct {
		line:  string,
		width: int,
		rows:  []string,
	}
	cases := []Case {
		{"one two three", 8, {"one two ", "three"}},
		{"one two three", 7, {"one two ", "three"}}, // the blank is past the width
		{"one two three", 6, {"one ", "two ", "three"}},
		{"one two  x", 7, {"one two ", " x"}}, // only one blank is
		{"a wonderful", 6, {"a ", "wonder", "ful"}},
		{"wonderful a", 6, {"wonder", "ful a"}},
		{"  indented", 6, {"  inde", "nted"}},
		{"  in deep", 6, {"  in ", "deep"}},
		{"漢字 漢字漢", 6, {"漢字 ", "漢字漢"}},
		{"ends here ", 9, {"ends here "}},
		{"a\tb", 8, {"a\t", "b"}},
		{"word", 1, {"w", "o", "r", "d"}},
		{"", 5, {""}},
	}
	for c in cases {
		text := rope.from_bytes(&pool, transmute([]u8)c.line)
		defer rope.release(&pool, text)
		f := layout.Flow{text = text, width = c.width}
		start := 0
		for row, i in c.rows {
			end, last := layout.row_end(f, start)
			testing.expectf(t, c.line[start:end] == row, "%q at %d: %q, not %q", c.line, c.width, c.line[start:end], row)
			testing.expect_value(t, last, i == len(c.rows) - 1)
			start = end
		}
		expect_rows_agree(t, f)
	}
}

// Swaps and frames at random places: rows still agree, and no row starts inside
// of a swap.
@(test)
rows_agree_with_decor :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	TEXTS := []string{"", "•", "a word", " │ ", "🧑"}
	CELLS := []int{0, 1, 6, 3, 2}
	for _ in 0 ..< 300 {
		bytes: [dynamic]u8
		defer delete(bytes)
		for _ in 0 ..< rand.int_max(120) do append(&bytes, rand.choice(PIECES))
		text := rope.from_bytes(&pool, bytes[:])
		defer rope.release(&pool, text)

		swaps := make([dynamic]layout.Swap, context.temp_allocator)
		for at := 0; at < len(bytes); {
			next := glyph.next(text, at)
			if rand.int_max(3) == 0 && bytes[at] != '\n' {
				for rand.int_max(2) == 0 && next < len(bytes) && bytes[next] != '\n' do next = glyph.next(text, next)
				i := rand.int_max(len(TEXTS))
				append(&swaps, layout.Swap{start = at, end = next, text = TEXTS[i], cells = CELLS[i]})
			}
			at = next
		}
		frames := make([dynamic]layout.Frame, context.temp_allocator)
		for line in 0 ..< rope.line_count(text) do if rand.int_max(2) == 0 {
			i, j := rand.int_max(len(TEXTS)), rand.int_max(len(TEXTS))
			append(&frames, layout.Frame{line = line, first = TEXTS[i], first_cells = CELLS[i], rest = TEXTS[j], rest_cells = CELLS[j]})
		}
		decor := layout.Decor{swaps = swaps[:], frames = frames[:]}
		f := layout.Flow{text = text, width = 1 + rand.int_max(30), decor = &decor, raw = rand.int_max(4) - 1}
		expect_rows_agree(t, f)
		for offset in 0 ..= len(bytes) {
			start := layout.row_start(f, offset)
			if rope.line_of(text, start) == f.raw do continue
			for swap in swaps do testing.expect(t, start <= swap.start || start >= swap.end, "a row starts inside of a swap")
		}
	}
}

// Figures at random places, some of them raw or partly hidden: walking down
// gives every row once, and every other question agrees with that walk.
@(test)
rows_agree_with_figures :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	for _ in 0 ..< 300 {
		defer free_all(context.temp_allocator)
		bytes := make([dynamic]u8, context.temp_allocator)
		append(&bytes, "x")
		for _ in 0 ..< rand.int_max(150) do append(&bytes, rand.choice(PIECES))
		text := rope.from_bytes(&pool, bytes[:])
		defer rope.release(&pool, text)

		figures := make([dynamic]layout.Figure, context.temp_allocator)
		hides := make([dynamic]layout.Range, context.temp_allocator)
		count := layout.last_line(text) + 1
		for line := 0; line < count; line += 1 {
			last := min(line + rand.int_max(4), count - 1)
			switch rand.int_max(4) {
			case 0:
				start, end := rope.line_start(text, line), rope.line_end(text, last)
				append(&figures, layout.Figure{lines = {line, last}, start = start, end = end, rows = 1 + rand.int_max(end - start + 1)})
				line = last
			case 1:
				if line > 0 && len(hides) == 0 do append(&hides, layout.Range{line, last})
			}
		}
		h: layout.Hidden
		defer layout.hidden_destroy(&h)
		layout.hidden_set(&h, hides[:])
		decor := layout.Decor{figures = figures[:]}
		f := layout.Flow{text = text, width = 1 + rand.int_max(30), decor = &decor, raw = rand.int_max(6) - 1, hidden = &h}

		starts := make([dynamic]int, context.temp_allocator)
		append(&starts, layout.row_start(f, 0))
		for {
			below := layout.row_below(f, starts[len(starts) - 1]) or_break
			if !testing.expect(t, below > starts[len(starts) - 1], "row_below does not move down") do return
			append(&starts, below)
		}
		for figure in figures do if shown := layout.figure_of(f, figure.first); shown != nil {
			found := 0
			for start in starts do if start >= figure.start && start <= figure.end do found += 1
			testing.expect_value(t, found, figure.rows)
			before := figure.start
			for offset in figure.start ..= figure.end {
				row := layout.cursor_row(f, offset)
				if !testing.expect(t, row >= before && row < figure.start + figure.rows, "the cursor goes back, or out of the figure") do return
				before = row
			}
			for row in figure.start ..< figure.start + figure.rows {
				at := layout.at_row_column(f, row, 5)
				testing.expect(t, at >= figure.start && at <= figure.end)
				testing.expect(t, layout.cursor_row(f, at) <= row, "it is below the row that was asked for")
			}
		}
		r := glyph.Reader{text = text}
		for start, i in starts {
			// Going on from a row gives the same as asking for the next one.
			if next, more := layout.row_next(f, &r, layout.row_at(f, &r, start)); more {
				testing.expect_value(t, next, layout.row_at(f, &r, next.start))
			}
			testing.expect_value(t, layout.row_start(f, start), start)
			above, ok := layout.row_above(f, start)
			testing.expect(t, ok == (i > 0) && above == starts[max(i - 1, 0)])
			_, last := layout.row_end(f, start)
			if i == len(starts) - 1 do testing.expect(t, last)
			for rows in ([]int{-50, -7, -2, -1, 0, 1, 3, 50}) {
				if !testing.expect_value(t, layout.rows_from(f, start, rows), starts[clamp(i + rows, 0, len(starts) - 1)]) do return
			}
		}
		for offset in 0 ..= len(bytes) {
			_, found := slice.binary_search(starts[:], layout.row_start(f, offset))
			testing.expect(t, found, "an offset belongs to no row")
		}
	}
}

@(test)
decor_moves_the_columns_of_a_row :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	// Shown as "• bold text" with two columns before every other row.
	line := "- **bold** text"
	text := rope.from_bytes(&pool, transmute([]u8)line)
	defer rope.release(&pool, text)
	decor := layout.Decor {
		swaps  = {{start = 0, end = 2, text = "• ", cells = 2}, {start = 2, end = 4}, {start = 8, end = 10}},
		frames = {{line = 0, rest = "  ", rest_cells = 2}},
	}
	f := layout.Flow{text = text, width = 8, decor = &decor, raw = -1}
	end, last := layout.row_end(f, 0)
	testing.expect_value(t, line[:end], "- **bold** ")
	testing.expect(t, !last)
	testing.expect_value(t, layout.row_column(f, 0, 4), 2)
	testing.expect_value(t, layout.row_column(f, 0, 3), 2) // inside of what is not shown
	testing.expect_value(t, layout.row_column(f, end, end), 2)
	testing.expect_value(t, layout.at_row_column(f, 0, 0), 0)
	testing.expect_value(t, layout.at_row_column(f, 0, 3), 5)
	testing.expect_value(t, layout.at_row_column(f, end, 1), end)
	testing.expect_value(t, layout.at_row_column(f, end, 3), end + 1)
	testing.expect_value(t, layout.at_row_column(f, end, 50), len(line))

	// Columns of the text do not depend on it, nor does the line that is edited.
	testing.expect_value(t, layout.column(f, 4), 4)
	testing.expect_value(t, layout.at_column(f, 0, 4), 4)
	f.raw = 0
	testing.expect_value(t, layout.row_column(f, 0, 4), 4)

	// Where it would take more than half of the row, nothing stands before it.
	f.width = 3
	testing.expect_value(t, layout.row_column(f, 4, 4), 0)
}

@(test)
rows_agree_on_a_very_long_line :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	bytes: [dynamic]u8
	defer delete(bytes)
	for len(bytes) < 5 * layout.SEGMENT do append(&bytes, "x漢" if len(bytes) % 7 > 0 else "y")
	text := rope.from_bytes(&pool, bytes[:])
	defer rope.release(&pool, text)
	expect_rows_agree(t, {text = text, width = 97})
}

@(test)
columns_go_both_ways :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	line := "a\t漢b"
	text := rope.from_bytes(&pool, transmute([]u8)line)
	defer rope.release(&pool, text)
	f := layout.Flow{text = text, width = 80}
	columns := []int{0, 1, 8, 10, 11}
	offsets := []int{0, 1, 2, 5, 6}
	for c, i in columns {
		testing.expect_value(t, layout.column(f, offsets[i]), c)
		testing.expect_value(t, layout.at_column(f, 0, c), offsets[i])
	}
	testing.expect_value(t, layout.at_column(f, 0, 9), 2)
	testing.expect_value(t, layout.at_column(f, 0, 500), len(line))
}
