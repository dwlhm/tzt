package vim_tests

import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
CODE :: "a :: proc() {\n\tif x {\n\t\ty()\n\t} else {\n\t\tz()\n\t}\n}\nb :: proc() {\n\tw()\n}\nend\n"

// shown returns the numbers of the lines on the screen, and how many lines
// each says are hidden below it.
@(private = "file")
shown :: proc(k: ^testkit.Kit) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 22 {
		row := strings.trim_space(testkit.row(k, i))
		if row == "" || row[0] < '0' || row[0] > '9' do break
		if i > 0 do strings.write_byte(&b, ' ')
		space := strings.index_byte(row, ' ')
		strings.write_string(&b, row[:space] if space >= 0 else row)
		if at := strings.index(row, "··· "); at >= 0 {
			count := row[at + len("··· "):]
			strings.write_byte(&b, '+')
			strings.write_string(&b, count[:strings.index_byte(count, ' ')])
		}
	}
	return strings.to_string(b)
}

@(test)
blocks_fold_and_open :: proc(t: ^testing.T) {
	Case :: struct {
		keys, shown: string,
	}
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for c in ([]Case{
		{"zc", "1+6 8 9 10 11"},
		{"za", "1+6 8 9 10 11"},
		{"zaza", "1 2 3 4 5 6 7 8 9 10 11"},
		{"zczo", "1 2 3 4 5 6 7 8 9 10 11"},
		{"jzc", "1 2+1 4 5 6 7 8 9 10 11"},
		{"jjzc", "1 2+1 4 5 6 7 8 9 10 11"}, // from inside
		{"3jzc", "1 2 3 4+2 7 8 9 10 11"}, // the else
		{"jzczc", "1+6 8 9 10 11"}, // again: the one around it
		{"jj2zc", "1+6 8 9 10 11"},
		{"6jzc", "1+6 8 9 10 11"}, // from its end
		{"jzczczo", "1 2+1 4 5 6 7 8 9 10 11"}, // what was closed inside stays so
		{"jzczczoggzczR", "1 2 3 4 5 6 7 8 9 10 11"},
		{"zM", "1+6 8+2 11"},
		{"zMzo", "1 2+1 4+2 7 8+2 11"},
		{"zMjzo", "1+6 8 9 10 11"},
		{"zMjx", "1+6 8+2 11"},
		{"zMzR", "1 2 3 4 5 6 7 8 9 10 11"},
		// Jumps, searches and edits open what they go into.
		{"zM3G", "1 2 3 4 5 6 7 8+2 11"},
		{"zM/w()\r", "1+6 8 9 10 11"},
		{"3GmaggzM'a", "1 2 3 4 5 6 7 8+2 11"},
		{"GzM$%", "1+6 8+2 11"},
		{"zMf{%", "1 2 3 4 5 6 7 8+2 11"},
		{"3GxggzMu", "1 2 3 4 5 6 7 8+2 11"},
		{"zcA\rx\e", "1 2 3 4 5 6 7 8 9 10 11 12"},
		// Lines before a fold move it, and leave it closed.
		{"jjjjjjjzcggOnew\e", "1 2 3 4 5 6 7 8 9+2 12"},
	}) {
		testkit.put(&k, CODE)
		testkit.press(&k, "zR")
		testkit.press(&k, c.keys)
		testing.expectf(t, shown(&k) == c.shown, "%q shows %q, not %q", c.keys, shown(&k), c.shown)
	}
	testkit.put(&k, CODE)
	testkit.press(&k, "zRzc")
	testing.expect(t, strings.has_suffix(testkit.row(&k, 0), "a :: proc() {  ··· 6 lines"), testkit.row(&k, 0))
	testkit.press(&k, "zRjzc")
	testing.expect(t, strings.has_suffix(testkit.row(&k, 1), "··· 1 line"), testkit.row(&k, 1))
}

