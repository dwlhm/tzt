package screen_tests

import "core:math/rand"
import "core:strconv"
import "core:strings"
import "core:testing"
import "tzt:screen"

@(private = "file")
ROWS :: 6
@(private = "file")
COLUMNS :: 17

// Terminal does what present's bytes say, and knows nothing else.
@(private = "file")
Terminal :: struct {
	cells:       [ROWS][COLUMNS]string,
	row, column: int,
}

@(private = "file")
receive :: proc(t: ^testing.T, term: ^Terminal, bytes: string) {
	rest := bytes
	for len(rest) > 0 {
		if strings.has_prefix(rest, "\x1b[") {
			end := 2
			for rest[end] < '@' || rest[end] > '~' do end += 1
			numbers := rest[2:end]
			switch rest[end] {
			case 'H':
				row, _, column := strings.partition(numbers, ";")
				term.row, _ = strconv.parse_int(row)
				term.column, _ = strconv.parse_int(column)
				term.row -= 1
				term.column -= 1
			case 'J':
				for &row in term.cells do for &cell in row do cell = " "
			case 'm', 'h', 'l', 'q':
			case:
				testing.expectf(t, false, "unknown sequence %q", rest[:end + 1])
			}
			rest = rest[end + 1:]
			continue
		}
		text, width := rest[:1], 1
		if strings.has_prefix(rest, "漢") do text, width = rest[:len("漢")], 2
		// Writing on half of a wide character destroys the other half.
		for i in 0 ..< width {
			at := term.column + i
			if term.cells[term.row][at] == "" do term.cells[term.row][at - 1] = " "
			if at + 1 < COLUMNS && term.cells[term.row][at + 1] == "" do term.cells[term.row][at + 1] = " "
		}
		term.cells[term.row][term.column] = strings.clone(text, context.temp_allocator)
		if width == 2 do term.cells[term.row][term.column + 1] = ""
		term.column += width
		rest = rest[len(text):]
	}
}

@(test)
the_terminal_ends_up_with_the_wanted_cells :: proc(t: ^testing.T) {
	s: screen.Screen
	defer screen.destroy(&s)
	screen.resize(&s, ROWS, COLUMNS)
	term: Terminal
	for round in 0 ..< 3000 {
		if round % 5 == 0 do screen.clear_next(&s)
		for _ in 0 ..< rand.int_max(8) {
			row, column := rand.int_max(ROWS), rand.int_max(COLUMNS)
			// Drawing always goes left to right, so clean up behind it.
			screen.fill(&s, row, 0, {})
			for column < COLUMNS {
				wide := rand.int_max(4) == 0
				screen.put(&s, row, column, "漢" if wide else "x", 2 if wide else 1, {fg = screen.Color(rand.int_max(3))})
				column += (2 if wide else 1) + rand.int_max(3)
			}
		}
		s.cursor = {rand.int_max(ROWS), rand.int_max(COLUMNS), .Block}
		receive(t, &term, string(screen.present(&s)))
		for row in 0 ..< ROWS do for column in 0 ..< COLUMNS {
			cell := s.next[row * COLUMNS + column]
			if term.cells[row][column] != string(cell.text[:cell.size]) {
				testing.expectf(t, false, "round %d, row %d, column %d: %q instead of %q", round, row, column, term.cells[row][column], string(cell.text[:cell.size]))
				return
			}
		}
		testing.expect(t, term.row == s.cursor.row && term.column == s.cursor.column)
		testing.expect(t, screen.present(&s) == nil, "an unchanged screen costs nothing")
	}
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
