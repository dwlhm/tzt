package screen_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:screen"

@(private = "file")
ROWS :: 24
@(private = "file")
COLUMNS :: 80
@(private = "file")
STATUS :: ROWS - 1

@(private = "file")
View :: struct {
	s:    screen.Screen,
	term: Terminal,
}

@(private = "file")
start :: proc(t: ^testing.T, v: ^View, first_line: int) {
	screen.resize(&v.s, ROWS, COLUMNS)
	v.term = new_terminal(ROWS, COLUMNS)
	draw(&v.s, first_line)
	out := show(t, v)
	testing.expect(t, !scrolls(out), "a screen that is not known is not scrolled")
}

@(private = "file")
text :: proc(s: ^screen.Screen, row: int, line: string, style: screen.Style) {
	for i in 0 ..< len(line) do screen.put(s, row, i, line[i:i + 1], 1, style)
}

// draw is an editor's window: lines from first_line on, over a status line.
@(private = "file")
draw :: proc(s: ^screen.Screen, first_line: int) {
	screen.clear_next(s)
	for row in 0 ..< STATUS {
		line := first_line + row
		text(s, row, fmt.tprintf("%d: some text that belongs to line %d", line, line * 7919), {fg = screen.Color(line % 5)})
	}
	status := screen.Style{bg = 4, attrs = {.Bold}}
	screen.fill(s, STATUS, 0, status)
	text(s, STATUS, fmt.tprintf("NORMAL  %d", first_line), status)
}

@(private = "file")
show :: proc(t: ^testing.T, v: ^View, loc := #caller_location) -> string {
	out := string(screen.present(&v.s))
	receive(t, &v.term, out, loc)
	expect_shown(t, &v.term, &v.s, loc)
	testing.expect(t, strings.has_prefix(out, "\x1b[?2026h") && strings.has_suffix(out, "\x1b[?2026l"), "a frame is synchronized", loc = loc)
	return out
}

@(private = "file")
scrolls :: proc(out: string) -> bool {
	return strings.contains(out, "r\x1b[") && strings.contains(out, "\x1b[r")
}

@(test)
one_line_up_writes_only_the_new_line_and_the_status :: proc(t: ^testing.T) {
	v: View
	defer screen.destroy(&v.s)
	start(t, &v, 100)
	draw(&v.s, 101)
	testing.expect_value(
		t,
		show(t, &v),
		"\x1b[?2026h\x1b[?25l\x1b[0m" +
		"\x1b[1;23r\x1b[1S\x1b[r" +
		"\x1b[23;1H\x1b[0;38;5;2m123: some text that belongs to line 974037" +
		"\x1b[24;11H\x1b[0;1;48;5;3m1" +
		"\x1b[1;1H\x1b[0 q\x1b[?25h\x1b[?2026l",
	)
}

@(test)
one_line_down_writes_only_the_new_line_and_the_status :: proc(t: ^testing.T) {
	v: View
	defer screen.destroy(&v.s)
	start(t, &v, 101)
	draw(&v.s, 100)
	testing.expect_value(
		t,
		show(t, &v),
		"\x1b[?2026h\x1b[?25l\x1b[0m" +
		"\x1b[1;23r\x1b[1T\x1b[r" +
		"\x1b[1;1H100: some text that belongs to line 791900" +
		"\x1b[24;11H\x1b[0;1;48;5;3m0" +
		"\x1b[1;1H\x1b[0 q\x1b[?25h\x1b[?2026l",
	)
}

@(test)
a_scroll_costs_a_fraction_of_a_redraw :: proc(t: ^testing.T) {
	for distance in ([?]int{1, 3, 11, -1, -3, -11}) {
		v: View
		defer screen.destroy(&v.s)
		start(t, &v, 100)
		draw(&v.s, 100 + distance)
		scrolled := len(show(t, &v))
		testing.expect(t, (v.term.ups if distance > 0 else v.term.downs) == 1, "it scrolls once, the right way")

		v.s.unknown = true
		redrawn := len(show(t, &v))
		lines := abs(distance)
		testing.expectf(t, scrolled < 150 + 60 * lines && scrolled < redrawn * 2 / 3, "%d lines: %d bytes, a redraw takes %d", distance, scrolled, redrawn)
	}
}

@(test)
only_the_rows_that_moved_are_scrolled :: proc(t: ^testing.T) {
	v: View
	defer screen.destroy(&v.s)
	start(t, &v, 100)
	// A line is deleted at row 5; the rows above and the status stay.
	for row in 5 ..< STATUS {
		screen.fill(&v.s, row, 0, {})
		text(&v.s, row, fmt.tprintf("%d: some text that belongs to line %d", row + 101, (row + 101) * 7919), {fg = screen.Color((row + 101) % 5)})
	}
	out := show(t, &v)
	testing.expect(t, strings.contains(out, "\x1b[6;23r\x1b[1S\x1b[r"), "the region starts where the change does")
}

@(test)
a_row_that_changed_while_moving_does_not_stop_the_scroll :: proc(t: ^testing.T) {
	v: View
	defer screen.destroy(&v.s)
	start(t, &v, 100)
	draw(&v.s, 101)
	screen.fill(&v.s, 11, 0, {bg = 9})
	text(&v.s, 11, "the line with the cursor", {bg = 9})
	v.s.cursor = {11, 4, .Bar}
	out := show(t, &v)
	testing.expect(t, strings.contains(out, "\x1b[1;23r\x1b[1S\x1b[r"), "the whole window scrolls")
	testing.expect(t, len(out) < 400, "and little is written")
}

@(test)
what_did_not_move_is_not_scrolled :: proc(t: ^testing.T) {
	v: View
	defer screen.destroy(&v.s)
	start(t, &v, 100)

	text(&v.s, 3, "x", {})
	testing.expect(t, !scrolls(show(t, &v)), "typing")

	draw(&v.s, 5000)
	testing.expect(t, !scrolls(show(t, &v)), "another place in the file")

	screen.clear_next(&v.s)
	show(t, &v)
	text(&v.s, 3, "ab", {})
	show(t, &v)
	screen.clear_next(&v.s)
	text(&v.s, 4, "ab", {})
	testing.expect(t, !scrolls(show(t, &v)), "a scroll that costs more than it saves")
}

@(test)
the_smallest_screens_are_presented :: proc(t: ^testing.T) {
	for rows in 1 ..= 3 {
		s: screen.Screen
		defer screen.destroy(&s)
		screen.resize(&s, rows, COLUMNS)
		term := new_terminal(rows, COLUMNS)
		for first in 0 ..< 4 {
			screen.clear_next(&s)
			for row in 0 ..< rows do text(&s, row, fmt.tprintf("%d: a line that is long enough to be moved", first + row), {})
			receive(t, &term, string(screen.present(&s)))
			expect_shown(t, &term, &s)
		}
	}
}
