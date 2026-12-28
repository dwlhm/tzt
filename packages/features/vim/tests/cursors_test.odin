package vim_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:testkit"

N :: "\x0e"

@(test)
several_cursors_change_the_text_in_one_step :: proc(t: ^testing.T) {
	check_edits(t, {
		{"foo a foo b foo\n", N + N + N + "cbar\e", "bar a bar b bar\n", 14},
		{"foo a foo b foo\n", N + N + "cbar\e", "bar a bar b foo\n", 8},
		{"foo a foo\n", N + N + "d\e", " a \n", 2},
		{"foo a foo\n", N + N + "ix\e", "xfoo a xfoo\n", 7},
		{"foo a foo\n", N + N + "Ix\e", "xfoo a xfoo\n", 7},
		{"foo a foo\n", N + N + "ax\e", "foox a foox\n", 10},
		{"foo a foo\n", N + N + "Ax\e", "foox a foox\n", 10},
		{"foo a foo\n", N + N + "sx\e", "x a x\n", 4},
		// Whole words, from a word; anything, from a selection. Case counts.
		{"foo food Foo foo\n", N + N + "cx\e", "x food Foo x\n", 11},
		{"foo food\n", "viw" + N + N + "cx\e", "x xd\n", 2},
		// The search goes on at the start.
		{"foo a foo\n", "$" + N + N + "cx\e", "x a x\n", 0},
		{"漢 a 漢 b\n", N + N + "c字字\e", "字字 a 字字 b\n", 12},
		// q takes the next one instead, Q one less.
		{"foo 1 foo 2 foo\n", N + N + "qcx\e", "x 1 foo 2 x\n", 10},
		{"foo 1 foo 2 foo\n", N + N + N + "Qcx\e", "x 1 x 2 foo\n", 4},
		{"foo 1 foo\n", N + "Qx\e", "fo 1 foo\n", 2},
		// Lines of a selection and of a block, each with a cursor.
		{"  a\n\n  b\nc\n", "Vjj" + N + "I- \e", "  - a\n\n  - b\nc\n", 10},
		{"  a\n  b\nc\n", "Vj" + N + "A;\e", "  a;\n  b;\nc\n", 8},
		{"abc\nd\nabc\n", "l\x16jj" + N + "cX\e", "aXc\nd\naXc\n", 7},
		// Selections go along with motions, and come together.
		{"foo(1) foo(2)\n", N + N + "f)d\e", " \n", 0},
		{"foo a foo b\n", N + N + "ecx\e", "x x\n", 2},
		{"foo foo x\n", N + N + "$cy\e", "y\n", 0},
		// Without a selection: v.
		{"foo a foo b\n", N + N + "vx\e", "fo a fo b\n", 7},
		{"foo a foo b\n", N + N + "vD\e", "fo\n", 1},
		{"foo a;\nfoo b;\n", N + N + "vA!\e", "foo a;!\nfoo b;!\n", 14},
		{"foo a;\nfoo b;\n", N + N + "vwcwx\e", "foo x;\nfoo x;\n", 11},
		{"foo a;\nfoo b;\n", N + N + "vdt;\e", "fo;\nfo;\n", 6},
		{"f(a) f(b)\n", N + N + "vlci(x\e", "f(x) f(x)\n", 7},
		{"foo\nx\nfoo\ny\n", N + N + "vdd\e", "x\ny\n", 2},
		{"foo\nx\nfoo\ny\n", N + N + "vccz\e", "z\nx\nz\ny\n", 4},
		{"foo foo\nx\n", N + N + "vdd\e", "x\n", 0},
		// What is typed is worked out at each place.
		{"\tfoo\n  foo\n", "w" + N + N + "a\rx\e", "\tfoo\n\tx\n  foo\n  x\n", 16},
		{"foo a foo\n", N + N + "a(1)\e", "foo(1) a foo(1)\n", 14},
		{"foo a foob\nfoo\n", N + N + "a(\e", "foo() a foob\nfoo()\n", 16},
		{"foo a foo\n", N + N + "a\x7f\x7f\x7f\x7f\e", " a\n", 1},
		{"foo a foo\n", N + N + "a\x17z\e", "z a z\n", 4},
		{"foo a foo\n", N + N + "a\e[200~p\rq\e[201~\e", "foop\nq a foop\nq\n", 14},
		{"ab ab\n", N + N + "cx\e", "x x\n", 2},
		{"abab\n", "vl" + N + "cx\e", "x\n", 0}, // nothing is left between them: they are one
	})
}

@(test)
several_cursors_and_the_rest :: proc(t: ^testing.T) {
	for c in ([][3]string{
		// The register has a line of each; one cursor pastes them.
		{"foo a foo\n", N + N + "y\ep","foo a ffoo\nfoooo\n"},
		{"foo\nx\nfoo\n", N + N + "vyy\eGp", "foo\nx\nfoo\nfoo\nfoo\n"},
		// Esc from anywhere leaves one.
		{"foo a foo\n", N + N + "\ex", "foo a fo\n"},
		{"foo a foo\n", N + N + "v\ex", "foo a fo\n"},
		{"foo a foo\n", N + N + "ix\eix\e", "xfoo a xxfoo\n"},
		// . does it again, from the word it is on.
		{"foo foo\nbar bar\n", N + N + "cx\ejb.", "x x\nx x\n"},
		{"a b a b\n", "qq" + N + N + "cx\eq0w@q", "x x x x\n"},
		// Undo is one step for all, moves in between begin a new one.
		{"foo a foo\n", N + N + "ix\x1b[Cy\eu", "xfoo a xfoo\n"},
		// Insert of one goes on as ever.
		{"foo\n", N + "cbar\e", "bar\n"},
		{"foo\n", "yl" + N + "p", "f\n"},
		{"foo a foo\n", N + N + "vXbiX\e", "Xfo a Xfo\n"},
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, c[0])
		testkit.press(&k, c[1])
		testing.expectf(t, testkit.text(&k) == c[2], "%q + %q: %q, not %q", c[0], c[1], testkit.text(&k), c[2])
	}
}

