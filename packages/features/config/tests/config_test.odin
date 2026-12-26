package config_tests

import "core:fmt"
import "core:os"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
with_config :: proc(t: ^testing.T, name: string, content: string) -> string {
	dir := testkit.scratch(t, name)
	path := fmt.tprintf("%s/config", dir)
	err := os.write_entire_file(path, transmute([]u8)content)
	testing.expect(t, err == nil, "write config")
	os.set_env("TZT_CONFIG", path)
	return dir
}

@(private = "file")
cleanup :: proc(dir: string) {
	os.unset_env("TZT_CONFIG")
	testkit.discard(dir)
}

@(test)
missing_file_is_ignored :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "config-missing")
	os.set_env("TZT_CONFIG", fmt.tprintf("%s/nope", dir))
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testing.expect(t, !k.e.message.error, "missing config should not fail")
	testkit.press(&k, "ihello\x1b")
	testing.expect(t, k.e.mode == "NORMAL")
}

@(test)
single_key_remap :: proc(t: ^testing.T) {
	dir := with_config(t, "config-single", "map NORMAL ; :\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.press(&k, ";")
	testing.expect(t, k.e.prompt.active, "semicolon should open command line")
	testing.expect(t, k.e.prompt.label == ":")
}

@(test)
multi_key_remap :: proc(t: ^testing.T) {
	dir := with_config(t, "config-multi", "map INSERT jk <Esc>\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.press(&k, "ihello")
	testkit.press(&k, "jk")
	testing.expect(t, k.e.mode == "NORMAL", "jk should escape insert mode")
	testing.expect(t, testkit.text(&k) == "hello")
}

@(test)
partial_match_fallback :: proc(t: ^testing.T) {
	dir := with_config(t, "config-fallback", "map INSERT jk <Esc>\n")
	defer cleanup(dir)

	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.press(&k, "ija\x1b")
		testing.expect(t, testkit.text(&k) == "ja")
	}
	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.press(&k, "ijjk")
		testing.expect(t, testkit.text(&k) == "j")
		testing.expect(t, k.e.mode == "NORMAL")
	}
}

@(test)
mode_scoping :: proc(t: ^testing.T) {
	dir := with_config(t, "config-scope", "map INSERT jk <Esc>\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "one\ntwo\nthree")
	testkit.press(&k, "jk")
	// j moves down, k moves up in NORMAL - should not trigger insert mapping
	testing.expect(t, k.e.mode == "NORMAL")
	testing.expect(t, testkit.text(&k) == "one\ntwo\nthree")
}

@(test)
invalid_syntax_reports_error :: proc(t: ^testing.T) {
	dir := with_config(t, "config-bad", "map NORMAL\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testing.expect(t, k.e.message.error, "invalid config should report error")
}

@(test)
clean_teardown :: proc(t: ^testing.T) {
	dir := with_config(t, "config-teardown", "map INSERT jk <Esc>\nmap NORMAL ; :\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	testkit.press(&k, "ihello")
	testkit.press(&k, "jk")
	testkit.press(&k, ";")
	testkit.press(&k, "\x1b")
	testkit.stop(&k)
}

@(test)
color_overrides_theme_roles :: proc(t: ^testing.T) {
	cfg := `
color keyword 5 - bold
color comment 245 - italic
color selection - 238 underline reverse
color error 0 196 dim
color number 208
`
	dir := with_config(t, "config-color", cfg)
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testing.expect(t, !k.e.message.error, "valid color config should not error")
	testing.expect_value(t, k.e.theme.keyword, editor.Style{fg = 6, bg = 0, attrs = {.Bold}})
	testing.expect_value(t, k.e.theme.comment, editor.Style{fg = 246, bg = 0, attrs = {.Italic}})
	testing.expect_value(t, k.e.theme.selection, editor.Style{fg = 0, bg = 239, attrs = {.Underline, .Reverse}})
	testing.expect_value(t, k.e.theme.error, editor.Style{fg = 1, bg = 197, attrs = {.Dim}})
	testing.expect_value(t, k.e.theme.number, editor.Style{fg = 209, bg = 0, attrs = {}})
}

@(test)
color_without_bg_accepts_attrs :: proc(t: ^testing.T) {
	dir := with_config(t, "config-color-nobg", "color function 12 bold italic\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.theme.function, editor.Style{fg = 13, bg = 0, attrs = {.Bold, .Italic}})
}

@(test)
invalid_color_lines_report_error :: proc(t: ^testing.T) {
	bad_lines := [?]string {
		"color unknown 5\n",
		"color keyword 256\n",
		"color keyword -1\n",
		"color keyword abc\n",
		"color keyword 5 - bogus\n",
		"color\n",
	}
	for line, i in bad_lines {
		dir := with_config(t, fmt.tprintf("config-color-bad-%d", i), line)
		defer cleanup(dir)
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testing.expectf(t, k.e.message.error, "expected error for: %s", line)
	}
}
