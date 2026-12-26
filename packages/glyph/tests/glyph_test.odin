package glyph_tests

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "tzt:glyph"
import "tzt:rope"

@(private = "file")
OFFICIAL :: #config(GRAPHEME_TEST, "")

// Unicode's own cases, with text around them, forwards and backwards.
@(test)
boundaries_match_unicode :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	pool: rope.Pool
	rope.pool_init(&pool)
	data, err := os.read_entire_file(OFFICIAL, context.allocator)
	testing.expect(t, err == nil, "GraphemeBreakTest.txt not found")
	cases := 0
	source := string(data)
	for line in strings.split_lines_iterator(&source) {
		fields := strings.fields(strings.split(line, "#")[0])
		if len(fields) == 0 || strings.contains(line, "000A") do continue
		cases += 1
		b := strings.builder_make()
		strings.write_string(&b, "ab\n")
		want: [dynamic]int
		for f in fields[:len(fields) - 1] {
			if f == "÷" {
				append(&want, strings.builder_len(b))
			} else if code, ok := strconv.parse_uint(f, 16); ok {
				strings.write_rune(&b, rune(code))
			}
		}
		append(&want, strings.builder_len(b))
		text := rope.from_bytes(&pool, b.buf[:])
		for start, i in want[:len(want) - 1] {
			testing.expectf(t, glyph.next(text, start) == want[i + 1], "next: %s", line)
			testing.expectf(t, glyph.prev(text, want[i + 1]) == start, "prev: %s", line)
		}
	}
	testing.expect(t, cases > 500)
}

@(test)
shapes_never_control_the_terminal :: proc(t: ^testing.T) {
	buf: [glyph.SHAPE_BUFFER]u8
	for r in rune(0) ..= 0x2fff {
		bytes, n := utf8.encode_rune(r)
		shape := glyph.shape(bytes[:n], 0, &buf)
		testing.expectf(t, shape.cells > 0, "U+%04X takes no cell", r)
		for c in shape.text do testing.expectf(t, c >= ' ' && (c < 0x7f || c > 0x9f), "U+%04X shows a control", r)
	}
	expect_shape :: proc(t: ^testing.T, cluster, text: string, cells: int, loc := #caller_location) {
		buf: [glyph.SHAPE_BUFFER]u8
		s := glyph.shape(transmute([]u8)cluster, 0, &buf)
		testing.expect_value(t, s.text, text, loc)
		testing.expect_value(t, s.cells, cells, loc)
	}
	expect_shape(t, "漢", "漢", 2)
	expect_shape(t, "👨‍👩‍👧", "👨‍👩‍👧", 2)
	expect_shape(t, "é", "é", 1)
	expect_shape(t, "\xff", "<ff>", 4)
	expect_shape(t, "\u202e", "<202e>", 6)
	expect_shape(t, "\x1b", "^[", 2)
}
