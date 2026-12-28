package layout_tests

import "core:fmt"
import "core:math/rand"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:layout"
import "tzt:rope"

// Hidden is checked against a plain list of which lines are hidden.
@(private = "file")
expect_like :: proc(t: ^testing.T, h: ^layout.Hidden, lines: []bool, loc := #caller_location) -> bool {
	shown := make([dynamic]int, context.temp_allocator)
	for hidden, line in lines do if !hidden do append(&shown, line)
	if len(shown) == 0 do return true
	text := strings.repeat("x\n", len(lines), context.temp_allocator)
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	root := rope.from_bytes(&pool, transmute([]u8)text)
	defer rope.release(&pool, root)
	f := layout.Flow{text = root, width = 10, hidden = h}

	ok := testing.expect_value(t, layout.hidden_count(h), len(lines) - len(shown), loc)
	ok &= testing.expect_value(t, layout.first_shown(f), shown[0], loc)
	ok &= testing.expect_value(t, layout.last_shown(f), shown[len(shown) - 1], loc)
	for hidden, line in lines {
		ok &= testing.expect_value(t, layout.is_shown(f, line), !hidden, loc)
		index, _ := slice.binary_search(shown[:], line)
		near := index if !hidden else max(index - 1, 0)
		ok &= testing.expect_value(t, layout.near_line(f, line), shown[near], loc)
		for count in ([]int{-100, -2, -1, 0, 1, 3, 100}) {
			want := shown[clamp(near + count, 0, len(shown) - 1)]
			ok &= testing.expect_value(t, layout.lines_from(f, line, count), want, loc)
		}
		if !ok do return false
	}
	ok &= testing.expect_value(t, layout.lines_between(f, shown[0], shown[len(shown) - 1]), len(shown) - 1, loc)
	return ok
}

@(private = "file")
hide :: proc(h: ^layout.Hidden, lines: []bool) {
	ranges := make([dynamic]layout.Range, context.temp_allocator)
	for i := 0; i < len(lines); i += 1 {
		if !lines[i] do continue
		first := i
		// Neighbouring ranges stay apart as ranges, like two folds in a row.
		for i + 1 < len(lines) && lines[i + 1] && rand.int_max(4) > 0 do i += 1
		append(&ranges, layout.Range{first, i})
	}
	layout.hidden_set(h, ranges[:])
}

@(test)
hidden_lines_follow_edits :: proc(t: ^testing.T) {
	for _ in 0 ..< 150 {
		defer free_all(context.temp_allocator)
		h: layout.Hidden
		defer layout.hidden_destroy(&h)
		lines := make([dynamic]bool, context.temp_allocator)
		for _ in 0 ..< 1 + rand.int_max(40) do append(&lines, rand.int_max(2) == 0)
		hide(&h, lines[:])
		if !expect_like(t, &h, lines[:]) do return
		for _ in 0 ..< 20 {
			first := rand.int_max(len(lines) + 1)
			if rand.int_max(3) == 0 {
				last := first + rand.int_max(3)
				if index, ok := layout.hidden_find(&h, first); ok {
					end := min(last, layout.hidden_range(&h, index).last)
					for &hidden in lines[first:end + 1] do hidden = false
				}
				layout.hidden_show(&h, first, last)
			} else {
				old_end := first + rand.int_max(min(len(lines) - first, 3) + 1)
				new_end := first + rand.int_max(4)
				// Every range that is touched is shown again as a whole.
				for i := 0; i < layout.hidden_len(&h); i += 1 {
					r := layout.hidden_range(&h, i)
					touched := r.first < old_end && r.last >= first || r.first < first && r.last >= first
					if touched do for &hidden in lines[r.first:r.last + 1] do hidden = false
				}
				layout.hidden_change(&h, first, old_end, new_end)
				remove_range(&lines, first, old_end)
				for _ in first ..< new_end do inject_at(&lines, first, false)
			}
			if len(lines) == 0 do break
			if !expect_like(t, &h, lines[:]) do return
		}
	}
}

