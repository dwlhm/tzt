package screen_tests

import "core:strconv"
import "core:strings"
import "core:testing"
import "tzt:screen"

Shown :: struct {
	text:  string, // "" is covered by the wide character to its left
	style: screen.Style,
}

// Terminal does what present's bytes say, and knows nothing else.
Terminal :: struct {
	rows, columns: int,
	cells:         []Shown,
	row, column:   int,
	top, bottom:   int, // the scroll region, both included
	style:         screen.Style,
	ups, downs:    int, // scrolls so far
}

new_terminal :: proc(rows, columns: int) -> Terminal {
	return {rows = rows, columns = columns, bottom = rows - 1, cells = make([]Shown, rows * columns, context.temp_allocator)}
}

receive :: proc(t: ^testing.T, term: ^Terminal, bytes: string, loc := #caller_location) {
	rest := bytes
	for len(rest) > 0 {
		if strings.has_prefix(rest, "\x1b[") {
			end := 2
			for rest[end] < '@' || rest[end] > '~' do end += 1
			numbers := rest[2:end]
			switch rest[end] {
			case 'H':
				term.row, term.column = _pair(numbers)
			case 'J':
				for &cell in term.cells do cell = {" ", term.style}
			case 'm':
				_select_style(t, term, numbers, loc)
			case 'r':
				term.top, term.bottom = 0, term.rows - 1
				if numbers != "" do term.top, term.bottom = _pair(numbers)
				testing.expect(t, 0 <= term.top && term.top < term.bottom && term.bottom < term.rows, "a region has two rows or more", loc = loc)
				term.row, term.column = 0, 0
			case 'S':
				lines, _ := strconv.parse_int(numbers)
				_scroll_region(term, lines)
				term.ups += 1
			case 'T':
				lines, _ := strconv.parse_int(numbers)
				_scroll_region(term, -lines)
				term.downs += 1
			case 'h', 'l', 'q':
			case:
				testing.expectf(t, false, "unknown sequence %q", rest[:end + 1], loc = loc)
			}
			rest = rest[end + 1:]
			continue
		}
		text, width := rest[:1], 1
		if strings.has_prefix(rest, "漢") do text, width = rest[:len("漢")], 2
		row := term.cells[term.row * term.columns:][:term.columns]
		// Writing on half of a wide character destroys the other half.
		for i in 0 ..< width {
			at := term.column + i
			if row[at].text == "" && at > 0 do row[at - 1].text = " "
			if at + 1 < term.columns && row[at + 1].text == "" do row[at + 1].text = " "
		}
		row[term.column] = {strings.clone(text, context.temp_allocator), term.style}
		if width == 2 do row[term.column + 1] = {"", term.style}
		term.column += width
		rest = rest[len(text):]
	}
}

// expect_shown compares every cell and the cursor with what was asked for.
expect_shown :: proc(t: ^testing.T, term: ^Terminal, s: ^screen.Screen, loc := #caller_location) -> bool {
	for &cell, at in s.next {
		shown := term.cells[at]
		if shown.text != string(cell.text[:cell.size]) || shown.style != cell.style {
			testing.expectf(t, false, "row %d, column %d: %v instead of %q %v", at / s.columns, at % s.columns, shown, string(cell.text[:cell.size]), cell.style, loc = loc)
			return false
		}
	}
	testing.expect(t, term.top == 0 && term.bottom == term.rows - 1, "the scroll region is given back", loc = loc)
	return testing.expect(t, term.row == s.cursor.row && term.column == s.cursor.column, "the cursor is in place", loc = loc)
}

@(private = "file")
_pair :: proc(numbers: string) -> (int, int) {
	first, _, second := strings.partition(numbers, ";")
	a, _ := strconv.parse_int(first)
	b, _ := strconv.parse_int(second)
	return a - 1, b - 1
}

// _scroll_region moves the region's content up, or down when lines is negative.
@(private = "file")
_scroll_region :: proc(term: ^Terminal, lines: int) {
	before := make([]Shown, len(term.cells), context.temp_allocator)
	copy(before, term.cells)
	for row in term.top ..= term.bottom do for column in 0 ..< term.columns {
		from := row + lines
		inside := from >= term.top && from <= term.bottom
		// Exposed rows get the background that is selected now.
		term.cells[row * term.columns + column] = before[from * term.columns + column] if inside else {" ", {bg = term.style.bg}}
	}
}

@(private = "file")
_select_style :: proc(t: ^testing.T, term: ^Terminal, numbers: string, loc := #caller_location) {
	parts := strings.split(numbers, ";", context.temp_allocator)
	for i := 0; i < len(parts); i += 1 {
		switch parts[i] {
		case "0":
			term.style = {}
		case "1":
			term.style.attrs += {.Bold}
		case "2":
			term.style.attrs += {.Dim}
		case "3":
			term.style.attrs += {.Italic}
		case "4":
			term.style.attrs += {.Underline}
		case "7":
			term.style.attrs += {.Reverse}
		case "38", "48":
			index, _ := strconv.parse_int(parts[i + 2])
			color := screen.Color(index + 1)
			if parts[i] == "38" do term.style.fg = color
			else do term.style.bg = color
			i += 2
		case:
			testing.expectf(t, false, "unknown style %q", numbers, loc = loc)
		}
	}
}
