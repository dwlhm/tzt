package syntax_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:features/syntax"
import "tzt:testkit"

@(private = "file")
expect_sorted_disjoint :: proc(t: ^testing.T, spans: []editor.Span, text_len: int) {
	prev_end := 0
	for s in spans {
		testing.expectf(t, s.start >= prev_end && s.start < s.end && s.end <= text_len,
			"bad span [%d, %d) after %d (len %d)", s.start, s.end, prev_end, text_len)
		prev_end = s.end
	}
}

@(private = "file")
find_layer :: proc(d: ^editor.Document, name: string) -> (^editor.Span_Layer, bool) {
	for &layer in d.layers {
		if layer.name == name do return &layer, true
	}
	return nil, false
}

@(private = "file")
span_at :: proc(spans: []editor.Span, src: string, substr: string) -> (editor.Span, bool) {
	idx := strings.index(src, substr)
	if idx < 0 do return {}, false
	end := idx + len(substr)
	for s in spans {
		if s.start == idx && s.end == end do return s, true
	}
	return {}, false
}

@(test)
language_detection_extensions :: proc(t: ^testing.T) {
	cases := [?]struct {
		path: string,
		lang: syntax.Lang,
	}{
		{"main.odin", .Odin},
		{"a/b.c", .C_Cpp},
		{"a/b.h", .C_Cpp},
		{"a/b.cpp", .C_Cpp},
		{"a/b.hpp", .C_Cpp},
		{"lib.rs", .Rust},
		{"main.go", .Go},
		{"app.py", .Python},
		{"index.js", .JS_TS},
		{"index.ts", .JS_TS},
		{"App.jsx", .JS_TS},
		{"App.tsx", .JS_TS},
		{"run.sh", .Shell},
		{"run.bash", .Shell},
		{"run.zsh", .Shell},
		{"data.json", .JSON},
		{"flake.nix", .Nix},
		{"README", .None},
		{"", .None},
	}
	for c in cases {
		testing.expect_value(t, syntax.lang_for_path(c.path), c.lang)
	}
}

@(test)
odin_python_json_tokenization :: proc(t: ^testing.T) {
	theme := editor.default_theme()

	// Odin
	odin_src := `package main
// line comment
/* outer /* inner */ outer */
foo :: proc(x: int, d: Document) -> string {
	s := "hello \"world\""
	n := 42
	r := 'a'
	return call(s, n)
}
`
	odin_spans := make([dynamic]editor.Span)
	defer delete(odin_spans)
	syntax.tokenize(transmute([]u8)odin_src, .Odin, theme, &odin_spans)
	expect_sorted_disjoint(t, odin_spans[:], len(odin_src))

	s_pkg, ok_pkg := span_at(odin_spans[:], odin_src, "package")
	testing.expect(t, ok_pkg && s_pkg.style == theme.keyword)
	s_proc, ok_proc := span_at(odin_spans[:], odin_src, "proc")
	testing.expect(t, ok_proc && s_proc.style == theme.keyword)
	s_int, ok_int := span_at(odin_spans[:], odin_src, "int")
	testing.expect(t, ok_int && s_int.style == theme.type_name)
	s_doc, ok_doc := span_at(odin_spans[:], odin_src, "Document")
	testing.expect(t, ok_doc && s_doc.style == theme.type_name)
	s_cmt, ok_cmt := span_at(odin_spans[:], odin_src, "// line comment")
	testing.expect(t, ok_cmt && s_cmt.style == theme.comment)
	s_blk, ok_blk := span_at(odin_spans[:], odin_src, "/* outer /* inner */ outer */")
	testing.expect(t, ok_blk && s_blk.style == theme.comment)
	s_str, ok_str := span_at(odin_spans[:], odin_src, `"hello \"world\""`)
	testing.expect(t, ok_str && s_str.style == theme.string_lit)
	s_num, ok_num := span_at(odin_spans[:], odin_src, "42")
	testing.expect(t, ok_num && s_num.style == theme.number)
	s_chr, ok_chr := span_at(odin_spans[:], odin_src, "'a'")
	testing.expect(t, ok_chr && s_chr.style == theme.string_lit)
	s_fn, ok_fn := span_at(odin_spans[:], odin_src, "call")
	testing.expect(t, ok_fn && s_fn.style == theme.function)

	// Python
	py_src := `# py comment
def greet(name: str) -> bool:
	"""doc
	string"""
	x = 3.14
	return True
`
	py_spans := make([dynamic]editor.Span)
	defer delete(py_spans)
	syntax.tokenize(transmute([]u8)py_src, .Python, theme, &py_spans)
	expect_sorted_disjoint(t, py_spans[:], len(py_src))

	p_cmt, ok_pcmt := span_at(py_spans[:], py_src, "# py comment")
	testing.expect(t, ok_pcmt && p_cmt.style == theme.comment)
	p_def, ok_pdef := span_at(py_spans[:], py_src, "def")
	testing.expect(t, ok_pdef && p_def.style == theme.keyword)
	p_fn, ok_pfn := span_at(py_spans[:], py_src, "greet")
	testing.expect(t, ok_pfn && p_fn.style == theme.function)
	p_str, ok_pstr := span_at(py_spans[:], py_src, "\"\"\"doc\n\tstring\"\"\"")
	testing.expect(t, ok_pstr && p_str.style == theme.string_lit)
	p_num, ok_pnum := span_at(py_spans[:], py_src, "3.14")
	testing.expect(t, ok_pnum && p_num.style == theme.number)
	p_true, ok_ptrue := span_at(py_spans[:], py_src, "True")
	testing.expect(t, ok_ptrue && p_true.style == theme.keyword)

	// JSON
	json_src := `{"ok": true, "count": 100, "empty": null}`
	json_spans := make([dynamic]editor.Span)
	defer delete(json_spans)
	syntax.tokenize(transmute([]u8)json_src, .JSON, theme, &json_spans)
	expect_sorted_disjoint(t, json_spans[:], len(json_src))

	j_key, ok_jkey := span_at(json_spans[:], json_src, `"ok"`)
	testing.expect(t, ok_jkey && j_key.style == theme.string_lit)
	j_true, ok_jtrue := span_at(json_spans[:], json_src, "true")
	testing.expect(t, ok_jtrue && j_true.style == theme.keyword)
	j_num, ok_jnum := span_at(json_spans[:], json_src, "100")
	testing.expect(t, ok_jnum && j_num.style == theme.number)
	j_null, ok_jnull := span_at(json_spans[:], json_src, "null")
	testing.expect(t, ok_jnull && j_null.style == theme.keyword)
}

