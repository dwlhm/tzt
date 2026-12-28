package vim

// Where a motion goes. Motions read the text and change nothing.

import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

// SCAN_MAX bounds how far one motion looks, so none can stall the editor.
@(private)
SCAN_MAX :: 1 << 20

@(private)
Kind :: enum {
	Exclusive,
	Inclusive,
	Linewise,
}

@(private)
Motion :: struct {
	at:            int,
	kind:          Kind,
	keeps_column:  bool,
	wanted_column: int, // with keeps_column
	jump:          bool,
}

@(private)
Find :: struct {
	char:     rune,
	backward: bool,
	before:   bool, // stop one short
}

// Text is what motions look at.
@(private)
Text :: struct {
	flow:   layout.Flow,
	reader: glyph.Reader,
}

@(private)
text_of :: proc(e: ^editor.Editor) -> Text {
	d := e.current
	return {flow = editor.flow(e, d), reader = {text = d.text}}
}

@(private)
line_of :: proc(t: ^Text, at: int) -> int {
	return min(rope.line_of(t.flow.text, at), layout.last_line(t.flow.text))
}

@(private)
line_end :: proc(t: ^Text, line: int) -> int {
	return max(rope.line_end(t.flow.text, line), layout.text_start(t.flow, line))
}

@(private)
class_at :: proc(t: ^Text, at: int, big: bool) -> glyph.Class {
	cluster := glyph.at(&t.reader, at)
	if len(cluster) == 0 do return .Newline
	class := glyph.class(cluster)
	return .Word if big && class == .Punctuation else class
}

@(private)
after :: proc(t: ^Text, at: int) -> int {
	return at + len(glyph.at(&t.reader, at))
}

// text_end returns where the last shown line ends, with its line break if it
// is also the last of the text.
@(private)
text_end :: proc(t: ^Text) -> int {
	last := layout.last_shown(t.flow)
	return rope.length(t.flow.text) if last == layout.last_line(t.flow.text) else line_end(t, last)
}

// next_shown returns line, or when it is hidden the shown one after it, or
// before it when there is none after.
@(private)
next_shown :: proc(t: ^Text, line: int) -> int {
	near := layout.near_line(t.flow, line)
	return near if near >= line else layout.lines_from(t.flow, near, 1)
}

// forward and back step over a line break, the hidden lines behind it and the
// margin at once.
@(private)
forward :: proc(t: ^Text, at: int) -> int {
	next := after(t, at)
	if next >= rope.length(t.flow.text) || class_at(t, at, false) != .Newline do return next
	line := line_of(t, at)
	below := layout.lines_from(t.flow, line, 1)
	return layout.text_start(t.flow, below) if below > line else text_end(t)
}

@(private)
back :: proc(t: ^Text, at: int) -> int {
	line := line_of(t, at)
	if at > layout.text_start(t.flow, line) do return glyph.prev(t.flow.text, at)
	above := layout.lines_from(t.flow, line, -1)
	return line_end(t, above) if above < line else at
}

@(private)
first_nonblank :: proc(t: ^Text, line: int) -> int {
	at, end := layout.text_start(t.flow, line), line_end(t, line)
	for at < end && class_at(t, at, false) == .Blank do at = after(t, at)
	return at
}

// lines moves count lines and keeps the column.
@(private)
lines :: proc(e: ^editor.Editor, t: ^Text, count: int) -> (m: Motion, ok: bool) {
	view := &e.current.view
	line := line_of(t, view.cursor)
	target := layout.lines_from(t.flow, line, count)
	return to_line(e, t, target), target != line
}

// to_line goes to a line and keeps the column.
@(private)
to_line :: proc(e: ^editor.Editor, t: ^Text, target: int) -> Motion {
	view := &e.current.view
	column := view.wanted_column if view.column_known else layout.column(t.flow, view.cursor)
	return {at = layout.at_column(t.flow, target, column), kind = .Linewise, keeps_column = true, wanted_column = column}
}

@(private)
word_forward :: proc(t: ^Text, from: int, big: bool) -> (at: int, ok: bool) {
	size := text_end(t)
	at = from
	start := class_at(t, at, big)
	if start != .Blank && start != .Newline {
		for at < size && class_at(t, at, big) == start {
			at = after(t, at)
			if at - from > SCAN_MAX do return from, false
		}
	}
	for at < size {
		class := class_at(t, at, big)
		if class != .Blank && class != .Newline do break
		if class == .Newline && at > from && at == layout.text_start(t.flow, line_of(t, at)) do break // an empty line
		at = forward(t, at)
		if at - from > SCAN_MAX do return from, false
	}
	return at, true
}

