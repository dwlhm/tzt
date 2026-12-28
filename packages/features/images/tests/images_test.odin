package images_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "tzt:editor"
import "tzt:features/images"
import "tzt:picture"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
reads: int

// In a test this program is not tzt, so the picture is read right here.
@(private = "file")
read_here :: proc(w: picture.Wish, data: []u8) -> (written: []u8, problem: string) {
	sync.atomic_add(&reads, 1)
	file := data
	if file == nil do file = bytes_of(w.path)
	if file == nil do return nil, strings.clone("missing")
	p, why := picture.make_picture(file, w)
	defer delete(p.pixels)
	if why != "" do return nil, strings.clone(why)
	return picture.pack(p), ""
}

@(private = "file")
bytes_of :: proc(path: string) -> []u8 {
	data, err := os.read_entire_file(path, context.temp_allocator)
	return data if err == nil else nil
}

@(private = "file")
style_at :: proc(p: ^Place, row, column: int) -> editor.Style {
	editor.draw(&p.k.e)
	s := &p.k.e.display
	return s.next[row * s.columns + column].style
}

@(private = "file")
red :: proc(x, y: int) -> [4]u8 {return {255, 0, 0, 255}}
@(private = "file")
blue :: proc(x, y: int) -> [4]u8 {return {0, 0, 255, 255}}

@(private = "file")
Place :: struct {
	k:   testkit.Kit,
	dir: string,
}

@(private = "file")
begin :: proc(t: ^testing.T, p: ^Place, name, text: string) {
	images.reader = read_here
	reads = 0
	p.dir = testkit.scratch(t, name)
	testkit.write(t, p.dir, "red.png", string(testkit.png(40, 40, red)))
	testkit.write(t, p.dir, "a (b) 100%.png", string(testkit.png(40, 40, red)))
	testkit.write(t, p.dir, "notes.md", text)
	testkit.start(&p.k, 30, 60)
	open(p, "notes.md")
}

@(private = "file")
open :: proc(p: ^Place, name: string) {
	testkit.open(&p.k, fmt.tprintf("%s/%s", p.dir, name))
	settle(p)
}

// settle draws, which asks for pictures, until all are there.
@(private = "file")
settle :: proc(p: ^Place) {
	for _ in 0 ..< 40 {
		editor.draw(&p.k.e)
		if p.k.e.jobs.running == 0 do return
		testkit.press(&p.k, "")
	}
	panic("pictures never settle")
}

@(private = "file")
end :: proc(p: ^Place) {
	testkit.stop(&p.k)
	testkit.discard(p.dir)
}

@(private = "file")
shown :: proc(p: ^Place) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< p.k.e.display.rows - 2 do fmt.sbprintf(&b, "%s\n", testkit.row(&p.k, i))
	return strings.to_string(b)
}

@(test)
a_picture_stands_in_the_text :: proc(t: ^testing.T) {
	p: Place
	text := "top\n\n![a red one](red.png)\n\nbelow\n"
	begin(t, &p, "images-text", text)
	defer end(&p)
	got := shown(&p)
	testing.expectf(t, strings.contains(got, "▣ a red one\n"), "%s", got)
	testing.expect(t, !strings.contains(got, "red.png"))
	// 4 by 2 cells of one colour, which are blanks.
	testing.expect_value(t, style_at(&p, 2, 4).bg, editor.Color(196 + 1))
	testing.expect_value(t, reads, 1)

	testkit.send(&p.k, "jj")
	testing.expect(t, !strings.contains(shown(&p), "red.png"), "going there opens it")
	testkit.send(&p.k, "i")
	got = shown(&p)
	testing.expectf(t, strings.contains(got, "![a red one](red.png)"), "the line that is typed in is the text: %s", got)
	testkit.send(&p.k, "\x1bG")
	settle(&p)
	testing.expect(t, !strings.contains(shown(&p), "red.png"))
	testing.expect_value(t, testkit.text(&p.k), text)
	testing.expect_value(t, reads, 1)
}

@(test)
every_picture_that_is_not_shown_says_why :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-why", "top\n![a](https://x.y/z.png)\n![b](//x.y/z.png)\n![c](no.png)\n![d](a.svg)\n![e](bad.png)\n![f](picture:9)\n![g]()\n")
	defer end(&p)
	testkit.write(t, p.dir, "bad.png", "hello")
	testkit.press(&p.k, ":e\r")
	settle(&p)
	got := shown(&p)
	for want in ([]string{
		"▣ a · not downloaded", "▣ b · not downloaded", "▣ c · missing", "▣ d · neither PNG nor JPEG",
		"▣ e · neither PNG nor JPEG", "▣ f · not kept any more", "▣ g · no address",
	}) {
		testing.expectf(t, strings.contains(got, want), "%q is not in\n%s", want, got)
	}
}

@(test)
names_can_hold_anything :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-names", "top\n\n![one](a%20(b)%20100%.png)\n\n![two](<a (b) 100%.png>)\n\n![three](red.png \"title\")\n")
	defer end(&p)
	got := shown(&p)
	for want in ([]string{"\n    ▣ one\n", "\n    ▣ two\n", "\n    ▣ three\n"}) do testing.expectf(t, strings.contains(got, want), "%q is not in\n%s", want, got)
	testing.expect_value(t, reads, 2) // one and two are the same file
}

