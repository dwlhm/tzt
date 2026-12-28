package vim_tests

import "core:strings"
import "core:testing"
import "tzt:testkit"

// Text and cursor are what vim-surround does with the same keys, as its
// documentation and source say; an empty pair can be deleted here, too.
@(test)
surrounding_is_one_step :: proc(t: ^testing.T) {
	check_edits(t, {
		// ys, with every kind of target.
		{"one two\n", "ysiw)", "(one) two\n", 0},
		{"one two\n", "wysiw(", "one ( two )\n", 4},
		{"one two\n", "ysiwb", "(one) two\n", 0},
		{"one two\n", "ysiwB", "{one} two\n", 0},
		{"one two\n", "ysiw{", "{ one } two\n", 0},
		{"one two\n", "ysiw]", "[one] two\n", 0},
		{"one two\n", "ysiwr", "[one] two\n", 0},
		{"one two\n", "ysiw[", "[ one ] two\n", 0},
		{"one two\n", "ysiwa", "<one> two\n", 0},
		{"one two\n", "ysiw\"", "\"one\" two\n", 0},
		{"one two\n", "ysiw*", "*one* two\n", 0},
		{"one two\n", "ysw)", "(one) two\n", 0},
		{"one two\n", "ys$'", "'one two'\n", 0},
		{"one two\n", "wysb`", "`one` two\n", 0},
		{"f(a, b)\n", "f,ysi(]", "f([a, b])\n", 2},
		{"漢字 x\n", "ysiw)", "(漢字) x\n", 0},
		{"  one two  \n", "yss)", "  (one two)  \n", 2},
		{"  one\n  two\n", "2yss}", "  {one\n  two}\n", 2},
		{"  a\n  b\n\nc\n", "ysip{", "  {\n  a\n  b\n  }\n\nc\n", 2},
		{"a", "yss)", "(a)", 0},
		// Counts, before the operator and before the target.
		{"a b c d\n", "ys2w)", "(a b) c d\n", 0},
		{"a b c d\n", "2ysw)", "(a b) c d\n", 0},
		{"((a))\n", "lld2s)", "(a)\n", 0},
		{"((a))\n", "ll2ds)", "(a)\n", 0},
		{"((a))\n", "llds2)", "(a)\n", 0},
		{"[(a)]\n", "llcs2])", "[(a)]\n", 2},
		{"{(a [b])}\n", "4lc2s})", "{(a [b])}\n", 4},
		// Tags, ended by > or Enter.
		{"one two\n", "ysiwtdiv>", "<div>one</div> two\n", 0},
		{"one two\n", "ysiw<a href=\"x\"\r", "<a href=\"x\">one</a> two\n", 0},
		{"one\n", "ysiwtbx\x7f>", "<b>one</b>\n", 0},
		{"one\n", "yssttable\e", "one\n", 0},
		// ds. An opening bracket takes the blanks inside as well.
		{"f( a )\n", "4lds)", "f a \n", 1},
		{"f( a )\n", "4lds(", "fa\n", 1},
		{"f(a)\n", "ds)", "f(a)\n", 0},
		{"f(a)\n", "lds)", "fa\n", 1},
		{"f(a)\n", "$dsb", "fa\n", 1},
		{"f()\n", "lds)", "f\n", 0},
		{"x[a{b}]\n", "4ldsB", "x[ab]\n", 3},
		{"x[a{b}]\n", "4ldsr", "xa{b}\n", 1},
		{"a <b> c\n", "3ldsa", "a b c\n", 2},
		{"x = \"hi\"\n", "ds\"", "x = hi\n", 4},
		{"'a \\' b'\n", "wds'", "a \\' b\n", 0},
		{"see *this*\n", "wwds*", "see this\n", 4},
		{"{\n\ta\n}\n", "jds}", "\n\ta\n\n", 0},
		{"<p><b>x</b></p>\n", "fxdst", "<p>x</p>\n", 3},
		{"<p><b>x</b></p>\n", "fxd2st", "<b>x</b>\n", 0},
		{"one\n", "dsw", "one\n", 0},
		// cs.
		{"f(a)\n", "llcs)]", "f[a]\n", 1},
		{"f(a)\n", "llcsb{", "f{ a }\n", 1},
		{"f( a )\n", "lllcs()", "f(a)\n", 1},
		{"\"a\"\n", "lcs\"'", "'a'\n", 0},
		{"\"a\"\n", "lcs\"tb>", "<b>a</b>\n", 0},
		{"one two\n", "wcsw)", "one (two)\n", 4},
		{"<b id=1>x</b>\n", "fxcst)", "(x)\n", 0},
		{"<b id=1>x</b>\n", "fxcstti\r", "<i id=1>x</i>\n", 0},
		{"<b id=1>x</b>\n", "fxcst<i>","<i>x</i>\n", 0},
		// Selections.
		{"one two\n", "veS)", "(one) two\n", 0},
		{"one two\n", "v$S\"", "\"one two\"\n", 0},
		{"  a\n  b\n", "VjS}", "  {\n  a\n  b\n  }\n", 2},
		{"  a\n  b", "jVSti>", "  a\n  <i>\n  b\n  </i>", 6},
		{"abcd\nx\nefgh\n", "l\x16jjlS)", "a(bc)d\nx\ne(fg)h\n", 1},
		{"one\n", "vS)", "(o)ne\n", 0},
		// Keys that name nothing, and givers up.
		{"f(a)\n", "llds}", "f(a)\n", 2},
		{"one\n", "ysiwq", "one\n", 0},
		{"one\n", "ysiw\e", "one\n", 0},
		{"one two\n", ">sw", "one two\n", 4},
		{"", "yss)", "()", 0},
	})
}

@(test)
surrounding_repeats :: proc(t: ^testing.T) {
	cases := [][3]string {
		{"a b\n", "ysiw)W.", "(a) (b)\n"},
		{"a b\n", "ysiwti class=x>$.", "<i class=x>a</i> <i class=x>b</i>\n"},
		{"\"a\" \"b\"\n", "cs\"'f\".", "'a' 'b'\n"},
		{"((a))\n", "llds).", "a\n"},
		{"ab cd\n", "vlS]W.", "[ab] [cd]\n"},
		{"a b c\n", "qqysiw)Wq@q@q", "(a) (b) (c)\n"},
	}
	for c in cases {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, c[0])
		testkit.press(&k, c[1])
		testing.expectf(t, testkit.text(&k) == c[2], "%q + %q: %q, not %q", c[0], c[1], testkit.text(&k), c[2])
	}
}

@(test)
what_cannot_be_surrounded_says_so :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for keys in ([]string{"ds)", "cs)]", "dst", "ds\"", "ds*", "cst)", "ysiwq", "ds9)", "ysiwt \r", "ysiwt1>"}) {
		testkit.put(&k, "one two\n")
		testkit.press(&k, keys)
		testing.expectf(t, k.e.message.error, "%q says nothing", keys)
		testing.expect_value(t, testkit.text(&k), "one two\n")
		testing.expect_value(t, k.e.mode, "NORMAL")
	}
	// The tag typed so far is shown.
	testkit.press(&k, "ysiwtdiv")
	testing.expect_value(t, k.e.message.text, "<div")
	testkit.press(&k, "\e")

	// A pair further away than one motion looks, and a file of one long line.
	far := strings.repeat("x", 1 << 21, context.temp_allocator)
	testkit.put(&k, strings.concatenate({"(", far, ")"}, context.temp_allocator))
	testkit.press(&k, "$hds)")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, len(testkit.text(&k)), 1 << 21 + 2)
}
