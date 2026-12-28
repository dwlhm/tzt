package editor_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:keys"
import "tzt:testkit"

@(private = "file")
Heard :: struct {
	arguments: [dynamic]string,
}

@(private = "file")
listen :: proc(e: ^editor.Editor, heard: ^Heard) {
	heard.arguments.allocator = context.temp_allocator
	editor.add_command(e, "hear", {data = heard, description = "remember the arguments", run = proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
		append(&(^Heard)(data).arguments, strings.clone(arguments, context.temp_allocator))
	}})
}

@(private = "file")
expect_heard :: proc(t: ^testing.T, heard: ^Heard, want: ..string, loc := #caller_location) {
	testing.expect_value(t, len(heard.arguments), len(want), loc)
	for text, i in want do if i < len(heard.arguments) do testing.expect_value(t, heard.arguments[i], text, loc)
	clear(&heard.arguments)
}

@(test)
features_bind_their_own_keys :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	heard: Heard
	listen(&k.e, &heard)
	add :: proc(e: ^editor.Editor, mode, keys, arguments: string) {
		editor.add_key(e, mode, keys, "hear", arguments, "a test")
	}
	add(&k.e, editor.NORMAL, "gx", "plain")
	add(&k.e, editor.NORMAL, "gzab", "n={count}.")
	add(&k.e, editor.NORMAL, "<C-w>x", "window {count}")
	add(&k.e, editor.OPERATOR, "gx", "operator")
	add(&k.e, editor.INSERT, "<C-x>o", "typing")
	testkit.put(&k, "one\ntwo\nthree\nfour\n")

	testkit.press(&k, "gx12gzabgzab")
	expect_heard(t, &heard, "plain", "n=12.", "n=.")
	testkit.press(&k, "3\x17x\x17\x18") // Ctrl may stay down
	expect_heard(t, &heard, "window 3", "window ")
	testkit.press(&k, "dgx")
	expect_heard(t, &heard, "operator")
	testing.expect_value(t, testkit.text(&k), "one\ntwo\nthree\nfour\n")

	// A sequence that means nothing is dropped as a whole, count and all.
	testkit.press(&k, "5gzaxjx")
	expect_heard(t, &heard)
	testing.expect_value(t, testkit.text(&k), "one\nwo\nthree\nfour\n")
	testkit.press(&k, "gza\x1bab\x1b")
	expect_heard(t, &heard)
	testing.expect_value(t, testkit.text(&k), "one\nwbo\nthree\nfour\n")

	testkit.press(&k, "gg0ia\x18ob\x18xc\x1b")
	expect_heard(t, &heard, "typing")
	testing.expect_value(t, testkit.text(&k), "abcone\nwbo\nthree\nfour\n")

	// The dot repeats changes, not commands; macros play them.
	testkit.press(&k, "xgx.qagxqg" + "g@a")
	expect_heard(t, &heard, "plain", "plain", "plain")
	testing.expect_value(t, testkit.text(&k), "abne\nwbo\nthree\nfour\n")
}

@(test)
every_key_is_listed_with_what_it_does :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	commands, built_in := 0, 0
	for &b in k.e.keymap.bindings {
		testing.expectf(t, b.description != "", "%s %s", b.mode, b.sequence)
		found, more := editor.find_key(&k.e, b.mode, b.strokes[:b.count])
		testing.expectf(t, found == &b && !more, "%s %s is found", b.mode, b.sequence)
		if b.count > 1 {
			found, more = editor.find_key(&k.e, b.mode, b.strokes[:b.count - 1])
			testing.expect(t, found == nil && more)
		}
		switch b.kind {
		case .Command:
			testing.expectf(t, b.command in k.e.commands, "%s runs %s", b.sequence, b.command)
			commands += 1
		case .Built_In:
			testing.expect_value(t, b.command, "")
			built_in += 1
		case .User:
			testing.expect(t, false, "there is no config file")
		}
	}
	testing.expect(t, commands > 40 && built_in > 200)

	Known :: struct {
		mode, keys, command: string,
	}
	for known in ([]Known {
		{editor.NORMAL, "gd", "lsp-def"}, {editor.VISUAL_LINE, "ga", "lsp-fix"}, {editor.NORMAL, "K", "lsp-hover"},
		{editor.NORMAL, "gs", "git"}, {editor.VISUAL, "gh", "Glog"}, {editor.NORMAL, "<C-p>", "pick"},
		{editor.NORMAL, "<C-w><lt>", "pane-narrower"}, {editor.VISUAL_BLOCK, "<C-l>", "pane-right"}, {editor.INSERT, "<C-n>", "lsp-complete"},
	}) {
		found := false
		for b in k.e.keymap.bindings do found ||= b.mode == known.mode && b.sequence == known.keys && b.command == known.command
		testing.expectf(t, found, "%v", known)
	}
}

