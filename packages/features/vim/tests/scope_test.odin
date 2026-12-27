package vim_tests

import "core:strings"
import "core:testing"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
set_doc_path :: proc(k: ^testkit.Kit, path: string) {
	delete(k.e.current.path)
	k.e.current.path = strings.clone(path)
}

@(test)
function_object_braces :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	src := "first :: proc(x: int) -> int {\n\tif x > 0 {\n\t\ts := \"not a } brace\"\n\t\treturn x\n\t}\n\treturn 0\n}\n\nsecond :: proc() {\n\treturn\n}\n"
	testkit.put(&k, src)
	set_doc_path(&k, "sample.odin")

	// Cursor inside nested `if`: dif deletes the whole function body, keeping header & closing brace.
	testkit.press(&k, "jjj")
	testkit.press(&k, "dif")
	testing.expect_value(t, testkit.text(&k), "first :: proc(x: int) -> int {\n}\n\nsecond :: proc() {\n\treturn\n}\n")

	// Undo, then daf deletes the entire first function.
	testkit.press(&k, "u")
	testkit.press(&k, "daf")
	testing.expect_value(t, testkit.text(&k), "\nsecond :: proc() {\n\treturn\n}\n")
}

@(test)
function_object_indent_python :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	src := "def alpha(x):\n    y = x + 1\n    # comment\n    return y\n\ndef beta():\n    return 2\n"
	testkit.put(&k, src)
	set_doc_path(&k, "sample.py")

	// Cursor inside alpha body: dif removes body lines only.
	testkit.press(&k, "j")
	testkit.press(&k, "dif")
	testing.expect_value(t, testkit.text(&k), "def alpha(x):\n\ndef beta():\n    return 2\n")

	// Undo, then daf removes entire alpha function.
	testkit.press(&k, "u")
	testkit.press(&k, "daf")
	testing.expect_value(t, testkit.text(&k), "\ndef beta():\n    return 2\n")
}

@(test)
argument_object_handles_nested_and_strings :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "foo(bar(1, 2), \"a, b\", third)\n")
	set_doc_path(&k, "sample.odin")

	// Inside first argument `bar(1, 2)` (cursor on 'b'): daa removes it + trailing comma & space.
	testkit.press(&k, "fb")
	testkit.press(&k, "daa")
	testing.expect_value(t, testkit.text(&k), "foo(\"a, b\", third)\n")

	// Inside string argument `"a, b"`: cia replaces just the argument, keeping comma.
	testkit.press(&k, "f\"cia99\x1b")
	testing.expect_value(t, testkit.text(&k), "foo(99, third)\n")

	// Inside last argument `third`: daa removes preceding comma & space + `third`.
	testkit.press(&k, "ftdaa")
	testing.expect_value(t, testkit.text(&k), "foo(99)\n")
}

@(test)
function_jump_forward_and_backward :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	src := "a :: proc() {\n\tx := 1\n}\n\nb :: proc() {\n\ty := 2\n}\n\nc :: proc() {\n\tz := 3\n}\n"
	testkit.put(&k, src)
	set_doc_path(&k, "sample.odin")

	testkit.press(&k, "]f")
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 4)

	testkit.press(&k, "]f")
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 8)

	testkit.press(&k, "2[f")
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 0)
}
