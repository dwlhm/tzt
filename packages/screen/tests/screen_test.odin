package screen_tests

import "core:math/rand"
import "core:strings"
import "core:testing"
import "tzt:screen"

@(private = "file")
ROWS :: 6
@(private = "file")
COLUMNS :: 17

// move_rows shifts some rows of what is to be shown, as scrolling a window does.
@(private = "file")
move_rows :: proc(s: ^screen.Screen) {
	top := rand.int_max(ROWS - 1)
	bottom := top + 1 + rand.int_max(ROWS - top - 1)
	distance := (1 + rand.int_max(bottom - top)) * COLUMNS
	region := s.next[top * COLUMNS:(bottom + 1) * COLUMNS]
	if rand.int_max(2) == 0 do copy(region, region[distance:])
	else do copy(region[distance:], region)
}

@(test)
the_terminal_ends_up_with_the_wanted_cells :: proc(t: ^testing.T) {
	s: screen.Screen
	defer screen.destroy(&s)
	screen.resize(&s, ROWS, COLUMNS)
	term := new_terminal(ROWS, COLUMNS)
	for round in 0 ..< 3000 {
		moves := round % 3 == 1
		if moves do move_rows(&s)
		else if round % 5 == 0 do screen.clear_next(&s)
		for _ in 0 ..< rand.int_max(2 if moves else 8) {
			row, column := rand.int_max(ROWS), rand.int_max(COLUMNS)
			// Drawing always goes left to right, so clean up behind it.
			screen.fill(&s, row, 0, {bg = screen.Color(rand.int_max(3))})
			for column < COLUMNS {
				wide := rand.int_max(4) == 0
				style := screen.Style{fg = screen.Color(rand.int_max(3)), bg = screen.Color(rand.int_max(3))}
				screen.put(&s, row, column, "漢" if wide else "x", 2 if wide else 1, style)
				column += (2 if wide else 1) + rand.int_max(3)
			}
		}
		s.cursor = {rand.int_max(ROWS), rand.int_max(COLUMNS), .Block}
		receive(t, &term, string(screen.present(&s)))
		if !expect_shown(t, &term, &s) {
			testing.expectf(t, false, "in round %d", round)
			return
		}
		testing.expect(t, screen.present(&s) == nil, "an unchanged screen costs nothing")
	}
	testing.expectf(t, term.ups > 20 && term.downs > 20, "scrolls in both directions are part of this: %d up, %d down", term.ups, term.downs)
}

@(test)
what_does_not_fit_is_left_out :: proc(t: ^testing.T) {
	s: screen.Screen
	defer screen.destroy(&s)
	screen.resize(&s, 1, 3)
	screen.clear_next(&s)
	screen.put(&s, 0, 2, "漢", 2, {})
	screen.put(&s, 1, 0, "x", 1, {})
	screen.put(&s, 0, 3, "x", 1, {})
	testing.expect_value(t, s.next[2].size, 1)
	testing.expect_value(t, s.next[2].text[0], ' ')
}

@(test)
italic_and_underline_attributes_emit_sgr :: proc(t: ^testing.T) {
	s: screen.Screen
	defer screen.destroy(&s)
	screen.resize(&s, 1, 4)
	screen.clear_next(&s)
	screen.put(&s, 0, 0, "a", 1, {attrs = {.Italic}})
	screen.put(&s, 0, 1, "b", 1, {attrs = {.Underline}})
	screen.put(&s, 0, 2, "c", 1, {fg = 6, attrs = {.Bold, .Italic, .Underline}})
	out := string(screen.present(&s))
	testing.expect(t, strings.contains(out, "\x1b[0;3m"), "italic emits ;3")
	testing.expect(t, strings.contains(out, "\x1b[0;4m"), "underline emits ;4")
	testing.expect(t, strings.contains(out, "\x1b[0;1;3;4;38;5;5m"), "combined attrs + fg")
}