@(test)
a_file_that_is_a_picture :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-alone", "x")
	defer end(&p)
	open(&p, "a (b) 100%.png")
	got := shown(&p)
	testing.expectf(t, strings.contains(got, "a (b) 100%.png · 40 × 40"), "%s", got)
	testing.expect_value(t, style_at(&p, 0, 4).bg, editor.Color(196 + 1))
	before := string(testkit.png(40, 40, red))
	testkit.press(&p.k, "ohello\x1b:w!\r")
	testing.expect_value(t, string(bytes_of(p.k.e.current.path)), before)

	// Reading it again shows what it is by now.
	testkit.write(t, p.dir, "a (b) 100%.png", string(testkit.png(40, 20, blue)))
	testkit.press(&p.k, ":e!\r")
	settle(&p)
	testing.expect(t, strings.contains(shown(&p), "40 × 20"))
	testing.expect_value(t, style_at(&p, 0, 4).bg, editor.Color(21 + 1))
}

@(test)
pixels_go_to_a_terminal_that_shows_them :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-pixels", "top\n\n![one](red.png)\n\nend\n")
	defer end(&p)
	e := &p.k.e
	testing.expect(t, e.graphics.wanted && len(e.graphics.queue) == 0)
	editor.set_graphics(e, true)
	settle(&p)
	testing.expect_value(t, len(e.graphics.queue), 1)
	u := e.graphics.queue[0]
	testing.expect_value(t, [4]int{u.columns, u.rows, u.width, u.height}, [4]int{4, 2, 40, 40})
	testing.expect_value(t, style_at(&p, 2, 4).fg, editor.Color(u.id) + 1)
	testing.expect(t, strings.contains(shown(&p), "\U0010eeee"))

	// Selecting it must not change which picture it is.
	testkit.send(&p.k, "ggVG")
	testing.expect_value(t, style_at(&p, 2, 4), editor.Style{fg = editor.Color(u.id) + 1, bg = e.theme.selection.bg})
}

@(test)
there_is_an_end_to_pictures :: proc(t: ^testing.T) {
	MANY :: 70
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "top\n\n")
	for i in 0 ..< MANY do fmt.sbprintf(&b, "![p%d](p%d.png)\n", i, i)
	strings.write_string(&b, "\nend\n")
	p: Place
	begin(t, &p, "images-many", "x\n")
	defer end(&p)
	for i in 0 ..< MANY do testkit.write(t, p.dir, fmt.tprintf("p%d.png", i), string(testkit.png(2, 2, red)))
	editor.set_graphics(&p.k.e, true)
	testkit.write(t, p.dir, "many.md", strings.to_string(b))
	open(&p, "many.md")
	testing.expect_value(t, reads, 64)
	testkit.send(&p.k, "G")
	settle(&p)
	got := shown(&p)
	testing.expectf(t, strings.contains(got, "▣ p69 · too many pictures at once"), "%s", got)

	// Another document gets room once this one is closed.
	testkit.press(&p.k, ":bd\r")
	testkit.write(t, p.dir, "after.md", "top\n\n![one](red.png)\n")
	open(&p, "after.md")
	got = shown(&p)
	testing.expectf(t, strings.contains(got, "\U0010eeee"), "%s", got)
	forgotten := 0
	for u in p.k.e.graphics.queue do if len(u.pixels) == 0 do forgotten += 1
	testing.expect_value(t, forgotten, 1)
}

// An agent names a file, makes it, and makes it again.
@(test)
a_file_made_later_is_found :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-later", "top\n\n![one](new.png)\n\nend\n")
	defer end(&p)
	testing.expect(t, strings.contains(shown(&p), "▣ one · missing"))
	shades := [2]editor.Color{196 + 1, 21 + 1}
	for color, i in ([]proc(x, y: int) -> [4]u8{red, blue}) {
		testkit.write(t, p.dir, "new.png", string(testkit.png(40, 40, color)))
		testkit.send(&p.k, "Go\x1b[200~\n![again](new.png)\n\nend\x1b[201~\x1bgg")
		settle(&p)
		testing.expect_value(t, style_at(&p, 2, 4).bg, shades[i])
	}
	testing.expectf(t, reads < 10, "it was read %d times", reads)
}

// What an address was while it was typed does not count.
@(test)
typing_an_address_uses_nothing_up :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-typing", "top\n\n![one](x.png)\n\nend\n")
	defer end(&p)
	for i in 0 ..< 80 {
		testkit.send(&p.k, fmt.tprintf("3GS\x1b[200~![one](x%d.png)\x1b[201~\x1b", i))
		settle(&p)
	}
	testkit.send(&p.k, "3GS\x1b[200~![one](red.png)\x1b[201~\x1bgg")
	settle(&p)
	got := shown(&p)
	testing.expectf(t, strings.contains(got, "▣ one\n"), "%s", got)
	testing.expect(t, len(p.k.features.images.shown) <= 64)
}

@(test)
a_narrow_pane_is_enough :: proc(t: ^testing.T) {
	p: Place
	begin(t, &p, "images-narrow", "top\n\n![one](red.png)\n\n```mermaid\ngraph TD\nA-->B\n```\n")
	defer end(&p)
	for columns in 1 ..= 12 do for rows in 2 ..= 6 {
		editor.set_size(&p.k.e, rows, columns)
		settle(&p)
	}
	testing.expect_value(t, rope.length(p.k.e.current.text) > 0, true)
}
