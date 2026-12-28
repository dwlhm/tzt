package ex_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(test)
substitute_current_line :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "foo foo\nfoo\n")
	testkit.press(&k, ":s/foo/bar/\r")
	testing.expect(t, testkit.text(&k) == "bar foo\nfoo\n")
	testing.expect(t, k.e.message.text == "1 substitutions on 1 lines")
}

@(test)
substitute_global_flag :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "foo foo foo\n")
	testkit.press(&k, ":s/foo/bar/g\r")
	testing.expect(t, testkit.text(&k) == "bar bar bar\n")
	testing.expect(t, k.e.message.text == "3 substitutions on 1 lines")
}

@(test)
substitute_whole_buffer :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "foo baz\nhello foo\nfoo\n")
	testkit.press(&k, ":%s/foo/bar/g\r")
	testing.expect(t, testkit.text(&k) == "bar baz\nhello bar\nbar\n")
	testing.expect(t, k.e.message.text == "3 substitutions on 3 lines")
}

@(test)
substitute_case_insensitive :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "Foo fOO foo\n")
	testkit.press(&k, ":%s/foo/bar/gi\r")
	testing.expect(t, testkit.text(&k) == "bar bar bar\n")
}

@(test)
substitute_escaped_delimiter :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "a/b/c\n")
	testkit.press(&k, `:s/a\/b/x/g` + "\r")
	testing.expect(t, testkit.text(&k) == "x/c\n")
}

@(test)
substitute_undo_is_one_step :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "foo one\nfoo two\nfoo three\n")
	testkit.press(&k, ":%s/foo/bar/g\r")
	testing.expect(t, testkit.text(&k) == "bar one\nbar two\nbar three\n")
	testkit.press(&k, "u")
	testing.expect(t, testkit.text(&k) == "foo one\nfoo two\nfoo three\n")
}

@(test)
substitute_pattern_not_found :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "hello\n")
	testkit.press(&k, ":%s/zzz/x/g\r")
	testing.expect(t, k.e.message.error)
	testing.expect(t, k.e.message.text == "Pattern not found: zzz")
	testing.expect(t, testkit.text(&k) == "hello\n")
}

@(test)
substitute_bad_syntax :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "hello\n")
	testkit.press(&k, ":s\r")
	testing.expect(t, k.e.message.error)
	testing.expect(t, testkit.text(&k) == "hello\n")
}

@(private = "file")
Substitution :: struct {
	before, command, after: string,
}

@(private = "file")
expect_substitutions :: proc(t: ^testing.T, cases: []Substitution, loc := #caller_location) {
	for c in cases {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)

		testkit.put(&k, c.before)
		testkit.press(&k, fmt.tprintf(":%s\r", c.command))
		testing.expectf(t, !k.e.message.error, "%s: %s", c.command, k.e.message.text, loc = loc)
		got := testkit.text(&k)
		testing.expectf(t, got == c.after, "%s on %q: %q, not %q", c.command, c.before, got, c.after, loc = loc)
	}
}

@(test)
substitute_expressions :: proc(t: ^testing.T) {
	expect_substitutions(t, {
		{"a1 b22 c333\n", `%s/\d+/N/g`, "aN bN cN\n"},
		{"foo foo\nx foo\n", `%s/^foo/bar/g`, "bar foo\nx foo\n"},
		{"foo foo\nfoo x\n", `%s/foo$/bar/g`, "foo bar\nfoo x\n"},
		{"cat dog cow\n", `s/cat|cow/pet/g`, "pet dog pet\n"},
		{"abc DEF ghi\n", `s/[a-z]+/x/g`, "x DEF x\n"},
		{"abc DEF ghi\n", `s/[a-z]+/x/gi`, "x x x\n"},
		{"cat concat cat\n", `s/\bcat/x/g`, "x concat x\n"},
		{"a.b axb\n", `s/a\.b/x/g`, "x axb\n"},
		{"aéb\n", `s/a.b/x/`, "x\n"},
		{"éé e\n", `s/é+/x/`, "x e\n"},
		// Up to the end of the line and never over it.
		{"one two\nthree\n", `%s/o.*$/x/`, "x\nthree\n"},
		{"one\ntwo\n", `%s/$/;/`, "one;\ntwo;\n"},
		{"\n", `s/^/x/`, "x\n"},
		// An empty match does not touch the one before.
		{"baac\n", `s/a*/-/g`, "-b-c-\n"},
	})
}

