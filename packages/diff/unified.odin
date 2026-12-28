package diff

import "core:fmt"
import "core:strings"
import "tzt:rope"

// CONTEXT is how many common lines are shown around a change.
CONTEXT :: 3

Kind :: enum {
	Hunk, // "@@ -1,2 +1,3 @@"
	Same,
	Removed,
	Added,
	Note, // "\ No newline at end of file"
}

// Row is one line that unified wrote.
Row :: struct {
	kind:       Kind,
	line:       int, // the line of new it is about, from 0
	start, end: int, // its bytes in the builder, without the line break
}

// unified writes the hunks to b as `diff -u` does, without the two lines that
// name the texts, and returns what each line it wrote is.
unified :: proc(b: ^strings.Builder, old, new: ^rope.Node, hunks: []Hunk, allocator := context.allocator) -> []Row {
	rows := make([dynamic]Row, allocator)
	old_count, new_count := line_count(old), line_count(new)
	for first := 0; first < len(hunks); {
		last := first
		for last + 1 < len(hunks) && hunks[last + 1].old_start - hunks[last].old_end <= 2 * CONTEXT do last += 1
		before := min(hunks[first].old_start, CONTEXT)
		after := min(old_count - hunks[last].old_end, CONTEXT)
		old_from, old_to := hunks[first].old_start - before, hunks[last].old_end + after
		new_from, new_to := hunks[first].new_start - before, hunks[last].new_end + after

		start := len(b.buf)
		// An empty side is named by the line before it.
		fmt.sbprintf(b, "@@ -%d,%d +%d,%d @@", old_from + int(old_to > old_from), old_to - old_from, new_from + int(new_to > new_from), new_to - new_from)
		_end_row(b, &rows, .Hunk, hunks[first].new_start, start)
		at := new_from
		for hunk in hunks[first:last + 1] {
			for ; at < hunk.new_start; at += 1 do _write_line(b, &rows, new, at, new_count, .Same, at)
			for line in hunk.old_start ..< hunk.old_end do _write_line(b, &rows, old, line, old_count, .Removed, hunk.new_start)
			for ; at < hunk.new_end; at += 1 do _write_line(b, &rows, new, at, new_count, .Added, at)
		}
		for ; at < new_to; at += 1 do _write_line(b, &rows, new, at, new_count, .Same, at)
		first = last + 1
	}
	return rows[:]
}

@(private)
_write_line :: proc(b: ^strings.Builder, rows: ^[dynamic]Row, text: ^rope.Node, line, count: int, kind: Kind, about: int) {
	start := len(b.buf)
	#partial switch kind {
	case .Removed:
		strings.write_byte(b, '-')
	case .Added:
		strings.write_byte(b, '+')
	case:
		strings.write_byte(b, ' ')
	}
	from, to := rope.line_start(text, line), rope.line_end(text, line)
	at := len(b.buf)
	resize(&b.buf, at + to - from)
	rope.read(text, from, b.buf[at:])
	_end_row(b, rows, kind, about, start)
	if line == count - 1 && kind != .Same && lacks_final_break(text) {
		start = len(b.buf)
		strings.write_string(b, "\\ No newline at end of file")
		_end_row(b, rows, .Note, about, start)
	}
}

@(private)
_end_row :: proc(b: ^strings.Builder, rows: ^[dynamic]Row, kind: Kind, line, start: int) {
	append(rows, Row{kind, line, start, len(b.buf)})
	strings.write_byte(b, '\n')
}