// The rows of a text with hidden lines are the rows of the same text without
// those lines.
@(test)
rows_are_those_of_the_shown_lines :: proc(t: ^testing.T) {
	for round in 0 ..< 40 {
		defer free_all(context.temp_allocator)
		pool: rope.Pool
		rope.pool_init(&pool)
		defer rope.pool_destroy(&pool)
		all, only: strings.Builder
		strings.builder_init(&all, context.temp_allocator)
		strings.builder_init(&only, context.temp_allocator)
		hidden := make([dynamic]bool, context.temp_allocator)
		to_all := make([dynamic]int, context.temp_allocator) // offset in only -> in all
		count := 2 + rand.int_max(12)
		shown := rand.int_max(count)
		for i in 0 ..< count {
			append(&hidden, i != shown && rand.int_max(2) == 0)
			line := strings.repeat("ab漢 ", rand.int_max(9), context.temp_allocator)
			line = fmt.tprintf("%d%s\n", i, line)
			if !hidden[i] {
				for at in 0 ..< len(line) do append(&to_all, strings.builder_len(all) + at)
				strings.write_string(&only, line)
			}
			strings.write_string(&all, line)
		}
		h: layout.Hidden
		defer layout.hidden_destroy(&h)
		hide(&h, hidden[:])
		width := 4 + rand.int_max(12)
		f := layout.Flow{text = rope.from_bytes(&pool, all.buf[:]), width = width, no_wrap = round % 2 == 0, hidden = &h}
		g := layout.Flow{text = rope.from_bytes(&pool, only.buf[:]), width = width, no_wrap = f.no_wrap}
		defer rope.release(&pool, f.text)
		defer rope.release(&pool, g.text)

		for at in 0 ..< len(to_all) {
			row := layout.row_start(g, at)
			testing.expect_value(t, layout.row_start(f, to_all[at]), to_all[row])
			for rows in ([]int{-30, -3, -1, 0, 1, 4, 30}) {
				got, want := layout.rows_from(f, to_all[row], rows), layout.rows_from(g, row, rows)
				if !testing.expect_value(t, got, to_all[want]) do return
			}
			below, more := layout.row_below(g, row)
			got, ok := layout.row_below(f, to_all[row])
			testing.expect(t, ok == more && got == to_all[below])
			above, any := layout.row_above(g, row)
			got, ok = layout.row_above(f, to_all[row])
			testing.expect(t, ok == any && got == to_all[above])
		}
		// Hidden offsets belong to a row that is shown.
		for at in 0 ..= rope.length(f.text) {
			row := layout.row_start(f, at)
			testing.expect(t, layout.is_shown(f, rope.line_of(f.text, row)))
			testing.expect_value(t, layout.row_start(f, row), row)
		}
	}
}

// Many ranges make no question slow. It is measured against the same text with
// nothing hidden, so a busy machine does not matter; a walk over all ranges
// would take a hundred times longer.
@(test)
a_hundred_thousand_ranges_cost_little :: proc(t: ^testing.T) {
	RANGES :: 100_000
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	bytes := make([]u8, RANGES * 10 * 2)
	defer delete(bytes)
	for &b, i in bytes do b = 'x' if i % 2 == 0 else '\n'
	text := rope.from_bytes(&pool, bytes)
	defer rope.release(&pool, text)
	ranges := make([]layout.Range, RANGES)
	defer delete(ranges)
	for &r, i in ranges do r = {i * 10 + 3, i * 10 + 8}
	h: layout.Hidden
	defer layout.hidden_destroy(&h)
	layout.hidden_set(&h, ranges)

	ROUNDS :: 2000
	ask :: proc(f: layout.Flow) -> time.Duration {
		begin := time.tick_now()
		for i in 0 ..< ROUNDS {
			line := (i * 7919) % (RANGES * 10)
			at := layout.row_start(f, rope.line_start(f.text, line))
			at = layout.rows_from(f, at, 5)
			at = layout.rows_from(f, at, -5)
		}
		return time.tick_since(begin) / ROUNDS
	}
	plain := ask({text = text, width = 80})
	asked := ask({text = text, width = 80, hidden = &h})
	begin := time.tick_now()
	for i in 0 ..< ROUNDS do layout.hidden_change(&h, RANGES * 5, RANGES * 5 + 1, RANGES * 5 + 1 + i % 2)
	edited := time.tick_since(begin) / ROUNDS
	fmt.printfln("find a row and move 10 rows: %v, with 100k hidden ranges %v; follow an edit: %v", plain, asked, edited)
	testing.expect(t, asked < 20 * plain)
	testing.expect(t, edited < plain)
	testing.expect_value(t, layout.hidden_len(&h), RANGES)
}
