package glyph

// What one character is, for the person editing (extended grapheme clusters,
// UAX #29) and for the terminal (the cells it takes). The two disagree on
// some scripts: a cluster the terminal splits is measured part by part.

import "core:fmt"
import "core:unicode"
import "core:unicode/utf8"
import "term:text/segment"
import width "term:vt/unicode_width"
import "tzt:rope"

TAB_STOP :: 8

// MAX_BYTES is the longest cluster kept whole; a longer one is cut there.
MAX_BYTES :: 256

// Reader walks a text without a tree lookup per character.
Reader :: struct {
	text:  ^rope.Node,
	start: int,
	bytes: []u8,
	buf:   [8 * MAX_BYTES]u8,
}

// at returns the bytes of the cluster that starts at offset, empty at the end
// of the text. A newline is always a cluster of its own. The bytes are valid
// until the next call.
at :: proc(r: ^Reader, offset: int) -> []u8 {
	i := offset - r.start
	reaches_end := r.start + len(r.bytes) == rope.length(r.text)
	if r.bytes == nil || i < 0 || i + MAX_BYTES > len(r.bytes) && !reaches_end {
		r.start = offset
		r.bytes = rope.read(r.text, offset, r.buf[:])
		i = 0
	}
	if i >= len(r.bytes) do return nil
	rest := r.bytes[i:min(i + MAX_BYTES, len(r.bytes))]
	if len(rest) <= 1 do return rest
	if _plain(rest[0]) && rest[1] < utf8.RUNE_SELF || rest[0] == '\r' do return rest[:1]
	return rest[:segment.grapheme_next(string(rest), 0)]
}

// first_size returns how long the first cluster of text is.
first_size :: proc(text: string) -> int {
	if len(text) <= 1 do return len(text)
	if _plain(text[0]) && text[1] < utf8.RUNE_SELF || text[0] == '\r' || text[0] == '\n' do return 1
	return segment.grapheme_next(text[:min(MAX_BYTES, len(text))], 0)
}

// next returns the offset after the cluster that starts at offset.
next :: proc(text: ^rope.Node, offset: int) -> int {
	r := Reader{text = text}
	return offset + len(at(&r, offset))
}

// prev returns where the cluster that ends at offset starts.
prev :: proc(text: ^rope.Node, offset: int) -> int {
	if offset <= 1 do return 0
	return floor(text, offset - 1)
}

// floor returns where the cluster that holds the byte at offset starts.
floor :: proc(text: ^rope.Node, offset: int) -> int {
	if offset <= 0 do return 0
	buf: [MAX_BYTES + 2]u8
	base := max(offset - MAX_BYTES, 0)
	bytes := rope.read(text, base, buf[:offset - base + 1])

	// Between two plain ASCII characters there is always a boundary.
	from := 0
	for i := len(bytes) - 1; i > 0; i -= 1 {
		if _plain(bytes[i - 1]) && _plain(bytes[i]) || bytes[i - 1] == '\n' {
			from = i
			break
		}
	}
	for from == 0 && base > 0 && from < len(bytes) - 1 && !utf8.rune_start(bytes[from]) do from += 1

	r := Reader{text = text}
	start := base + from
	for {
		end := start + len(at(&r, start))
		if end > offset || end == start do return start
		start = end
	}
}

// Shape is how a cluster appears on screen.
Shape :: struct {
	text:    string,
	cells:   int,
	escaped: bool, // stands for something with no picture of its own
}

SHAPE_BUFFER :: 16

// shape gives the picture of cluster at column. Anything that would move the
// cursor, reorder the line or stay invisible is spelled out instead.
shape :: proc(cluster: []u8, column: int, buf: ^[SHAPE_BUFFER]u8, tab_stop := TAB_STOP) -> Shape {
	first := cluster[0]
	if len(cluster) == 1 {
		if _plain(first) do return {string(cluster), 1, false}
		if first == '\t' {
			stop := tab_stop if tab_stop > 0 && tab_stop <= SHAPE_BUFFER else TAB_STOP
			cells := stop - column % stop
			for &b in buf[:cells] do b = ' '
			return {string(buf[:cells]), cells, false}
		}
		if first < utf8.RUNE_SELF {
			buf[0], buf[1] = '^', first ~ 0x40
			return {string(buf[:2]), 2, true}
		}
	}
	r, size := utf8.decode_rune(cluster)
	if r == utf8.RUNE_ERROR && size == 1 do return _spelled(rune(first), buf)
	if _invisible(r) do return _spelled(r, buf)
	cells := _cells(cluster)
	if cells == 0 || width.width(r) == 0 do return _spelled(r, buf)
	return {string(cluster), cells, false}
}

Class :: enum {
	Blank,
	Newline,
	Word,
	Punctuation,
}

// class sorts clusters the way word motions see them.
class :: proc(cluster: []u8) -> Class {
	switch cluster[0] {
	case '\n':
		return .Newline
	case ' ', '\t', '\r':
		return .Blank
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
		return .Word
	case 0 ..< utf8.RUNE_SELF:
		return .Punctuation
	}
	r, _ := utf8.decode_rune(cluster)
	return .Word if unicode.is_letter(r) || unicode.is_number(r) else .Punctuation
}

@(private)
_plain :: proc(b: u8) -> bool {
	return b >= ' ' && b < 0x7f
}

// _invisible names what a terminal obeys or hides instead of drawing: C1
// controls, bidi controls and the format characters around them.
@(private)
_invisible :: proc(r: rune) -> bool {
	switch r {
	case 0x80 ..= 0x9f, 0x061c, 0x200b ..= 0x200f, 0x2028 ..= 0x202e, 0x2060 ..= 0x206f, 0xfeff, 0xfff9 ..= 0xfffb:
		return true
	}
	return false
}

@(private)
_spelled :: proc(r: rune, buf: ^[SHAPE_BUFFER]u8) -> Shape {
	s := fmt.bprintf(buf[:], "<%02x>", u32(r))
	return {s, len(s), true}
}

// _cells adds up the terminal's own clusters, the way term lays them out.
@(private)
_cells :: proc(cluster: []u8) -> (cells: int) {
	runes: [32]rune
	held := 0
	for r in string(cluster) {
		if held == len(runes) || held > 0 && !width.should_extend(runes[:held], r) {
			cells += width.cluster_width(runes[:held])
			held = 0
		}
		runes[held] = r
		held += 1
	}
	return cells + width.cluster_width(runes[:held])
}