// A closed fold is one line to what works on lines, as in Vim.
@(test)
a_closed_fold_is_taken_whole :: proc(t: ^testing.T) {
	FOLDED :: "a {\n\tb\n}\nc\n"
	for c in ([][3]string{
		{FOLDED, "zcdd", "c\n"},
		{FOLDED, "zcddp", "c\na {\n\tb\n}\n"},
		{FOLDED, "zcyyGp", "a {\n\tb\n}\nc\na {\n\tb\n}\n"},
		{FOLDED, "zcdj", ""},
		{FOLDED, "Gzkzcggdk", FOLDED},
		{"x\na {\n\tb\n}\nc\n", "jzckdj", "c\n"},
		{FOLDED, "zcVd", "c\n"},
		{FOLDED, "zcgcc", "// a {\n// \tb\n// }\nc\n"},
		{FOLDED, "zc>>", "\ta {\n\t\tb\n\t}\nc\n"},
		{FOLDED, "zcccX\e", "X\nc\n"},
		{FOLDED, "zcoX\e", "a {\n\tb\n}\nX\nc\n"},
		{"a {\n\tb\n}", "zcoX\e", "a {\n\tb\n}\nX\n"},
		{FOLDED, "GyyggzcP", "c\na {\n\tb\n}\nc\n"},
		{FOLDED, "Gyyggzcp", "a {\n\tb\n}\nc\nc\n"},
		{FOLDED, "zcx", " {\n\tb\n}\nc\n"},
		{FOLDED, "zcddu", FOLDED},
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
indentation_folds_where_there_are_no_braces :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "vim-fold")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.py", "def f():\n    if x:\n        y\n\n    return\n\ndef g():\n    pass\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, strings.concatenate({dir, "/a.py"}, context.temp_allocator))
	for c in ([][2]string{
		{"zc", "1+4 6 7 8"},
		{"zR3Gzc", "1 2+1 4 5 6 7 8"},
		{"zc", "1+4 6 7 8"},
		{"zR6Gzc", "1 2 3 4 5 6 7 8"},
		{"zM", "1+4 6 7+1"},
		{"ggzo", "1 2+1 4 5 6 7+1"},
	}) {
		testkit.press(&k, c[0])
		testing.expectf(t, shown(&k) == c[1], "%q shows %q, not %q", c[0], shown(&k), c[1])
	}
}

@(test)
nothing_to_fold_says_so :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for text in ([]string{"", "one\ntwo\n", "{ a }\n", "{\n", "}\n", "\"{\"\n// {\n}\n"}) do for keys in ([]string{"zc", "za", "zo", "zM"}) {
		testkit.put(&k, text)
		k.e.message.error = false
		testkit.press(&k, keys)
		testing.expectf(t, k.e.message.error, "%q on %q says nothing", keys, text)
	}
}

// Folds wait under a filter and come back with it gone.
@(test)
a_filter_goes_over_folds :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, CODE)
	testkit.press(&k, "zMgFproc\r")
	testing.expect_value(t, shown(&k), "1 8")
	testkit.press(&k, "zR")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, shown(&k), "1 8")
	testkit.press(&k, "gF\r")
	testing.expect_value(t, shown(&k), "1+6 8+2 11")
	// An edit under the filter moves the folds along.
	testkit.press(&k, "gFproc\r")
	testkit.press(&k, "ggOnew\e")
	testkit.press(&k, "gF\r")
	testing.expect_value(t, shown(&k), "1 2+6 9+2 12")
}

// Two windows on one document fold on their own.
@(test)
folds_belong_to_the_window :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, CODE)
	testkit.press(&k, "zM:vsplit\rzR")
	testing.expect_value(t, editor.hidden_owner(k.e.current.view), "")
	testkit.press(&k, "\x17h")
	testing.expect_value(t, len(editor.hidden_ranges(k.e.current)), 2)
}

@(test)
a_huge_text_folds_beside_the_keys :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	BLOCK :: "f {\n\tg {\n\t\tx\n\t}\n}\n"
	COUNT :: 200_000
	testkit.put(&k, strings.repeat(BLOCK, COUNT, context.temp_allocator))
	testkit.press(&k, "gg")

	began := time.now()
	testkit.send(&k, "zM")
	testing.expect(t, time.since(began) < 200 * time.Millisecond) // the job is elsewhere
	testing.expect(t, k.e.hold.active)
	// Esc gives it up.
	testkit.press(&k, "\e")
	testing.expect_value(t, editor.hidden_owner(k.e.current.view), "")

	testkit.press(&k, "zM")
	testing.expect_value(t, shown(&k)[:12], "1+4 6+4 11+4")
	testkit.press(&k, "G")
	d := k.e.current
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 5 * COUNT - 5)
	testkit.press(&k, "zo")
	testing.expect_value(t, layout.hidden_count(editor.flow(&k.e, d).hidden), 4 * COUNT - 2)
	// A document that went away meanwhile takes nothing with it.
	testkit.press(&k, "zR")
	testkit.send(&k, "zM")
	other := editor.new_scratch(&k.e, "", {}, nil, transmute([]u8)string("a {\nb\n}\n"))
	testing.expect(t, editor.close_document(&k.e, d))
	testkit.press(&k, "")
	testing.expect_value(t, k.e.current, other)
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, editor.hidden_owner(other.view), "")
}
