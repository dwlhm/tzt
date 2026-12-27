package search_tests

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
find_layer :: proc(d: ^editor.Document, name: string) -> (^editor.Span_Layer, bool) {
	for &layer in d.layers {
		if layer.name == name do return &layer, true
	}
	return nil, false
}

@(test)
search_highlights_matches_and_nohl_clears :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "alpha beta Alpha\ngamma ALPHA\n")
	d := k.e.current

	testkit.press(&k, "/alpha\r")
	layer, ok := find_layer(d, "search")
	testing.expect(t, ok, "search layer should exist after match")
	testing.expect_value(t, layer.version, d.version)
	testing.expect_value(t, len(layer.spans), 3)
	testing.expect_value(t, layer.spans[0], editor.Span{0, 5, k.e.theme.match})
	testing.expect_value(t, layer.spans[1], editor.Span{11, 16, k.e.theme.match})
	testing.expect_value(t, layer.spans[2], editor.Span{23, 28, k.e.theme.match})

	// Rendered screen cell uses match style.
	editor.draw(&k.e)
	gutter_w := k.e.gutter.width(d.text)
	testing.expect_value(t, k.e.display.next[gutter_w].style, k.e.theme.match)

	// :nohl clears search layer.
	testkit.press(&k, ":nohl\r")
	_, still := find_layer(d, "search")
	testing.expect(t, !still, ":nohl should clear search highlights")

	// Search again and clear with :noh.
	testkit.press(&k, "n")
	_, ok_again := find_layer(d, "search")
	testing.expect(t, ok_again)
	testkit.press(&k, ":noh\r")
	_, still_noh := find_layer(d, "search")
	testing.expect(t, !still_noh, ":noh should clear search highlights")
}

@(test)
search_highlights_capped_on_huge_file :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// > 128 KB (async search path) with > 1000 matches.
	text := strings.repeat("needle hay ", 15_000, context.temp_allocator)
	testkit.put(&k, text)

	testkit.press(&k, "/needle\r")
	layer, ok := find_layer(k.e.current, "search")
	testing.expect(t, ok)
	testing.expect(t, len(layer.spans) > 0 && len(layer.spans) <= 500, "match highlights must be capped at 500")
}

// expect_found presses keys and checks the cursor and the highlighted bytes.
@(private = "file")
expect_found :: proc(
	t: ^testing.T,
	k: ^testkit.Kit,
	press: string,
	cursor: int,
	highlights: [][2]int,
	loc := #caller_location,
) {
	testkit.press(k, press)
	testing.expectf(t, !k.e.message.error, "%q: %s", press, k.e.message.text, loc = loc)
	testing.expect_value(t, k.e.current.view.cursor, cursor, loc = loc)
	layer, ok := find_layer(k.e.current, "search")
	if !testing.expect(t, ok, loc = loc) do return
	if !testing.expect_value(t, len(layer.spans), len(highlights), loc = loc) do return
	for span, i in layer.spans {
		testing.expect_value(t, span, editor.Span{highlights[i][0], highlights[i][1], k.e.theme.match}, loc = loc)
	}
}

@(private = "file")
Search_Case :: struct {
	text, press: string,
	cursor:      int,
	highlights:  [][2]int,
}

@(private = "file")
expect_each_found :: proc(t: ^testing.T, cases: []Search_Case, loc := #caller_location) {
	for c in cases {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, c.text)
		expect_found(t, &k, c.press, c.cursor, c.highlights, loc)
	}
}

@(test)
search_expressions :: proc(t: ^testing.T) {
	expect_each_found(t, {
		{"a 12 b 345\n", `/\d+` + "\r", 2, {{2, 4}, {7, 10}}},
		{"x foo\nfoo foo\n", "/^foo\r", 6, {{6, 9}}},
		{"foo x\nx foo\n", "/foo$\r", 8, {{8, 11}}},
		{"x cat\ndog a\n", "/cat|dog\r", 2, {{2, 5}, {6, 9}}},
		{"12 abc 3 de\n", "/[a-z]+\r", 3, {{3, 6}, {9, 11}}},
		{"x 1234\n", `/\d{1,3}` + "\r", 2, {{2, 5}, {5, 6}}},
		// Never over the end of a line.
		{"x ab\ncd\n", "/b.*\r", 3, {{3, 4}}},
		{"x ab\ncd\n", "/b[^x]*\r", 3, {{3, 4}}},
	})
}