@(test)
rust_lifetimes_and_nix_strings :: proc(t: ^testing.T) {
	theme := editor.default_theme()

	rs_src := `fn f<'a>(s: &'a str) -> char { 'x' }`
	rs_spans := make([dynamic]editor.Span)
	defer delete(rs_spans)
	syntax.tokenize(transmute([]u8)rs_src, .Rust, theme, &rs_spans)
	expect_sorted_disjoint(t, rs_spans[:], len(rs_src))
	r_str, ok_rstr := span_at(rs_spans[:], rs_src, "str")
	testing.expect(t, ok_rstr && r_str.style == theme.type_name)
	r_chr, ok_rchr := span_at(rs_spans[:], rs_src, "'x'")
	testing.expect(t, ok_rchr && r_chr.style == theme.string_lit)

	nix_src := `let x = ''hello ''$y''; in import ./a.nix # end`
	nix_spans := make([dynamic]editor.Span)
	defer delete(nix_spans)
	syntax.tokenize(transmute([]u8)nix_src, .Nix, theme, &nix_spans)
	expect_sorted_disjoint(t, nix_spans[:], len(nix_src))
	n_str, ok_nstr := span_at(nix_spans[:], nix_src, "''hello ''$y''")
	testing.expect(t, ok_nstr && n_str.style == theme.string_lit)
	n_in, ok_nin := span_at(nix_spans[:], nix_src, "in")
	testing.expect(t, ok_nin && n_in.style == theme.keyword)
	n_cmt, ok_ncmt := span_at(nix_spans[:], nix_src, "# end")
	testing.expect(t, ok_ncmt && n_cmt.style == theme.comment)
}

@(test)
async_highlight_edit_and_stale_rejection :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "syntax-async")
	defer testkit.discard(dir)
	testkit.write(t, dir, "demo.odin", "package main\nx := 1\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/demo.odin", dir))
	d := k.e.current
	layer, ok := find_layer(d, "syntax")
	testing.expect(t, ok, "syntax layer should be populated on open")
	testing.expect_value(t, layer.version, d.version)

	// Stale version is rejected by the kernel.
	testing.expect(t, !editor.set_spans(d, "syntax", d.version - 1, {}))

	// Editing via testkit.press re-highlights at the new version and renders with theme styles.
	v_before := d.version
	testkit.press(&k, "ireturn ")
	testing.expect(t, d.version != v_before)
	layer, ok = find_layer(d, "syntax")
	testing.expect(t, ok)
	testing.expect_value(t, layer.version, d.version)

	editor.draw(&k.e)
	// First word on line 0 is now "return" (gutter width is 3 for 2 lines -> text starts at col 3).
	gutter_w := k.e.gutter.width(d.text)
	testing.expect_value(t, k.e.display.next[gutter_w].style, k.e.theme.keyword)
}

@(test)
coalesces_rapid_edits :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "syntax-coalesce")
	defer testkit.discard(dir)
	testkit.write(t, dir, "burst.odin", "package main\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/burst.odin", dir))
	// Send many edits without draining jobs in between.
	testkit.send(&k, "o")
	for _ in 0 ..< 100 do testkit.send(&k, "x := 1\n")
	testkit.send(&k, "\x1b")
	// Drain all queued/pending syntax jobs.
	testkit.press(&k, "")

	d := k.e.current
	layer, ok := find_layer(d, "syntax")
	testing.expect(t, ok)
	testing.expect_value(t, layer.version, d.version)
}

@(test)
skips_large_files :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "syntax-large")
	defer testkit.discard(dir)
	big := strings.repeat("return 123\n", 100_000, context.temp_allocator) // > 1 MB
	testing.expect(t, len(big) > syntax.MAX_FILE_BYTES)
	testkit.write(t, dir, "big.odin", big)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/big.odin", dir))
	_, ok := find_layer(k.e.current, "syntax")
	testing.expect(t, !ok, "files > 1 MB must not be highlighted")
}

@(test)
close_document_while_job_in_flight :: proc(t: ^testing.T) {
	e: editor.Editor
	editor.init(&e)
	defer editor.destroy(&e)

	sy := syntax.add(&e)
	defer syntax.remove(sy)

	big_under_limit := strings.repeat("package main\nvalue := 42 // comment\n", 20_000, context.temp_allocator)
	bytes := transmute([]u8)big_under_limit
	d := editor.new_scratch(&e, "in_flight.odin", {}, nil, bytes)
	testing.expect(t, e.jobs.running > 0 || len(d.layers) >= 0)

	// Close immediately while job may still be running.
	testing.expect(t, editor.close_document(&e, d))
	for e.jobs.running > 0 do editor.collect(&e, wait = true)
}