// What core:text/regex reads differently from what was typed.
@(test)
substitute_expression_corrections :: proc(t: ^testing.T) {
	expect_substitutions(t, {
		{"1234567\n", `s/\d{1,3}/x/`, "x4567\n"},
		{"1234567\n", `s/\d{0,3}/x/`, "x4567\n"},
		{"1234567\n", `s/\d{2}/x/g`, "xxx7\n"},
		{"1234567\n", `s/\d{2,}/x/g`, "x\n"},
		{"ababab ab\n", `s/(ab){2,3}/x/g`, "x ab\n"},
		{"aaaaaaa\n", `s/a{1,2}{3}/x/`, "xa\n"},
		{"x#yy z\n", `s/#y+/-/`, "x- z\n"},
		{"abc\n", `s/[^a]|b/x/g`, "axx\n"},
		{"abcdefghijkl\n", `s/(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)/x/`, "xl\n"},
	})
}

@(test)
substitute_replacement :: proc(t: ^testing.T) {
	expect_substitutions(t, {
		{"a1 b22\n", `s/\d+/<&>/g`, "a<1> b<22>\n"},
		{"foo\n", `s/foo/&&/`, "foofoo\n"},
		{"Foo foo\n", `s/foo/[&]/gi`, "[Foo] [foo]\n"},
		{"foo\n", `s/foo/a \& b/`, "a & b\n"},
		{"foo\n", `s/foo/\\&/`, `\foo` + "\n"},
		{"foo\n", `s/foo/a\/b/`, "a/b\n"},
	})
}

@(test)
substitute_delimiters :: proc(t: ^testing.T) {
	expect_substitutions(t, {
		{"a/b\n", `s#a/b#x#`, "x\n"},
		// Escaped, they are text and not operators again.
		{"a a|b\n", `s|a\|b|x|`, "a x\n"},
		{`a\ b` + "\n", `s/\\/-/`, "a- b\n"},
	})
}

