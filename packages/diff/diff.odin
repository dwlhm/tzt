package diff

// Which lines differ between two texts, and that written down as a unified
// diff. Everything here only reads the texts, so it may run on any thread.

import "core:slice"
import "tzt:rope"

// Hunk: the lines [old_start, old_end) became [new_start, new_end). One of the
// two may be empty. Between two hunks there is at least one common line.
Hunk :: struct {
	old_start, old_end: int,
	new_start, new_end: int,
}

// COST_MAX is how many added and removed lines are looked for step by step.
// The work grows with the square of it. Texts that differ more are first cut at
// the lines that both have exactly once.
@(private)
COST_MAX :: 512

// Run is a stretch of lines that both texts have.
@(private)
Run :: struct {
	old, new, count: int,
}

@(private)
Work :: struct {
	old, new: []u64, // a number for every line
	runs:     [dynamic]Run,
	reached:  [dynamic]i32, // see _shortest
}

// compare returns what turns old into new, in order. A line break at the very
// end makes no difference; see final_break_differs.
compare :: proc(old, new: ^rope.Node, allocator := context.allocator) -> []Hunk {
	w := Work{old = _lines(old), new = _lines(new)}
	defer {
		delete(w.old)
		delete(w.new)
		delete(w.runs)
		delete(w.reached)
	}
	_match(&w, 0, len(w.old), 0, len(w.new))

	hunks := make([dynamic]Hunk, allocator)
	a, b := 0, 0
	for run in w.runs {
		if run.old > a || run.new > b do append(&hunks, Hunk{a, run.old, b, run.new})
		a, b = run.old + run.count, run.new + run.count
	}
	if a < len(w.old) || b < len(w.new) do append(&hunks, Hunk{a, len(w.old), b, len(w.new)})
	return hunks[:]
}

// final_break_differs tells whether only one of two texts ends in a line break.
final_break_differs :: proc(old, new: ^rope.Node) -> bool {
	return lacks_final_break(old) != lacks_final_break(new)
}

// lacks_final_break is false for a text without any line.
lacks_final_break :: proc(text: ^rope.Node) -> bool {
	size := rope.length(text)
	if size == 0 do return false
	last, _ := rope.chunk_at(text, size - 1)
	return last[len(last) - 1] != '\n'
}

// line_count counts lines as compare does: a final line break starts no line.
line_count :: proc(text: ^rope.Node) -> int {
	size := rope.length(text)
	if size == 0 do return 0
	return rope.line_count(text) - (0 if lacks_final_break(text) else 1)
}

@(private)
_lines :: proc(text: ^rope.Node) -> []u64 {
	START :: u64(0xcbf29ce484222325)
	out := make([]u64, line_count(text))
	line := 0
	h := START
	size := rope.length(text)
	for at := 0; at < size; {
		chunk, start := rope.chunk_at(text, at)
		for c in chunk[at - start:] {
			if c == '\n' {
				out[line] = h
				line += 1
				h = START
			} else {
				h = (h ~ u64(c)) * 0x100000001b3
			}
		}
		at = start + len(chunk)
	}
	if line < len(out) do out[line] = h
	return out
}

@(private)
_add_run :: proc(w: ^Work, old, new, count: int) {
	if count == 0 do return
	if len(w.runs) > 0 {
		last := &w.runs[len(w.runs) - 1]
		if last.old + last.count == old && last.new + last.count == new {
			last.count += count
			return
		}
	}
	append(&w.runs, Run{old, new, count})
}

// _match adds the common lines of old[a0:a1] and new[b0:b1] to the runs.
@(private)
_match :: proc(w: ^Work, a0, a1, b0, b1: int) {
	a0, a1, b0, b1 := a0, a1, b0, b1
	head := slice.prefix_length(w.old[a0:a1], w.new[b0:b1])
	_add_run(w, a0, b0, head)
	a0 += head
	b0 += head
	tail := 0
	for a1 - tail > a0 && b1 - tail > b0 && w.old[a1 - 1 - tail] == w.new[b1 - 1 - tail] do tail += 1
	a1 -= tail
	b1 -= tail
	if a0 < a1 && b0 < b1 && !_shortest(w, a0, a1, b0, b1) do _between_anchors(w, a0, a1, b0, b1)
	_add_run(w, a1, b1, tail)
}

