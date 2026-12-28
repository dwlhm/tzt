package picture_tests

import "core:hash"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "term:vt/unicode_width"
import "tzt:editor"
import "tzt:picture"
import "tzt:testkit"

@(private = "file")
quarters :: proc(x, y: int) -> [4]u8 {
	if x < 20 do return {255, 0, 0, 255} if y < 20 else {0, 0, 255, 255}
	return {0, 255, 0, 255} if y < 20 else {9, 9, 9, 0}
}

@(private = "file")
WISH :: picture.Wish{columns = 10, rows = 10, cell = {10, 20}, halves = true}

@(test)
a_picture_becomes_half_blocks :: proc(t: ^testing.T) {
	p, problem := picture.make_picture(testkit.png(40, 40, quarters), WISH)
	defer delete(p.pixels)
	testing.expect_value(t, problem, "")
	testing.expect_value(t, p.size, [2]int{40, 40})
	testing.expect_value(t, [4]int{p.columns, p.rows, p.width, p.height}, [4]int{4, 2, 4, 4})
	testing.expect_value(t, picture.half(p, 0, 0), picture.Half{196, 196})
	testing.expect_value(t, picture.half(p, 0, 3), picture.Half{46, 46})
	testing.expect_value(t, picture.half(p, 1, 0), picture.Half{21, 21})
	testing.expect_value(t, picture.half(p, 1, 3), picture.Half{-1, -1}) // not solid

	written := picture.pack(p)
	defer delete(written)
	again, ok := picture.parse(written, WISH)
	testing.expect(t, ok && again.size == p.size && slice.equal(again.pixels, p.pixels))
	for size in 0 ..< len(written) {
		_, ok = picture.parse(written[:size], WISH)
		testing.expect(t, !ok)
	}
	small := WISH
	small.columns = 3
	_, ok = picture.parse(written, small)
	testing.expect(t, !ok, "it does not fit")
}

@(test)
its_shape_stays :: proc(t: ^testing.T) {
	plain :: proc(x, y: int) -> [4]u8 {return {100, 100, 100, 255}}
	for c in ([][4]int{
		{400, 100, 10, 2}, // wide: 100 by 25 pixels
		{100, 400, 5, 10}, // high: 50 by 200
		{5, 5, 1, 1}, // never made larger
		{900, 1, 10, 1},
		{1, 900, 1, 10},
	}) {
		for halves in ([]bool{true, false}) {
			w := WISH
			w.halves = halves
			p, problem := picture.make_picture(testkit.png(c[0], c[1], plain), w)
			defer delete(p.pixels)
			testing.expect_value(t, problem, "")
			testing.expect_value(t, [2]int{p.columns, p.rows}, [2]int{c[2], c[3]})
			testing.expect_value(t, len(p.pixels), p.width * p.height * 4)
		}
	}
}

@(test)
what_is_no_picture_says_so :: proc(t: ^testing.T) {
	good := testkit.png(4, 4, quarters)
	huge := slice.clone(good, context.temp_allocator)
	huge[17], huge[21] = 0xff, 0xff // width and height; their checksum is wrong as well
	for data in ([][]u8{{}, transmute([]u8)string("hello"), good[:8], good[:30], good[:len(good) / 2], huge}) {
		_, problem := picture.make_picture(data, WISH)
		testing.expect(t, problem != "")
	}
}

// 40 MB behind a size of one pixel.
@(test)
a_picture_does_not_unpack_to_more_than_its_size :: proc(t: ^testing.T) {
	file := testkit.png(4000, 2500, proc(x, y: int) -> [4]u8 {return {}})
	be :: proc(to: []u8, n: u32) {
		for &b, i in to[:4] do b = u8(n >> uint(24 - 8 * i))
	}
	be(file[16:], 1)
	be(file[20:], 1)
	be(file[29:], hash.crc32(file[12:29]))
	tracker: mem.Tracking_Allocator
	// Temporary memory: when it fails so late, the decoder of Odin leaves its
	// image behind. The process that serves ends then.
	mem.tracking_allocator_init(&tracker, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	_, problem := picture.make_picture(file, WISH)
	testing.expect(t, problem != "")
	testing.expectf(t, tracker.peak_memory_allocated < 90 * 1024 * 1024, "it took %d bytes", tracker.peak_memory_allocated)
}

@(test)
every_place_in_a_picture_is_one_cell :: proc(t: ^testing.T) {
	last := picture.MAX_COLUMNS - 1
	text := picture.holders(last, picture.MAX_COLUMNS)
	defer delete(text)
	testing.expect_value(t, editor.cells_of(text), picture.MAX_COLUMNS)
	testing.expect_value(t, strings.count(text, "\U0010eeee"), picture.MAX_COLUMNS)
	seen: map[rune]bool
	defer delete(seen)
	runes := make([dynamic]rune, context.temp_allocator)
	for r in text do append(&runes, r)
	for i in 0 ..< picture.MAX_COLUMNS {
		cell := runes[3 * i:][:3]
		testing.expect_value(t, unicode_width.cluster_width(cell), 1)
		testing.expect(t, cell[1] == 0x17DD && !(cell[2] in seen))
		seen[cell[2]] = true
	}
}

@(test)
the_nearest_colour :: proc(t: ^testing.T) {
	testing.expect_value(t, picture.nearest({0, 0, 0}), 16)
	testing.expect_value(t, picture.nearest({255, 255, 255}), 231)
	testing.expect_value(t, picture.nearest({128, 128, 128}), 244)
	testing.expect_value(t, picture.nearest({95, 135, 175}), 67)
	testing.expect_value(t, picture.nearest({12, 12, 13}), 232)
}

@(test)
names_of_pictures :: proc(t: ^testing.T) {
	for name in ([]string{"a.png", "/x/B.JPG", "c.jpeg"}) do testing.expect(t, picture.is_name(name))
	for name in ([]string{"", "png", "a.svg", "a.png.txt", "a.gif"}) do testing.expect(t, !picture.is_name(name))
}