@(test)
search_expression_smart_case :: proc(t: ^testing.T) {
	expect_each_found(t, {
		{"x Foo1 foo2\n", `/foo\d` + "\r", 2, {{2, 6}, {7, 11}}},
		{"x foo1 Foo2\n", `/Foo\d` + "\r", 7, {{7, 11}}},
		{"x FOO foo\n", "/[a-z]oo\r", 2, {{2, 5}, {6, 9}}},
		// The capital of \S is not one that was typed for the text.
		{"x Afoo bfoo\n", `/\Sfoo` + "\r", 2, {{2, 6}, {7, 11}}},
	})
}

@(test)
search_invalid_expression_is_plain_text :: proc(t: ^testing.T) {
	expect_each_found(t, {
		{"x foo [foo\n", "/[foo\r", 6, {{6, 10}}},
		{"x Foo() foo()\n", "/foo()\r", 2, {{2, 7}, {8, 13}}},
		{"x foo a[]\n", "/a[]\r", 6, {{6, 9}}},
		{"x foo foo)\n", "/foo)\r", 6, {{6, 10}}},
		{"x if {\n", "/if {\r", 2, {{2, 6}}},
		{"x a *b\n", "/*b\r", 4, {{4, 6}}},
		{`x a a\` + "\n", `/a\` + "\r", 4, {{4, 6}}},
	})
}

@(test)
search_expression_next_and_previous :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "123 45\n678\n")
	all := [][2]int{{0, 3}, {4, 6}, {7, 10}}
	// Whole matches, not what is left of the one under the cursor.
	expect_found(t, &k, `/\d+` + "\r", 4, all)
	expect_found(t, &k, "n", 7, all)
	expect_found(t, &k, "n", 0, all)
	expect_found(t, &k, "N", 7, all)
	expect_found(t, &k, "N", 4, all)
	expect_found(t, &k, `?\d+` + "\r", 0, all)
}

@(test)
search_empty_matches_move_on :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "ab\ncd\nef\n")
	expect_found(t, &k, "/$\r", 1, {})
	expect_found(t, &k, "n", 4, {})
	expect_found(t, &k, "n", 7, {})
	expect_found(t, &k, "N", 4, {})
	expect_found(t, &k, "/^\r", 6, {})
}

@(test)
search_word_is_plain_text :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "foo a.b foo\naxb\n")
	expect_found(t, &k, "*", 8, {{0, 3}, {8, 11}})
	// An expression before does not change what * looks for.
	expect_found(t, &k, "/a.b\r", 12, {{4, 7}, {12, 15}})
	expect_found(t, &k, "gg*", 8, {{0, 3}, {8, 11}})
}

@(test)
search_expression_on_a_thread :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// Over the direct limit, one line longer than several pieces, and lines
	// after it.
	long := strings.repeat("needle hay ", 15_000, context.temp_allocator)
	text := strings.concatenate({"start\n", long, "42\nend 7\n"}, context.temp_allocator)
	testkit.put(&k, text)

	at := len("start\n") + len(long)
	testkit.press(&k, `/\d+$` + "\r")
	testing.expect_value(t, k.e.current.view.cursor, at)
	testkit.press(&k, "n")
	testing.expect_value(t, k.e.current.view.cursor, at + len("42\nend "))
	testkit.press(&k, `/^needle` + "\r")
	testing.expect_value(t, k.e.current.view.cursor, len("start\n"))
	layer, ok := find_layer(k.e.current, "search")
	testing.expect(t, ok)
	testing.expect_value(t, len(layer.spans), 1)

	testkit.press(&k, "/ne+dle\r")
	layer, ok = find_layer(k.e.current, "search")
	testing.expect(t, ok)
	testing.expect(t, len(layer.spans) > 0 && len(layer.spans) <= 500)
	for span in layer.spans do testing.expect_value(t, text[span.start:span.end], "needle")
}

@(private = "file")
FILLER :: "some other words\n"

// far_apart has a needle at 0, one a line later, and one at the end, with size
// bytes or more between the last two.
@(private = "file")
far_apart :: proc(size: int) -> (text: string, last: int) {
	filler := strings.repeat(FILLER, size / len(FILLER) + 1, context.temp_allocator)
	text = strings.concatenate({"needle1\nneedle2\n", filler, "needle3\n"}, context.temp_allocator)
	return text, len(text) - len("needle3\n")
}

// expect_sent sends keys without waiting for jobs, checks whether they needed
// one, and where the cursor is in the end.
@(private = "file")
expect_sent :: proc(t: ^testing.T, k: ^testkit.Kit, keys: string, on_thread: bool, cursor: int, loc := #caller_location) {
	testkit.send(k, keys)
	testing.expect_value(t, k.e.jobs.running > 0, on_thread, loc = loc)
	testing.expect_value(t, k.e.hold.active, on_thread, loc = loc)
	testkit.press(k, "")
	testing.expect_value(t, k.e.current.view.cursor, cursor, loc = loc)
}

@(test)
search_near_the_cursor_needs_no_thread :: proc(t: ^testing.T) {
	text, last := far_apart(600_000)
	for pattern in ([]string{"/needle\r", `/needle\d` + "\r"}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, text)

		expect_sent(t, &k, pattern, false, 8)
		expect_sent(t, &k, "N", false, 0)
		expect_sent(t, &k, "n", false, 8)
		expect_sent(t, &k, "n", true, last)
		// Around the end of the text.
		expect_sent(t, &k, "n", false, 0)
		testing.expect(t, strings.has_suffix(k.e.message.text, "(wrapped)"))
		expect_sent(t, &k, "N", false, last)
		testing.expect(t, strings.has_suffix(k.e.message.text, "(wrapped)"))
		expect_sent(t, &k, "N", true, 8)
	}
}

@(test)
search_far_away_can_be_cancelled :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	text, _ := far_apart(600_000)
	testkit.put(&k, text)

	expect_sent(t, &k, "/needle\r", false, 8)
	testkit.send(&k, "n")
	testing.expect(t, k.e.hold.active)
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.view.cursor, 8)
	testing.expect_value(t, k.e.message.text, "Cancelled")
	expect_sent(t, &k, "/nowhere\r", true, 8)
	testing.expect(t, k.e.message.error)
}

@(test)
search_large_expression_gets_a_thread_sooner :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	text, last := far_apart(6_000)
	testkit.put(&k, text)

	expect_sent(t, &k, "/needle3|zzz\r", false, last)
	expect_sent(t, &k, "gg/needle3|(a|b|c){400}\r", true, last)
}

// mark replaces the highlights by a single one, which stays for as long as they
// are not collected again.
@(private = "file")
mark :: proc(k: ^testkit.Kit) {
	d := k.e.current
	editor.set_spans(d, "search", d.version, {{0, 1, k.e.theme.match}})
}

@(private = "file")
expect_collected :: proc(t: ^testing.T, k: ^testkit.Kit, keys: string, again: bool, loc := #caller_location) {
	mark(k)
	testkit.press(k, keys)
	layer, ok := find_layer(k.e.current, "search")
	if !testing.expect(t, ok, loc = loc) do return
	testing.expect_value(t, len(layer.spans) != 1, again, loc = loc)
	testing.expect_value(t, layer.version, k.e.current.version, loc = loc)
}

@(test)
search_highlights_are_kept_until_they_are_wrong :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "foo bar\nfoo bar\nfoo bar\n")

	testkit.press(&k, "/foo\r")
	expect_collected(t, &k, "n", false)
	expect_collected(t, &k, "N", false)
	expect_collected(t, &k, "/bar\r", true)
	expect_collected(t, &k, "n", false)
	testkit.press(&k, "gg/foo\r")
	expect_collected(t, &k, "~n", true) // the text has changed
	testkit.press(&k, ":nohl\rn")
	_, shown := find_layer(k.e.current, "search")
	testing.expect(t, shown, "n highlights again after :nohl")
	k.e.theme.match.fg = 5
	expect_collected(t, &k, "n", true)
}

// Whatever was kept, every match around the cursor is highlighted.
@(test)
search_highlights_follow_the_cursor :: proc(t: ^testing.T) {
	NEAR :: 2 * 1024
	text := strings.repeat("needle and some more words here\n", 10_000, context.temp_allocator)
	for pattern in ([]string{"/needle\r", "/ne+dle\r"}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, text)
		testkit.press(&k, pattern)
		for i in 0 ..< 900 {
			testkit.press(&k, "n" if i < 600 else "N")
			at := k.e.current.view.cursor
			layer, ok := find_layer(k.e.current, "search")
			if !testing.expect(t, ok) do return
			near := 0
			for span in layer.spans do near += int(abs(span.start - at) < NEAR)
			first, stop := max(at - NEAR + 32, 0) / 32, (at + NEAR + 31) / 32
			if !testing.expect_value(t, near, stop - first) do return
		}
	}
}
