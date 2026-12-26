package ex_tests

import "core:testing"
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