// _shortest finds the fewest changes (Myers), or gives up after COST_MAX.
@(private)
_shortest :: proc(w: ^Work, a0, a1, b0, b1: int) -> bool {
	OUTSIDE :: i32(-1)
	// reached holds, one row per number of changes d, how far old gets on each
	// diagonal k = x - y from -d to d in steps of 2.
	row :: proc(d: int) -> int {return d * (d + 1) / 2}
	// step returns where the best path to diagonal i of row d starts its run of
	// common lines, and the diagonal in the row before it came from.
	step :: proc(before: []i32, d, i, n, m: int) -> (x: i32, from: int) {
		if d == 0 do return 0, 0
		x = OUTSIDE
		k := 2 * i - d
		if i < d && before[i] != OUTSIDE && int(before[i]) - k <= m do x, from = before[i], i
		if i > 0 && before[i - 1] != OUTSIDE && int(before[i - 1]) + 1 <= n && before[i - 1] + 1 > x do x, from = before[i - 1] + 1, i - 1
		return
	}

	a, b := w.old[a0:a1], w.new[b0:b1]
	n, m := len(a), len(b)
	clear(&w.reached)
	for d in 0 ..= min(n + m, COST_MAX) {
		resize(&w.reached, row(d + 1))
		before, now := w.reached[row(max(d - 1, 0)):row(d)], w.reached[row(d):]
		for i in 0 ..= d {
			start, _ := step(before, d, i, n, m)
			now[i] = start
			if start == OUTSIDE do continue
			x := int(start)
			y := x - (2 * i - d)
			for x < n && y < m && a[x] == b[y] {
				x += 1
				y += 1
			}
			now[i] = i32(x)
			if x < n || y < m do continue

			// Walk back from the end; the runs come out last first.
			first := len(w.runs)
			at := i
			for back := d; back >= 0; back -= 1 {
				before = w.reached[row(max(back - 1, 0)):row(back)]
				end := int(w.reached[row(back) + at])
				begun, from := step(before, back, at, n, m)
				if count := end - int(begun); count > 0 {
					append(&w.runs, Run{a0 + int(begun), b0 + int(begun) - (2 * at - back), count})
				}
				at = from
			}
			slice.reverse(w.runs[first:])
			return true
		}
	}
	return false
}

// _between_anchors takes the lines that both texts have exactly once, keeps the
// most that are in the same order, and matches what lies between them. Without
// any, everything counts as changed.
@(private)
_between_anchors :: proc(w: ^Work, a0, a1, b0, b1: int) {
	Seen :: struct {
		old, new:             int,
		old_count, new_count: int,
	}
	seen := make(map[u64]Seen)
	defer delete(seen)
	for h, i in w.old[a0:a1] {
		s := seen[h]
		s.old, s.old_count = a0 + i, s.old_count + 1
		seen[h] = s
	}
	for h, i in w.new[b0:b1] {
		s := seen[h] or_continue
		s.new, s.new_count = b0 + i, s.new_count + 1
		seen[h] = s
	}
	Anchor :: struct {
		old, new, before: int, // before: the anchor in front of it, -1: none
	}
	anchors := make([dynamic]Anchor)
	defer delete(anchors)
	for h, i in w.old[a0:a1] {
		s := seen[h]
		if s.old_count == 1 && s.new_count == 1 do append(&anchors, Anchor{a0 + i, s.new, -1})
	}
	// The longest rising row: ends[n] is the anchor with the smallest line in new
	// that can end a row of n + 1.
	ends := make([dynamic]int)
	defer delete(ends)
	for &anchor, i in anchors {
		low, high := 0, len(ends)
		for low < high {
			middle := (low + high) / 2
			if anchors[ends[middle]].new < anchor.new do low = middle + 1
			else do high = middle
		}
		if low > 0 do anchor.before = ends[low - 1]
		if low == len(ends) do append(&ends, i)
		else do ends[low] = i
	}
	if len(ends) == 0 do return
	kept := make([]Anchor, len(ends))
	defer delete(kept)
	for i, n := ends[len(ends) - 1], len(ends) - 1; i >= 0; i, n = anchors[i].before, n - 1 do kept[n] = anchors[i]

	a, b := a0, b0
	for anchor in kept {
		if anchor.old < a || anchor.new < b do continue
		_match(w, a, anchor.old, b, anchor.new)
		_add_run(w, anchor.old, anchor.new, 1)
		a, b = anchor.old + 1, anchor.new + 1
	}
	_match(w, a, a1, b, b1)
}