@(test)
substitute_invalid_expression :: proc(t: ^testing.T) {
	Case :: struct {
		pattern, problem: string,
	}
	for c in ([]Case {
		{`[foo`, "[ without ]"},
		{`foo[]`, "empty []"},
		{`(foo`, "( without )"},
		{`a|(`, "( without )"},
		{`foo)hello`, ") without ("},
		{`hello{`, "{ without }"},
		{`{2}`, "nothing to repeat before {"},
		{`hello\`, `nothing after \`},
		{`*hello`, "misplaced operator or bad repeat count"},
		{`l{3,2}`, "misplaced operator or bad repeat count"},
		{`l{x}`, "misplaced operator or bad repeat count"},
		{`((l{1000}){1000}){1000}`, "too large"},
		{`l{99999999999999999999}`, "too large"},
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)

		testkit.put(&k, "hello\n")
		testkit.press(&k, fmt.tprintf(":%%s/%s", c.pattern))
		// A backslash at the end would escape the delimiter.
		if !strings.has_suffix(c.pattern, `\`) do testkit.press(&k, "/x/")
		testkit.press(&k, "\r")
		testing.expect(t, k.e.message.error, c.pattern)
		testing.expect_value(t, k.e.message.text, fmt.tprintf("Bad pattern %s: %s", c.pattern, c.problem))
		testing.expect_value(t, testkit.text(&k), "hello\n")
	}
}

@(test)
substitute_leaves_hidden_margin_alone :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "ex-margin")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a1", "")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, dir)
	before := testkit.text(&k)
	testkit.press(&k, `:%s/\d+/2/g` + "\r")
	after, _ := strings.replace_all(before, "a1", "a2", context.temp_allocator)
	testing.expect(t, before != after)
	testing.expect_value(t, testkit.text(&k), after)
}

@(test)
substitute_refuses_expression_on_huge_line :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, strings.repeat("a", 1024 * 1024 + 1, context.temp_allocator))
	testkit.press(&k, ":s/a+/x/\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.message.text, "Line 1 is too long for an expression; nothing was changed")
}

@(private = "file")
expect_completion :: proc(t: ^testing.T, k: ^testkit.Kit, typed, completed: string, loc := #caller_location) {
	testkit.press(k, fmt.tprintf(":%s\t", typed))
	testing.expect_value(t, string(k.e.prompt.text[:]), completed, loc = loc)
	testing.expect(t, k.e.prompt.active, loc = loc)
	testkit.press(k, "\x1b")
}

@(test)
complete_commands :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	noop := editor.Command{description = "nothing", run = proc(_: ^editor.Editor, _: rawptr, _: string, _: bool) {}}
	for name in ([]string{"zeta-one", "zeta-other", "zulu", "yé", "yè"}) do editor.add_command(&k.e, name, noop)

	expect_completion(t, &k, "zu", "zulu")
	expect_completion(t, &k, "ze", "zeta-o")
	expect_completion(t, &k, "zeta-o", "zeta-o")
	expect_completion(t, &k, "zeta-on", "zeta-one")
	expect_completion(t, &k, "z", "z")
	expect_completion(t, &k, "  zu", "  zulu")
	expect_completion(t, &k, "nothing-like-it", "nothing-like-it")
	expect_completion(t, &k, "", "")
	// é and è share their first byte, which alone is no character.
	expect_completion(t, &k, "y", "y")

	// The completed text is what Enter runs.
	testkit.press(&k, ":zu\t\r")
	testing.expect(t, !k.e.message.error)
}

@(test)
complete_paths :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "ex-complete")
	defer testkit.discard(dir)
	testing.expect(t, os.make_directory(fmt.tprintf("%s/sub", dir)) == nil)
	testing.expect(t, os.make_directory(fmt.tprintf("%s/empty", dir)) == nil)
	testing.expect(t, os.symlink("sub", fmt.tprintf("%s/link", dir)) == nil)
	for name in ([]string{"alpha.txt", "report-1", "report-2", "with space", ".hidden", "sub/inner"}) {
		testkit.write(t, dir, name, "")
	}

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	Case :: struct {
		typed, completed: string,
	}
	for command in ([]string{"e", "edit", "w", "write", "wq", "x", "sp", "split", "vsp", "vsplit", "e!"}) {
		for c in ([]Case {
			{"al", "alpha.txt"},
			{"rep", "report-"},
			{"report-", "report-"},
			{"su", "sub/"},
			{"li", "link/"},
			{"sub/", "sub/inner"},
			{"with", "with space"},
			{"with s", "with space"},
			{".h", ".hidden"},
			{"empty/", "empty/"},
			{"nope", "nope"},
			{"nope/x", "nope/x"},
			{"", ""}, // several, and nothing in common
		}) {
			typed := fmt.tprintf("%s %s/%s", command, dir, c.typed)
			expect_completion(t, &k, typed, fmt.tprintf("%s %s/%s", command, dir, c.completed))
		}
	}
	// This command takes no path.
	typed := fmt.tprintf("q %s/al", dir)
	expect_completion(t, &k, typed, typed)

	// A prompt that completes nothing ignores Tab, also after one that does.
	testkit.press(&k, "/al\t")
	testing.expect_value(t, string(k.e.prompt.text[:]), "al")
}

@(test)
substitute_many_matches_and_sparse_matches :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// 20,000 matches across 4,000 lines (5 per line) packed via rope.Builder.
	line := "aa bb aa cc aa dd aa ee aa\n"
	expected_line := "XX bb XX cc XX dd XX ee XX\n"
	text := strings.repeat(line, 4000, context.temp_allocator)
	expected := strings.repeat(expected_line, 4000, context.temp_allocator)

	testkit.put(&k, text)
	testkit.press(&k, ":%s/aa/XX/g\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.message.text, "20000 substitutions on 4000 lines")
	testing.expect_value(t, testkit.text(&k), expected)

	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), text)

	// Sparse matches separated by > 2 * LEAF_MAX unchanged bytes.
	gap := strings.repeat("unchanged line content here\n", 400, context.temp_allocator)
	sparse := fmt.tprintf("hit\n%shit\n", gap)
	sparse_expected := fmt.tprintf("HIT\n%sHIT\n", gap)
	testkit.put(&k, sparse)
	testkit.press(&k, ":%s/hit/HIT/g\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.message.text, "2 substitutions on 2 lines")
	testing.expect_value(t, testkit.text(&k), sparse_expected)
}

@(test)
shell_output_read_and_filter :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// :!cmd opens dismissable [shell] scratch buffer.
	testkit.put(&k, "original\n")
	orig := k.e.current
	testkit.press(&k, ":!printf 'hello shell\\n'\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, "[shell]")
	testing.expect_value(t, testkit.text(&k), "hello shell\n")

	// Esc dismisses [shell] back to original document.
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current, orig)

	// :r !cmd inserts stdout below the current line as one undo step.
	testkit.press(&k, ":r !printf 'added\\n'\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.text(&k), "original\nadded\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "original\n")

	// !ip pipes paragraph through sort; u undoes it atomically.
	testkit.put(&k, "cherry\napple\nbanana\n")
	testkit.press(&k, "!ipsort\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.text(&k), "apple\nbanana\ncherry\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "cherry\napple\nbanana\n")

	// Visual ! filters selected lines; failing command leaves buffer untouched.
	testkit.press(&k, "Vj!tr a-z A-Z\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.text(&k), "CHERRY\nAPPLE\nbanana\n")

	testkit.press(&k, "!!false\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, testkit.text(&k), "CHERRY\nAPPLE\nbanana\n")
}
