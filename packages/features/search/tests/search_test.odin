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
