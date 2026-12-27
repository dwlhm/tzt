package screen

// Rows that only moved up or down are moved by the terminal itself, so that
// present has nothing left to write for them.

import "core:mem"

// Scroll moves the rows from top to bottom, both included. The row at r gets
// what was at r + shift, or blanks when that is outside.
@(private)
Scroll :: struct {
	top, bottom, shift: int,
}

// The sequences of a scroll take about this many bytes, so it has to save
// more cells than that.
@(private)
SCROLL_BYTES :: 20

// _scroll moves what can be moved, on the terminal and in shown. It expects
// the default style, which is what the terminal fills the exposed rows with.
@(private)
_scroll :: proc(s: ^Screen, changes: int) -> bool {
	scroll := _find_scroll(s, changes)
	if scroll.shift == 0 || _cells_saved(s, scroll) <= SCROLL_BYTES do return false

	distance := abs(scroll.shift)
	append(&s.out, "\x1b[")
	_append_int(&s.out, scroll.top + 1)
	append(&s.out, ';')
	_append_int(&s.out, scroll.bottom + 1)
	append(&s.out, "r\x1b[")
	_append_int(&s.out, distance)
	append(&s.out, 'S' if scroll.shift > 0 else 'T')
	append(&s.out, "\x1b[r")

	region := s.shown[scroll.top * s.columns:(scroll.bottom + 1) * s.columns]
	hashes := s.shown_hash[scroll.top:scroll.bottom + 1]
	exposed := distance * s.columns
	kept := len(region) - exposed
	blank := _blank({})
	if scroll.shift > 0 {
		copy(region, region[exposed:])
		region = region[kept:]
		copy(hashes, hashes[distance:])
		hashes = hashes[len(hashes) - distance:]
	} else {
		copy(region[exposed:], region[:kept])
		region = region[:exposed]
		copy(hashes[distance:], hashes[:len(hashes) - distance])
		hashes = hashes[:distance]
	}
	for &cell in region do cell = blank
	blank_hash := _row_hash(region[:s.columns])
	for &h in hashes do h = blank_hash
	return true
}

// _find_scroll returns the scroll that puts the most changed rows in place;
// its shift is 0 when there is none.
@(private)
_find_scroll :: proc(s: ^Screen, changes: int) -> (best: Scroll) {
	for row in 0 ..< s.rows {
		if s.changed[row] {
			s.next_hash[row] = _row_hash(s.next[row * s.columns:(row + 1) * s.columns])
		} else {
			s.next_hash[row] = s.shown_hash[row]
		}
	}

	// The shortest of equals wins: it exposes the fewest rows.
	best_score := 0
	for distance in 1 ..< s.rows {
		// No larger distance can beat best_score once best_score >= remaining rows.
		if best_score >= changes || best_score >= s.rows - distance do break
		for shift in ([?]int{distance, -distance}) {
			score, first := 0, 0
			for row in max(0, -shift) ..< min(s.rows, s.rows - shift) {
				if score == 0 do first = row
				if !s.changed[row] {
					score = max(score - 1, 0)
				} else if s.next_hash[row] == s.shown_hash[row + shift] && _same_row(s, row, row + shift) {
					score += 1
				}
				if score > best_score {
					best_score = score
					best = {min(first, first + shift), max(row, row + shift), shift}
				}
			}
		}
	}
	return
}

// _row_hash hashes one row of cells for O(1) shift candidate filtering.
@(private)
_row_hash :: proc(row: []Cell) -> u64 {
	h: u64 = 14695981039346656037
	bytes := mem.slice_to_bytes(row)
	words := mem.slice_data_cast([]u64, bytes)
	for w in words do h = (h ~ w) * 1099511628211
	for i := len(words) * 8; i < len(bytes); i += 1 do h = (h ~ u64(bytes[i])) * 1099511628211
	return h
}

// _cells_saved counts how many fewer cells differ after the scroll.
@(private)
_cells_saved :: proc(s: ^Screen, scroll: Scroll) -> (saved: int) {
	blank := _blank({})
	for row in scroll.top ..= scroll.bottom {
		from := row + scroll.shift
		exposed := from < scroll.top || from > scroll.bottom
		for column in 0 ..< s.columns {
			at := row * s.columns + column
			moved := blank if exposed else s.shown[from * s.columns + column]
			saved += int(s.next[at] != s.shown[at]) - int(s.next[at] != moved)
		}
	}
	return
}

@(private)
_same_row :: proc(s: ^Screen, next, shown: int) -> bool {
	a := s.next[next * s.columns:(next + 1) * s.columns]
	b := s.shown[shown * s.columns:(shown + 1) * s.columns]
	return mem.compare(mem.slice_to_bytes(a), mem.slice_to_bytes(b)) == 0
}
