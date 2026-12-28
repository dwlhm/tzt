package vim_tests

import "core:strings"
import "core:testing"
import "tzt:testkit"

@(test)
pairs_close_themselves :: proc(t: ^testing.T) {
	check_edits(t, {
		{"\n", "i(\e", "()\n", 0},
		{"\n", "i(a)b\e", "(a)b\n", 3}, // the closer is stepped over
		{"\n", "i([{x\e", "([{x}])\n", 3},
		{"\n", "i\"a\"\e", "\"a\"\n", 2},
		{"\n", "i'\x7f\e", "\n", 0},
		{"\n", "i(\x7f\e", "\n", 0},
		{"\n", "i(a\x7f\x7f\e", "\n", 0},
		{"()\n", "ax\e", "(x)\n", 1},
		{"(a)\n", "a\x7f\e", "a)\n", 0}, // not an empty pair
		{"", "i(\e", "()", 0},
		// Only where something can end.
		{"abc\n", "i(\e", "(abc\n", 0},
		{"abc\n", "A(\e", "abc()\n", 3},
		{"a b\n", "a(\e", "a() b\n", 1},
		{"漢\n", "i(\e", "(漢\n", 0},
		// Quotes: not behind a word, a quote or a backslash, nor to end a string.
		{"\n", "idon't\e", "don't\n", 4},
		{"é\n", "a'\e", "é'\n", 2},
		{"\\\n", "a\"\e", "\\\"\n", 1},
		{"\n", "i\"\"\"\e", "\"\"\"\n", 2},
		{"\"ab\n", "A \"\e", "\"ab \"\n", 4},
		{"\"a\" \n", "A\"\e", "\"a\" \"\"\n", 4},
		// Enter opens a block.
		{"\n", "if {\rx\e", "f {\n\tx\n}\n", 5},
		{"  f\n", "A {\rx\e", "  f {\n    x\n  }\n", 10},
		{"\n", "i[\r1,\e", "[\n\t1,\n]\n", 4},
		{"\n", "i\"\r\e", "\"\n\"\n", 2},
		{"\t}\n", "i}\e", "}\t}\n", 0},
		{"}\n", "i}x\e", "}x\n", 1},
		// Other ways of typing.
		{"\n", "i(\x17\e", ")\n", 0},
		{"a\nb\n", "\x16jI(\e", "(a\n(b\n", 0},
		{"abc\n", "cw(\e", "()\n", 0},
	})
}

// A paste is what it is, byte for byte.
@(test)
a_paste_has_no_pairs :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	PASTED :: "f(\"x\") {\n\t['a', (b)]\n}\n))\t}"
	testkit.put(&k, "\n")
	testkit.press(&k, "i\e[200~" + PASTED + "\e[201~\e")
	testing.expect_value(t, testkit.text(&k), PASTED + "\n")
	testkit.put(&k, "\n")
	testkit.press(&k, "i(\e[200~)\e[201~\e")
	testing.expect_value(t, testkit.text(&k), "())\n")
}

// What . and macros type is what was typed, wherever they do it.
@(test)
pairs_repeat_as_they_were :: proc(t: ^testing.T) {
	for c in ([][3]string{
		{"\nx\n", "i(a)b\ej0.", "(a)b\n(a)bx\n"},
		{"\nx\n", "i(a\ej0.", "(a)\n(a)x\n"},
		{"x\n\n", "i(\ejS\e.", "(x\n\n"},
		{"x\n\n", "i(\ej.", "(x\n(\n"},
		{"\n\n", "i{\ry\eG.", "{\n\ty\n}\n{\n\ty\n}\n"},
		{"\nx\n", "qqi(a)\eqj0@q", "(a)\n(a)x\n"},
		{"\nx\n", "qqi(\eqj0@q", "()\n()x\n"},
		{"\n\n", "i(\x7fz\ej.", "z\nz\n"},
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
pairs_depend_on_the_option_and_the_language :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "\n")
	testkit.press(&k, ":set auto-pair off\ri({\"\x7f)\e")
	testing.expect_value(t, testkit.text(&k), "({)\n")
	testkit.press(&k, ":set auto-pair on\rS(\e")
	testing.expect_value(t, testkit.text(&k), "()\n")

	dir := testkit.scratch(t, "vim-pair")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.rs", "\n")
	testkit.open(&k, strings.concatenate({dir, "/a.rs"}, context.temp_allocator))
	testkit.press(&k, "i&'a (\e")
	testing.expect_value(t, testkit.text(&k), "&'a ()\n")
}