// word_end returns the last cluster of the word after from, or of the word
// at from when here is set.
@(private)
word_end :: proc(t: ^Text, from: int, big, here: bool) -> (at: int, ok: bool) {
	size := text_end(t)
	at = from if here else forward(t, from)
	for at < size {
		class := class_at(t, at, big)
		if class != .Blank && class != .Newline do break
		at = forward(t, at)
		if at - from > SCAN_MAX do return from, false
	}
	if at >= size do return from, false
	class := class_at(t, at, big)
	for {
		next := after(t, at)
		if next >= size || class_at(t, next, big) != class do return at, true
		at = next
		if at - from > SCAN_MAX do return from, false
	}
}

@(private)
word_back :: proc(t: ^Text, from: int, big: bool) -> (at: int, ok: bool) {
	first := layout.text_start(t.flow, layout.first_shown(t.flow))
	at = from
	for at > first {
		before := back(t, at)
		class := class_at(t, before, big)
		if class != .Blank && class != .Newline do break
		at = before
		if from - at > SCAN_MAX do return from, false
		if class == .Newline && at == layout.text_start(t.flow, line_of(t, at)) do return at, true
	}
	if at <= first do return first, first < from
	class := class_at(t, back(t, at), big)
	for at > first {
		before := back(t, at)
		if class_at(t, before, big) != class do break
		at = before
		if from - at > SCAN_MAX do return from, false
	}
	return at, true
}

// find_char looks for the count-th match inside the line.
@(private)
find_char :: proc(t: ^Text, from: int, f: Find, count: int) -> (at: int, ok: bool) {
	line := line_of(t, from)
	start, end := layout.text_start(t.flow, line), line_end(t, line)
	at = from
	left := count
	previous := from
	for left > 0 {
		previous = at
		if f.backward {
			if at <= start || from - at > SCAN_MAX do return from, false
			at = glyph.prev(t.flow.text, at)
		} else {
			at = after(t, at)
			if at >= end || at - from > SCAN_MAX do return from, false
		}
		if is_char(glyph.at(&t.reader, at), f.char) do left -= 1
	}
	return previous if f.before else at, true
}

@(private)
is_char :: proc(cluster: []u8, char: rune) -> bool {
	for r in string(cluster) do return r == char
	return false
}

// paragraph goes to the next empty line in the given direction.
@(private)
paragraph :: proc(t: ^Text, from: int, direction: int) -> (at: int, ok: bool) {
	line := line_of(t, from)
	empty :: proc(t: ^Text, line: int) -> bool {
		return layout.text_start(t.flow, line) == line_end(t, line)
	}
	for {
		next := layout.lines_from(t.flow, line, direction)
		if next == line do break
		start := layout.text_start(t.flow, next)
		if empty(t, next) && !empty(t, line) do return start, true
		if abs(start - from) > SCAN_MAX do return from, false
		line = next
	}
	return layout.text_start(t.flow, line) if direction < 0 else line_end(t, line), true
}

// Bytes reads single bytes in any order without a tree lookup for each.
@(private)
Bytes :: struct {
	text:  ^rope.Node,
	chunk: []u8,
	start: int,
}

@(private)
byte_at :: proc(b: ^Bytes, at: int) -> u8 {
	if at < b.start || at >= b.start + len(b.chunk) do b.chunk, b.start = rope.chunk_at(b.text, at)
	return b.chunk[at - b.start] if len(b.chunk) > 0 else 0
}

@(private)
PAIRS := [?][2]u8{{'(', ')'}, {'[', ']'}, {'{', '}'}, {'<', '>'}}

// other_end walks from the bracket at at to the one that closes or opens it.
@(private)
other_end :: proc(text: ^rope.Node, at: int, pair: [2]u8) -> (other: int, ok: bool) {
	b := Bytes{text = text}
	step := 1 if byte_at(&b, at) == pair[0] else -1
	depth := 0
	for i := at; i >= 0 && i < rope.length(text) && abs(i - at) <= SCAN_MAX; i += step {
		switch byte_at(&b, i) {
		case pair[0]:
			depth += step
		case pair[1]:
			depth -= step
		}
		if depth == 0 do return i, true
	}
	return at, false
}

// enclosing returns the bracket before at that is still open there.
@(private)
enclosing :: proc(text: ^rope.Node, at: int, pair: [2]u8) -> (open: int, ok: bool) {
	b := Bytes{text = text}
	if byte_at(&b, at) == pair[0] do return at, true
	depth := 0
	for i := at - 1; i >= 0 && at - i <= SCAN_MAX; i -= 1 {
		switch byte_at(&b, i) {
		case pair[1]:
			depth += 1
		case pair[0]:
			if depth == 0 do return i, true
			depth -= 1
		}
	}
	return at, false
}

