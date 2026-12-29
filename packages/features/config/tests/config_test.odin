package config_tests

import "core:fmt"
import "core:os"
import "core:strings"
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

// The rest of a map is text for the edit that was refused, and no commands.
@(test)
a_refusal_ends_a_map :: proc(t: ^testing.T) {
	dir := with_config(t, "config-refused", "map NORMAL X oGdd<Esc>\n")
	defer cleanup(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	editor.new_scratch(&k.e, "part", {}, nil, transmute([]u8)string("read\nmine\nlast\n"), draft = 5)
	testkit.press(&k, "ggX")
	testing.expect_value(t, testkit.text(&k), "read\nmine\nlast\n")
	testing.expect(t, strings.contains(k.e.message.text, "read-only"), k.e.message.text)
	testkit.press(&k, "jX")
	testing.expect_value(t, testkit.text(&k), "read\nmine\nGdd\nlast\n")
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
a_map_wins_over_registered_keys :: proc(t: ^testing.T) {
	dir := with_config(t, "config-wins", "map NORMAL gd x\nmap NORMAL <C-w>v $\nmap NORMAL Q <C-w>s\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "one\ntwo\n")
	testkit.press(&k, "gd")
	testing.expect_value(t, testkit.text(&k), "ne\ntwo\n")
	testkit.press(&k, "\x17v")
	testing.expect_value(t, editor.pane_count(&k.e), 1)
	testing.expect_value(t, k.e.current.view.cursor, 1)
	testkit.press(&k, "gg") // what begins like a map still works
	testkit.press(&k, "jgg\x17s")
	testing.expect_value(t, editor.pane_count(&k.e), 2)
	testkit.press(&k, "Q")
	testing.expect_value(t, editor.pane_count(&k.e), 3)

	listed := 0
	for b in k.e.keymap.bindings do if b.kind == .User {
		listed += 1
		if b.sequence == "gd" do testing.expect(t, b.mode == editor.NORMAL && b.arguments == "x")
	}
	testing.expect_value(t, listed, 3)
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
what_agents_are_given :: proc(t: ^testing.T) {
	dir := with_config(t, "config-agents", "agent one prog\nagent-directory one /usr\nagent-instructions one ~/rules.md\nmcp files KEY=v /bin/files -x\n")
	defer cleanup(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, len(k.features.agent.servers), 1)
	testing.expect_value(t, len(k.features.agent.recipes[0].directories), 1)

	for bad, i in ([?]string{"mcp x KEY=hush\n", "agent-directory nobody /usr\n", "agent one prog\nagent-instructions one\n"}) {
		other := with_config(t, fmt.tprintf("config-agents-%d", i), bad)
		defer cleanup(other)
		l: testkit.Kit
		testkit.start(&l)
		defer testkit.stop(&l)
		testing.expect(t, l.e.message.error, bad)
		testing.expect(t, !strings.contains(l.e.message.text, "hush"), "a key is shown")
	}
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

@(test)
set_options_from_config_and_command :: proc(t: ^testing.T) {
	dir := with_config(
		t,
		"config-set-opts",
		"set tab-width 4\nset expandtab on\nset relative-number on\nset wrap off\n",
	)
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k, 6, 20)
	defer testkit.stop(&k)

	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.options.tab_width, 4)
	testing.expect_value(t, k.e.options.expand_tab, true)
	testing.expect_value(t, k.e.options.relative_number, true)
	testing.expect_value(t, k.e.options.wrap, false)

	// Insert mode Tab uses 4 spaces when expandtab=on and tab-width=4.
	testkit.press(&k, "i\t\x1b")
	testing.expect_value(t, testkit.text(&k), "    ")

	// Runtime :set changes options and rejects invalid values.
	testkit.press(&k, ":set tab-width 2\r")
	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.options.tab_width, 2)

	testkit.press(&k, ":set tab-width 0\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.options.tab_width, 2)

	testkit.press(&k, ":set tab-width 17\r")
	testing.expect(t, k.e.message.error)

	testkit.press(&k, ":set wrap on\r")
	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.options.wrap, true)

	// auto-complete supports auto|manual|off and rejects invalid values.
	testing.expect_value(t, k.e.options.auto_complete, editor.Auto_Complete_Mode.Auto)
	testkit.press(&k, ":set auto-complete manual\r")
	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.options.auto_complete, editor.Auto_Complete_Mode.Manual)

	testkit.press(&k, ":set auto-complete off\r")
	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.options.auto_complete, editor.Auto_Complete_Mode.Off)

	testkit.press(&k, ":set auto-complete bogus\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.options.auto_complete, editor.Auto_Complete_Mode.Off)

	testkit.press(&k, ":set auto-complete auto\r")
	testing.expect(t, !k.e.message.error)
	testing.expect_value(t, k.e.options.auto_complete, editor.Auto_Complete_Mode.Auto)

	// auto-pair is on until it is turned off.
	testing.expect(t, k.e.options.auto_pair)
	testkit.press(&k, ":set auto-pair off\r")
	testing.expect(t, !k.e.options.auto_pair && !k.e.message.error)
	testkit.press(&k, ":set\r")
	testing.expect(t, strings.contains(k.e.message.text, "auto-pair=off"), k.e.message.text)
	testkit.press(&k, ":set auto-pair maybe\r")
	testing.expect(t, k.e.message.error)
}

@(test)
relative_numbers_and_nowrap_horizontal_scroll :: proc(t: ^testing.T) {
	dir := with_config(t, "config-rel-nowrap", "set relative-number on\nset wrap off\n")
	defer cleanup(dir)

	k: testkit.Kit
	testkit.start(&k, 6, 12) // 4 rows text, 4 cols gutter, 8 cols text width
	defer testkit.stop(&k)

	testkit.press(&k, "i0123456789ABCDEF\nline2\nline3\x1b")
	// Cursor is on line 3 (index 2). Relative gutter for line 0 should be "  2", line 2 should be "  3".
	editor.draw(&k.e)
	buf: [32]u8
	testing.expect_value(t, k.e.gutter.label(&k.e, 0, 2, buf[:]), "  2")
	testing.expect_value(t, k.e.gutter.label(&k.e, 2, 2, buf[:]), "  3")

	// Move to end of long line 0: horizontal scroll must advance left_col.
	testkit.press(&k, "gg$")
	editor.draw(&k.e)
	testing.expect(t, k.e.current.view.left_col > 0)
	// Return to column 0: left_col resets to 0.
	testkit.press(&k, "0")
	editor.draw(&k.e)
	testing.expect_value(t, k.e.current.view.left_col, 0)
}
