package layout_tests

import "core:math/rand"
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

@(test)
rows_agree_on_a_very_long_line ::proc(t: ^testing.T) {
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