// matching goes from the first bracket at or after from to its partner.
@(private)
matching :: proc(t: ^Text, from: int) -> (at: int, ok: bool) {
	b := Bytes{text = t.flow.text}
	end := line_end(t, line_of(t, from))
	for i in from ..< min(end, from + SCAN_MAX) {
		c := byte_at(&b, i)
		for pair in PAIRS[:3] do if c == pair[0] || c == pair[1] do return other_end(t.flow.text, i, pair)
	}
	return from, false
}

// object returns the bytes of a text object such as iw, a(, af, or aa.
@(private)
object :: proc(t: ^Text, path: string, from: int, char: rune, around: bool) -> (start, end: int, kind: Kind, ok: bool) {
	text := t.flow.text
	switch char {
	case 'w', 'W':
		big := char == 'W'
		line := line_of(t, from)
		first, last := layout.text_start(t.flow, line), line_end(t, line)
		if first == last do return
		class := class_at(t, from, big)
		start, end = from, from
		for start > first && class_at(t, glyph.prev(text, start), big) == class && from - start <= SCAN_MAX do start = glyph.prev(text, start)
		for end < last && class_at(t, end, big) == class && end - from <= SCAN_MAX do end = after(t, end)
		if around {
			start, end = _with_space(t, start, end, first, last)
		}
		return start, end, .Exclusive, true
	case 'p':
		line := line_of(t, from)
		first, last := line, line
		filled :: proc(t: ^Text, line: int) -> bool {
			return line_end(t, line) > layout.text_start(t.flow, line)
		}
		here := filled(t, line)
		for first > 0 && filled(t, first - 1) == here && line - first < SCAN_LINES do first -= 1
		bottom := layout.last_line(text)
		for last < bottom && filled(t, last + 1) == here && last - line < SCAN_LINES do last += 1
		if around do for last < bottom && filled(t, last + 1) != here && last - line < SCAN_LINES do last += 1
		return layout.text_start(t.flow, first), line_end(t, last), .Linewise, true
	case '"', '\'', '`':
		return _quoted(t, from, u8(char), around)
	case 'f':
		return _scope_object(t, path, from, .Function, around)
	case 'c':
		return _scope_object(t, path, from, .Type_Decl, around)
	case 'o':
		return _scope_object(t, path, from, .Control, around)
	case 'a':
		return _argument_object(t, path, from, around)
	case 't':
		x := _element(t, from, 1) or_return
		if around do return x.start, x.end, .Exclusive, true
		return x.inner, x.inner_end, .Exclusive, true
	case 'b':
		return _bracketed(text, from, PAIRS[0], around)
	case 'B':
		return _bracketed(text, from, PAIRS[2], around)
	}
	for pair in PAIRS do if char == rune(pair[0]) || char == rune(pair[1]) do return _bracketed(text, from, pair, around)
	return
}

// _with_space adds the blanks after an object, or else those before it.
@(private)
_with_space :: proc(t: ^Text, start, end, first, last: int) -> (from, to: int) {
	from, to = start, end
	for to < last && class_at(t, to, false) == .Blank && to - end <= SCAN_MAX do to = after(t, to)
	if to > end do return
	for from > first && class_at(t, back(t, from), false) == .Blank && start - from <= SCAN_MAX do from = back(t, from)
	return
}

@(private)
SCAN_LINES :: 10_000

@(private)
_bracketed :: proc(text: ^rope.Node, from: int, pair: [2]u8, around: bool) -> (start, end: int, kind: Kind, ok: bool) {
	at := from
	b := Bytes{text = text}
	if from < rope.length(text) && byte_at(&b, from) == pair[1] do at = other_end(text, from, pair) or_return
	start = enclosing(text, at, pair) or_return
	end = other_end(text, start, pair) or_return
	if around do return start, end + 1, .Exclusive, true
	return start + 1, end, .Exclusive, true
}

// _quoted pairs the quotes of the line from its start.
@(private)
_quoted :: proc(t: ^Text, from: int, quote: u8, around: bool) -> (start, end: int, kind: Kind, ok: bool) {
	line := line_of(t, from)
	first, last := layout.text_start(t.flow, line), line_end(t, line)
	b := Bytes{text = t.flow.text}
	open := -1
	for i := first; i < min(last, first + SCAN_MAX); i += 1 {
		switch byte_at(&b, i) {
		case '\\':
			i += 1
		case quote:
			if open < 0 {
				open = i
				continue
			}
			if i >= from {
				if around {
					start, end = _with_space(t, open, i + 1, first, last)
					return start, end, .Exclusive, true
				}
				return open + 1, i, .Exclusive, true
			}
			open = -1
		}
	}
	return
}