@(test)
what_is_for_one_cursor_says_so :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for keys in ([]string{"p", "J", "~", "gc", ">", "rx", "S", "@a", "vp", "v.", "vo", "v>", "vdq"}) {
		testkit.put(&k, "foo a foo\n")
		testkit.press(&k, N + N)
		testkit.press(&k, keys)
		if keys != "vdq" do testing.expectf(t, k.e.message.error, "%q says nothing", keys)
		testing.expectf(t, testkit.text(&k) == "foo a foo\n", "%q changes the text to %q", keys, testkit.text(&k))
		testing.expectf(t, len(layer(k.e.current, "cursors")) > 0, "%q leaves one cursor", keys)
		testkit.press(&k, "\e\e")
	}
	// Completion, too, and it does not pop up.
	testkit.put(&k, "foo a foo\n")
	testkit.press(&k, N + N + "afo")
	testing.expect(t, !k.e.popup.active)
	testkit.press(&k, N)
	testing.expect(t, k.e.message.error && !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "foofo a foofo\n")
	testkit.press(&k, "\e")

	for c in ([][2]string{
		{"  \n", N}, {"", N}, {"one\n", N + N}, {"foo food\n", N + N}, {"\n\n", "Vj" + N}, {"\n", "v" + N},
	}) {
		testkit.put(&k, c[0])
		k.e.message.error = false
		testkit.press(&k, c[1])
		testing.expectf(t, k.e.message.error, "%q on %q says nothing", c[1], c[0])
		testkit.press(&k, "\e\e")
	}
}

@(test)
every_cursor_is_shown :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "foo a\nfoo\nfoo\n")
	testkit.press(&k, N + N)
	d := k.e.current
	theme := k.e.theme
	spans := layer(d, "cursors")
	testing.expect_value(t, len(spans), 2)
	testing.expect_value(t, spans[0], editor.Span{0, 2, theme.selection})
	testing.expect_value(t, spans[1], editor.Span{2, 3, theme.cursor})
	testing.expect_value(t, k.e.message.text, "2 cursors")
	testkit.press(&k, N + "A")
	spans = layer(d, "cursors")
	testing.expect_value(t, len(spans), 2)
	testing.expect_value(t, spans[0], editor.Span{3, 4, theme.cursor})
	testing.expect_value(t, spans[1], editor.Span{9, 9, theme.cursor})
	// Behind the end of a line it is a cell of its own.
	testkit.row(&k, 1)
	cell := k.e.display.next[1 * k.e.display.columns + 7]
	testing.expect_value(t, cell.style.bg, theme.cursor.bg)
	testkit.press(&k, "\e")
	testing.expect_value(t, len(layer(d, "cursors")), 0)
}

// They end when the text is changed by something else, or left.
@(test)
other_changes_leave_one_cursor :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := k.e.current
	testkit.put(&k, "foo foo foo\n")
	testkit.press(&k, N + N + "i")
	editor.insert(&k.e, 0, 0, "new ")
	testkit.press(&k, "x\e")
	testing.expect_value(t, strings.count(testkit.text(&k), "x"), 1)

	testkit.put(&k, "foo foo foo\n")
	testkit.press(&k, N + N + "v")
	other := editor.new_scratch(&k.e, "", {}, nil, transmute([]u8)string("one two three\n"))
	testkit.press(&k, "x")
	testing.expect_value(t, k.e.current, other)
	testing.expect_value(t, testkit.text(&k), "ne two three\n")
	editor.show(&k.e, d)
	testkit.press(&k, "x")
	testing.expect_value(t, len(testkit.text(&k)), len("foo foo foo\n") - 1)

	testkit.press(&k, "gg" + N + ":")
	testkit.press(&k, "\e")
	testing.expect_value(t, k.e.mode, "NORMAL")
}

@(test)
two_hundred_cursors_type_within_a_frame :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 20_000 do fmt.sbprintf(&b, "word %d and some more text in this line\n", i)
	testkit.put(&k, strings.to_string(b))
	for _ in 0 ..< 200 do testkit.press(&k, N)
	testing.expect_value(t, k.e.message.text, "200 cursors")
	testkit.press(&k, N)
	testing.expect_value(t, k.e.message.text, "At most 200 cursors")
	testkit.press(&k, "c")
	KEYS :: 20
	began := time.tick_now()
	for _ in 0 ..< KEYS do testkit.send(&k, "x")
	each := time.tick_since(began) / KEYS
	fmt.printfln("200 cursors: %v for a key", each)
	testing.expectf(t, each < 100 * time.Millisecond, "%v for a key", each) // a debug build with checks
	testkit.press(&k, "\e")
	testing.expect_value(t, strings.count(testkit.text(&k), strings.repeat("x", KEYS, context.temp_allocator)), 200)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), strings.to_string(b))

	// Another match further away than one key press looks.
	testkit.put(&k, strings.concatenate({"needle\n", strings.repeat("hay\n", 1 << 19, context.temp_allocator), "needle\n"}, context.temp_allocator))
	testkit.press(&k, N + N)
	testing.expect_value(t, k.e.message.text, "No other match in the next 1024 KiB")
}
