package provider_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
write_script :: proc(t: ^testing.T, dir, name, body: string) -> string {
	path := fmt.tprintf("%s/%s", dir, name)
	err := os.write_entire_file(path, transmute([]u8)body)
	testing.expectf(t, err == nil, "write script %s: %v", name, err)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	testing.expect(t, posix.chmod(cpath, {.IRUSR, .IWUSR, .IXUSR}) == .OK, "chmod +x")
	return path
}

@(private = "file")
consent_text :: proc(k: ^testkit.Kit) -> string {
	p := k.e.consent.plan
	if p == nil do return ""
	return string(rope.read(p, 0, make([]u8, rope.length(p), context.temp_allocator)))
}

@(test)
editable_cli_source_load_follow_parent_save_and_esc :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "provider-editable")
	defer testkit.discard(dir)

	target_file := fmt.tprintf("%s/notes.txt", dir)
	testkit.write(t, dir, "notes.txt", "first\nsecond\nthird\n")
	state_file := fmt.tprintf("%s/store.txt", dir)
	testkit.write(t, dir, "store.txt", "/1\tbuy milk\n/2\tship feature\n")

	script_body := fmt.tprintf(`#!/bin/sh
op="$1"
uri="$2"
case "$op" in
  load)
    printf '@tzt\nparent %s\nmessage todo ready\nfollow 0 %s 1\n---\n'
    cat %s
    ;;
  plan)
    input="$(cat)"
    if printf '%%s' "$input" | grep -q 'INVALID'; then
      printf 'invalid item\n' >&2
      exit 1
    fi
    printf 'save todo list\n'
    ;;
  save)
    cat > %s
    printf '@tzt\nparent %s\nmessage todo saved\n---\n'
    cat %s
    ;;
esac
`, dir, target_file, state_file, state_file, dir, state_file)
	script := write_script(t, dir, "todo-plugin.sh", script_body)

	// Configure via TZT_CONFIG: source directive + :open mapping with {file}.
	cfg_path := fmt.tprintf("%s/config", dir)
	testkit.write(t, dir, "config", fmt.tprintf("source todo %s\nmap NORMAL gt :open<Space>todo://list?{{file}}<CR>\n", script))
	os.set_env("TZT_CONFIG", cfg_path)
	defer os.unset_env("TZT_CONFIG")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testing.expectf(t, !k.e.message.error, "config load error: %s", k.e.message.text)

	testkit.open(&k, target_file)
	testkit.press(&k, "gt")
	testing.expectf(t, !k.e.message.error, "gt error: %s", k.e.message.text)
	testing.expect_value(t, k.e.current.path, fmt.tprintf("todo://list?%s", target_file))
	testing.expect_value(t, k.e.message.text, "todo ready")
	testing.expect(t, strings.contains(testkit.text(&k), "buy milk"))

	// Enter on line 0 follows @tzt follow directive -> opens notes.txt at line 1.
	testkit.press(&k, "\r")
	testing.expect_value(t, k.e.current.path, target_file)
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)

	// Re-open todo buffer, edit it, and verify failing plan reports stderr.
	testkit.press(&k, "gt")
	editor.insert(&k.e, 0, rope.length(k.e.current.text), "/1\tINVALID\n")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error)
	testing.expect(t, strings.contains(k.e.message.text, "invalid item"))

	// Valid edit -> plan consent -> y -> save + refresh.
	editor.insert(&k.e, 0, rope.length(k.e.current.text), "/1\tbuy oat milk\n")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.consent.active)
	testing.expect(t, strings.contains(consent_text(&k), "save todo list"))
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "store.txt"), "/1\tbuy oat milk\n")
	testing.expect_value(t, k.e.message.text, "todo saved")

	// Esc dismisses back to notes.txt.
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, target_file)

	// '-' follows @tzt parent directive -> opens dir.
	testkit.press(&k, "gt")
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, dir)
}

@(test)
plain_readonly_plugin_and_path_line_fallback :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "provider-plain")
	defer testkit.discard(dir)

	target := fmt.tprintf("%s/code.txt", dir)
	testkit.write(t, dir, "code.txt", "a\nb\nc\n")

	script := write_script(t, dir, "plain.sh", fmt.tprintf(`#!/bin/sh
printf '@tzt\nreadonly\n---\n%s:3: hit here\n'
`, target))

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	editor.run(&k.e, "source-config", fmt.tprintf("custom %s", script))
	testkit.open(&k, "custom://check")
	testing.expect(t, strings.contains(testkit.text(&k), "hit here"))

	// Read-only refuses :w, and any edit before it.
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error)
	testkit.press(&k, "dd")
	testing.expect(t, k.e.message.error)
	testing.expect(t, strings.contains(testkit.text(&k), "hit here"))

	// Enter falls back to path:line (1-based 3 -> 0-based 2).
	testkit.press(&k, "\r")
	testing.expect_value(t, k.e.current.path, target)
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 2)
}

@(test)
places_with_a_column :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "provider-column")
	defer testkit.discard(dir)
	testkit.write(t, dir, "code.txt", "first\n  é second\nlast\n")
	Case :: struct {
		follow, text: string, // after the path; follow is for the directive
		at:           [2]int,
	}
	cases := []Case {
		{"", ":2:5: error", {1, 4}},
		{"", ":2:4", {1, 2}}, // inside é
		{"", ":2:99 far", {1, 10}}, // on the last character
		{"", ":2:9223372036854775807: too much", {1, 10}},
		{"", ":2:0: none", {1, 0}},
		{"", ":2:", {1, 0}},
		{"", ":2", {1, 0}},
		{"", ":2: 5: text", {1, 0}},
		{"", ":2:3px", {1, 0}}, // from here on the number is text
		{"", ":2:3.5", {1, 0}},
		{"", ":2:3_000", {1, 0}},
		{"", ":2:3é", {1, 0}},
		{" 1 4", "", {1, 4}},
		{" 1", ":3:3", {1, 0}}, // what was said goes before what is seen
		{" 1 -2", "", {1, 0}},
		{" 1 x", "", {1, 0}},
		{" 9 2", "", {2, 2}},
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "@tzt\n")
	for c, i in cases do if c.follow != "" do fmt.sbprintf(&b, "follow %d %s/code.txt%s\n", i, dir, c.follow)
	strings.write_string(&b, "---\n")
	for c in cases do fmt.sbprintf(&b, "%s/code.txt%s\n", dir, c.text)
	testkit.write(t, dir, "output", strings.to_string(b))
	script := write_script(t, dir, "places.sh", fmt.tprintf("#!/bin/sh\ncat %s/output\n", dir))

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	editor.run(&k.e, "source-config", fmt.tprintf("custom %s", script))
	for c, i in cases {
		testkit.open(&k, "custom://check")
		editor.move(k.e.current, rope.line_start(k.e.current.text, i))
		testkit.press(&k, "\r")
		d := k.e.current
		testing.expectf(t, strings.has_suffix(d.path, "/code.txt"), "%v: %s", c, d.path)
		line := rope.line_of(d.text, d.view.cursor)
		at := [2]int{line, d.view.cursor - rope.line_start(d.text, line)}
		testing.expectf(t, at == c.at, "%v: at %v", c, at)
	}
}
