package layout

// Lines that are in the text but on no row. Every question costs a binary
// search, however many ranges there are.

import "tzt:rope"

// Range is the lines first to last, both included.
Range :: struct {
	first, last: int,
}

// Hidden is a set of lines that are not shown. At least one line of the text
// must stay out of it.
Hidden :: struct {
	runs:        [dynamic]Run, // in order and apart
	// An edit moves every run behind it. Instead of touching them all, those
	// from index `from` on are stored as they were before shift was added; only
	// the ones between two edits are ever rewritten.
	from:        int,
	shift:       Shift,
}

@(private)
Run :: struct {
	using range: Range,
	before:      int, // hidden lines before first
}

@(private)
Shift :: struct {
	lines, before: int,
}

hidden_destroy :: proc(h: ^Hidden) {
	delete(h.runs)
}

// hidden_set replaces the lines of h. ranges must be in order and apart.
hidden_set :: proc(h: ^Hidden, ranges: []Range) {
	clear(&h.runs)
	reserve(&h.runs, len(ranges))
	h.from, h.shift = 0, {}
	before := 0
	reached := -1
	for r in ranges {
		assert(r.first > reached && r.last >= r.first, "layout: hidden ranges are not in order")
		reached = r.last
		append(&h.runs, Run{r, before})
		before += r.last - r.first + 1
	}
}

hidden_len :: proc(h: ^Hidden) -> int {
	return len(h.runs) if h != nil else 0
}

// hidden_range returns the index-th range.
hidden_range :: proc(h: ^Hidden, index: int) -> Range {
	return _run(h, index).range
}

// hidden_find returns the index of the range that holds line.
hidden_find :: proc(h: ^Hidden, line: int) -> (index: int, ok: bool) {
	if h == nil do return
	index = _last_run(h, line)
	return index, index >= 0 && line <= _run(h, index).last
}

// hidden_count returns how many lines are hidden.
hidden_count :: proc(h: ^Hidden) -> int {
	if hidden_len(h) == 0 do return 0
	return _behind(_run(h, len(h.runs) - 1))
}

// hidden_change follows an edit that made the lines [first, old_end) into
// [first, new_end). Ranges it touches are shown again; the others stay with
// their lines.
hidden_change :: proc(h: ^Hidden, first, old_end, new_end: int) {
	a := _last_run(h, first) // the first run that reaches first
	if a < 0 || _run(h, a).last < first do a += 1
	b := _last_run(h, old_end - 1) + 1 // the first run that starts at old_end or later
	b = max(a, b)
	if a == b && new_end == old_end do return
	_stored_from(h, b)
	h.shift.lines += new_end - old_end
	_remove(h, a, b)
}

// hidden_show shows the lines first to last again, as far as the range that
// holds first goes. What is left of that range stays hidden.
hidden_show :: proc(h: ^Hidden, first, last: int) {
	index, ok := hidden_find(h, first)
	if !ok do return
	run := _run(h, index)
	end := min(last, run.last)
	_stored_from(h, index + 1)
	count := 0
	if end < run.last {
		inject_at(&h.runs, index, Run{{end + 1, run.last}, run.before})
		count += 1
		h.from += 1
	}
	if first > run.first {
		inject_at(&h.runs, index, Run{{run.first, first - 1}, run.before})
		count += 1
		h.from += 1
		if count == 2 do h.runs[index + 1].before += first - run.first
	}
	h.shift.before -= end - first + 1
	// The run itself is behind its parts now. What it counted is already taken
	// off, so it goes as if it were empty.
	ordered_remove(&h.runs, index + count)
	h.from -= 1
}

// is_shown tells whether line is on a row.
is_shown :: proc(f: Flow, line: int) -> bool {
	_, hidden := hidden_find(f.hidden, line)
	return !hidden
}

// near_line returns line, or when it is hidden the shown one before it, or
// after it when there is none before.
near_line :: proc(f: Flow, line: int) -> int {
	if is_shown(f, line) do return line
	return _shown_line(f.hidden, max(_shown_before(f.hidden, line) - 1, 0))
}

// lines_from returns the shown line that is count shown lines below (or,
// negative, above) line, or the last one there is.
lines_from :: proc(f: Flow, line, count: int) -> int {
	last := last_line(f.text)
	if hidden_len(f.hidden) == 0 do return clamp(line + count, 0, last)
	shown := last + 1 - hidden_count(f.hidden)
	from := _shown_before(f.hidden, near_line(f, line))
	return _shown_line(f.hidden, clamp(from + count, 0, shown - 1))
}

// lines_between returns how many shown lines b is below a.
lines_between :: proc(f: Flow, a, b: int) -> int {
	if hidden_len(f.hidden) == 0 do return b - a
	return _shown_before(f.hidden, b) - _shown_before(f.hidden, a)
}

// first_shown and last_shown are the ends of what is on rows.
first_shown :: proc(f: Flow) -> int {
	return lines_from(f, 0, min(int) / 2)
}

last_shown :: proc(f: Flow) -> int {
	return lines_from(f, 0, max(int) / 2)
}

// _line_of returns the shown line that offset is on or belongs to.
@(private)
_line_of :: proc(f: Flow, offset: int) -> int {
	return near_line(f, min(rope.line_of(f.text, offset), last_line(f.text)))
}

// _shown_before returns how many shown lines are before line.
@(private)
_shown_before :: proc(h: ^Hidden, line: int) -> int {
	index := _last_run(h, line) if h != nil else -1
	if index < 0 do return line
	run := _run(h, index)
	return line - _behind(run) if line > run.last else run.first - run.before
}

// _shown_line returns the shown line that has index shown lines before it.
@(private)
_shown_line :: proc(h: ^Hidden, index: int) -> int {
	lo, hi := 0, len(h.runs)
	for lo < hi {
		middle := (lo + hi) / 2
		run := _run(h, middle)
		if run.first - run.before <= index do lo = middle + 1
		else do hi = middle
	}
	return index + _behind(_run(h, lo - 1)) if lo > 0 else index
}

// _last_run returns the index of the last run that starts at or before line,
// or -1.
@(private)
_last_run :: proc(h: ^Hidden, line: int) -> int {
	lo, hi := 0, len(h.runs)
	for lo < hi {
		middle := (lo + hi) / 2
		if _run(h, middle).first <= line do lo = middle + 1
		else do hi = middle
	}
	return lo - 1
}

@(private)
_run :: proc(h: ^Hidden, index: int) -> Run {
	run := h.runs[index]
	return _shifted(run, h.shift) if index >= h.from else run
}

@(private)
_shifted :: proc(run: Run, by: Shift) -> Run {
	return {{run.first + by.lines, run.last + by.lines}, run.before + by.before}
}

// _behind returns how many lines are hidden up to the end of run.
@(private)
_behind :: proc(run: Run) -> int {
	return run.before + run.last - run.first + 1
}

// _stored_from makes index the first run that shift is still missing in.
@(private)
_stored_from :: proc(h: ^Hidden, index: int) {
	for &run in h.runs[min(h.from, index):max(h.from, index)] {
		run = _shifted(run, h.shift if index > h.from else {-h.shift.lines, -h.shift.before})
	}
	h.from = index
}

// _remove drops the runs [a, b), where b is h.from.
@(private)
_remove :: proc(h: ^Hidden, a, b: int) {
	if a == b do return
	h.shift.before -= _behind(h.runs[b - 1]) - h.runs[a].before
	remove_range(&h.runs, a, b)
	h.from = a
}
