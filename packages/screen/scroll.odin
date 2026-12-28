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
	if scroll.shift == 0 || !_is_worth_it(s, scroll) do return false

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
	PRIME :: 1099511628211
	bytes := mem.slice_to_bytes(row)
	words := mem.slice_data_cast([]u64, bytes)
	// Each multiplication waits for the one before it, so four go side by side.
	lanes := [4]u64{14695981039346656037, 14695981039346656039, 14695981039346656041, 14695981039346656043}
	i := 0
	for ; i + 4 <= len(words); i += 4 {
		lanes[0] = (lanes[0] ~ words[i]) * PRIME
		lanes[1] = (lanes[1] ~ words[i + 1]) * PRIME
		lanes[2] = (lanes[2] ~ words[i + 2]) * PRIME
		lanes[3] = (lanes[3] ~ words[i + 3]) * PRIME
	}
	h := lanes[0]
	for lane in lanes[1:] do h = (h ~ lane) * PRIME
	for w in words[i:] do h = (h ~ w) * PRIME
	for b in bytes[len(words) * size_of(u64):] do h = (h ~ u64(b)) * PRIME
	return h
}

// _is_worth_it tells whether more than SCROLL_BYTES cells fewer differ after the
// scroll. Rows that it puts in place can only add to that, so they are counted
// last, and only as far as it takes.
@(private)
_is_worth_it :: proc(s: ^Screen, scroll: Scroll) -> bool {
	blank := _blank({})
	in_place :: proc(s: ^Screen, scroll: Scroll, row: int) -> bool {
		from := row + scroll.shift
		return from >= scroll.top && from <= scroll.bottom && s.next_hash[row] == s.shown_hash[from] && _same_row(s, row, from)
	}
	saved := 0
	for row in scroll.top ..= scroll.bottom do if !in_place(s, scroll, row) {
		from := row + scroll.shift
		exposed := from < scroll.top || from > scroll.bottom
		for column in 0 ..< s.columns {
			at := row * s.columns + column
			moved := blank if exposed else s.shown[from * s.columns + column]
			saved += int(s.next[at] != s.shown[at]) - int(s.next[at] != moved)
		}
	}
	for row in scroll.top ..= scroll.bottom do if s.changed[row] && in_place(s, scroll, row) {
		for column in 0 ..< s.columns {
			at := row * s.columns + column
			saved += int(s.next[at] != s.shown[at])
		}
		if saved > SCROLL_BYTES do return true
	}
	return saved > SCROLL_BYTES
}

@(private)
_same_row :: proc(s: ^Screen, next, shown: int) -> bool {
	a := s.next[next * s.columns:(next + 1) * s.columns]
	b := s.shown[shown * s.columns:(shown + 1) * s.columns]
	return mem.compare(mem.slice_to_bytes(a), mem.slice_to_bytes(b)) == 0
}
