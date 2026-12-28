package ex_tests

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
line_with :: proc(k: ^testkit.Kit, start: string) -> string {
	rest := testkit.text(k)
	for line in strings.split_lines_iterator(&rest) do if strings.has_prefix(line, start) do return line
	return ""
}

@(test)
commands_lists_everything_registered :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	ran := 0
	editor.add_command(&k.e, "zz-count", {run = proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
		(^int)(data)^ += 1
	}, data = &ran, description = "counts how often it runs"})

	testkit.press(&k, ":commands\r")
	testing.expect_value(t, k.e.current.path, "[commands]")
	testing.expect_value(t, strings.count(testkit.text(&k), "\n") + 1, len(k.e.commands))
	for name, command in k.e.commands {
		line := line_with(&k, strings.concatenate({name, " "}, context.temp_allocator))
		testing.expect(t, strings.has_suffix(line, command.description), name)
	}

	// Enter writes the command, and nothing runs yet.
	testkit.press(&k, "G\r")
	testing.expect(t, k.e.prompt.active)
	testing.expect_value(t, string(k.e.prompt.text[:]), "zz-count ")
	testing.expect_value(t, ran, 0)
	testkit.press(&k, "\r")
	testing.expect_value(t, ran, 1)
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, "")
}

@(test)
keys_lists_everything_registered :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	editor.add_user_key(&k.e, "NORMAL", "gz", "gg")
	testkit.press(&k, ":keys\r")
	testing.expect_value(t, k.e.current.path, "[keys]")
	for binding in k.e.keymap.bindings {
		testing.expect(t, line_with(&k, strings.concatenate({binding.sequence, " "}, context.temp_allocator)) != "", binding.sequence)
	}
	testing.expect(t, strings.contains(line_with(&k, "g* "), "NORMAL"), line_with(&k, "g* "))
	testing.expect(t, strings.contains(line_with(&k, "gz "), "your map to"), line_with(&k, "gz "))

	// Enter on a key with a command writes that command.
	testkit.press(&k, "/^gF \r")
	testkit.press(&k, "\r")
	testing.expect(t, k.e.prompt.active)
	testing.expect_value(t, strings.trim_space(string(k.e.prompt.text[:])), "filter")
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, "[keys]")
	// A map of the person has no command to be written.
	testkit.press(&k, "/^gz \r")
	testkit.press(&k, "\r")
	testing.expect(t, !k.e.prompt.active)
}