@(private = "file")
bare :: proc(e: ^editor.Editor) {
	context.allocator = context.temp_allocator
	editor.add_command(e, "a", {description = "nothing"})
	editor.add_key(e, editor.NORMAL, "gd", "a", "", "first")
	editor.add_key(e, editor.INSERT, "<C-d>", "a", "", "another mode")
	editor.add_key(e, editor.VISUAL, "gd", "a", "", "another mode")
	editor.add_key(e, editor.NORMAL, "gD", "a", "", "another key")
}

@(test)
a_key_cannot_be_taken_twice :: proc(t: ^testing.T) {
	e: editor.Editor
	bare(&e)
	context.allocator = context.temp_allocator
	testing.expect_assert(t, "editor: NORMAL gd (second) is in the way of gd (first)")
	editor.add_built_in(&e, editor.NORMAL, "gd", 1, "second")
}

@(test)
a_key_cannot_hide_longer_ones :: proc(t: ^testing.T) {
	e: editor.Editor
	bare(&e)
	context.allocator = context.temp_allocator
	testing.expect_assert(t, "editor: VISUAL g (short) is in the way of gd (another mode)")
	editor.add_key(&e, editor.VISUAL, "g", "a", "", "short")
}

@(test)
a_key_cannot_continue_another :: proc(t: ^testing.T) {
	e: editor.Editor
	bare(&e)
	context.allocator = context.temp_allocator
	testing.expect_assert(t, "editor: NORMAL gdx (long) is in the way of gd (first)")
	editor.add_key(&e, editor.NORMAL, "gdx", "a", "", "long")
}

@(test)
a_letter_stays_a_letter_in_insert_mode :: proc(t: ^testing.T) {
	e: editor.Editor
	bare(&e)
	context.allocator = context.temp_allocator
	testing.expect_assert(t, "editor: INSERT jk could not be typed any more")
	editor.add_key(&e, editor.INSERT, "jk", "a", "", "leave")
}

@(test)
a_key_needs_a_command_that_exists :: proc(t: ^testing.T) {
	e: editor.Editor
	bare(&e)
	context.allocator = context.temp_allocator
	testing.expect_assert(t, `editor: NORMAL gq: there is no command "b"`)
	editor.add_key(&e, editor.NORMAL, "gq", "b", "", "nothing")
}

@(test)
a_command_needs_a_description :: proc(t: ^testing.T) {
	e: editor.Editor
	context.allocator = context.temp_allocator
	testing.expect_assert(t, "editor: command mute has no description")
	editor.add_command(&e, "mute", {})
}

@(test)
a_command_in_a_table_needs_a_description_too :: proc(t: ^testing.T) {
	e: editor.Editor
	context.allocator = context.temp_allocator
	testing.expect_assert(t, "editor: command mute has no description")
	editor.add_commands(&e, nil, {{"mute", nil}})
}

@(test)
tables_of_commands_and_keys :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	heard: Heard
	heard.arguments.allocator = context.temp_allocator
	hear :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
		append(&(^Heard)(data).arguments, strings.clone(arguments, context.temp_allocator))
	}
	editor.add_commands(&k.e, &heard, {
		{"zz-hear zz-listen: remember this: zz-hear <text>", hear},
		{"zz-other: do it too", hear},
	})
	for name in ([]string{"zz-hear", "zz-listen"}) do testing.expect_value(t, k.e.commands[name].description, "remember this: zz-hear <text>")
	testing.expect_value(t, k.e.commands["zz-other"].description, "do it too")

	editor.add_keys(&k.e, {editor.NORMAL, editor.VISUAL}, {
		{"gx", "zz-listen", "plain", "a test", false},
		{"gX", "zz-other", editor.COUNT, "a test", false},
	})
	testkit.press(&k, "gx3gXvgx")
	expect_heard(t, &heard, "plain", "3", "plain")
}

@(test)
strokes_are_read_as_written :: proc(t: ^testing.T) {
	Case :: struct {
		text:   string,
		stroke: keys.Stroke,
		size:   int,
	}
	for c in ([]Case {
		{"gd", {char = 'g'}, 1}, {"漢x", {char = '漢'}, 3}, {">", {char = '>'}, 1}, {"<lt>a", {char = '<'}, 4},
		{"<C-W>v", {char = 'w', mods = {.Ctrl}}, 5}, {"<C-Space>", {char = ' ', mods = {.Ctrl}}, 9},
		{"<PageDown>", {name = .Page_Down}, 10}, {"<Esc>", {name = .Escape}, 5},
	}) {
		stroke, size, ok := keys.read_stroke(c.text)
		testing.expect(t, ok, c.text)
		testing.expect_value(t, stroke, c.stroke)
		testing.expect_value(t, size, c.size)
	}
	for bad in ([]string{"", "<", "<C-", "<C->", "<Nope>", "\xff"}) {
		_, _, ok := keys.read_stroke(bad)
		testing.expect(t, !ok, fmt.tprintf("%q", bad))
	}
}
