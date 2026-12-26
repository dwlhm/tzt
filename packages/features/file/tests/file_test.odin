package file_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
stat :: proc(dir, name: string) -> (info: posix.stat_t) {
	posix.stat(fmt.ctprintf("%s/%s", dir, name), &info)
	return
}

@(private = "file")
no_leftovers :: proc(t: ^testing.T, dir: string, want: int, loc := #caller_location) {
	entries, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
	testing.expect_value(t, len(entries), want, loc)
}

@(test)
bytes_survive_a_round_trip :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "roundtrip")
	defer testkit.discard(dir)
	texts := []string{"", "\n", "no break at the end", "a\r\nb\r\n", "\xff\xfe\x00bad utf-8\xc3\n", "\n\n\n", strings.repeat("long ", 200_000, context.temp_allocator)}
	for text, i in texts {
		name := fmt.tprintf("f%d", i)
		testkit.write(t, dir, name, text)
		k: testkit.Kit
		testkit.start(&k)
		testkit.open(&k, fmt.tprintf("%s/%s", dir, name))
		testing.expect(t, testkit.text(&k) == text)
		testkit.row(&k, 0)
		testkit.press(&k, "ix\x1b") // change it and take the change back
		testkit.press(&k, "u:w\r")
		testing.expectf(t, testkit.content(dir, name) == text, "%q changed on disk", text[:min(len(text), 20)])
		testing.expect(t, !k.e.message.error, k.e.message.text)
		testkit.stop(&k)
	}
	no_leftovers(t, dir, len(texts))
}

@(test)
saving_keeps_mode_and_link :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "mode")
	defer testkit.discard(dir)
	testkit.write(t, dir, "real.sh", "one\n")
	posix.chmod(fmt.ctprintf("%s/real.sh", dir), posix.S_IRWXU + {.IRGRP})
	posix.symlink("real.sh", fmt.ctprintf("%s/link", dir))
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/link", dir))
	testkit.press(&k, "x:w\r")
	testing.expect_value(t, testkit.content(dir, "real.sh"), "ne\n")
	testing.expect(t, stat(dir, "real.sh").st_mode & (posix.S_IRWXU + posix.S_IRWXG + posix.S_IRWXO) == posix.S_IRWXU + {.IRGRP}, "mode changed")
	info: posix.stat_t
	posix.lstat(fmt.ctprintf("%s/link", dir), &info)
	testing.expect(t, posix.S_ISLNK(info.st_mode), "the link was replaced")
	no_leftovers(t, dir, 2)
}

@(test)
changes_from_outside_are_not_overwritten :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "outside")
	defer testkit.discard(dir)
	testkit.write(t, dir, "f", "one\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/f", dir))
	testkit.press(&k, "x")
	testkit.write(t, dir, "f", "from another program\n")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "changed outside"), k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "f"), "from another program\n")
	testing.expect(t, editor.modified(k.e.current))
	testkit.press(&k, ":q\r")
	testing.expect(t, !k.e.quit, "quit would lose the change")
	testkit.press(&k, ":w!\r")
	testing.expect_value(t, testkit.content(dir, "f"), "ne\n")
	os.remove(fmt.tprintf("%s/f", dir))
	testkit.press(&k, "x:w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "removed outside"), k.e.message.text)
	testkit.press(&k, ":w!\r:q\r")
	testing.expect(t, k.e.quit)
}

@(test)
failures_leave_the_file_alone :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "failures")
	defer testkit.discard(dir)
	testkit.write(t, dir, "f", "one\n")
	testkit.write(t, dir, "secret", "x\n")
	testkit.write(t, dir, "twin", "twin\n")
	posix.link(fmt.ctprintf("%s/twin", dir), fmt.ctprintf("%s/twin2", dir))
	posix.mkfifo(fmt.ctprintf("%s/pipe", dir), posix.S_IRWXU)
	posix.chmod(fmt.ctprintf("%s/secret", dir), {})
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for name in ([]string{"pipe", "secret"}) {
		testkit.open(&k, fmt.tprintf("%s/%s", dir, name))
		testing.expectf(t, k.e.message.error && k.e.current.path == "", "%s: %s", name, k.e.message.text)
	}
	testkit.open(&k, fmt.tprintf("%s/twin", dir))
	testkit.press(&k, "x:w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "hard links"), k.e.message.text)
	testkit.press(&k, "u")

	testkit.open(&k, fmt.tprintf("%s/f", dir))
	testkit.press(&k, "x")
	posix.chmod(fmt.ctprintf("%s", dir), {.IRUSR, .IXUSR})
	testkit.press(&k, ":w\r")
	posix.chmod(fmt.ctprintf("%s", dir), posix.S_IRWXU)
	testing.expect(t, k.e.message.error, "a directory that cannot be written")
	testing.expect_value(t, testkit.content(dir, "f"), "one\n")
	testing.expect(t, editor.modified(k.e.current))
	no_leftovers(t, dir, 5)
}

@(test)
new_files :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "new")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error)
	testkit.press(&k, fmt.tprintf("ihello\x1b"))
	testkit.press(&k, fmt.tprintf(":w %s/a.txt\r", dir))
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "a.txt"), "hello\n")
	testing.expect(t, !editor.modified(k.e.current))
	testkit.press(&k, fmt.tprintf(":e %s/sub/../b.txt\r", dir))
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/b.txt", dir))
	testing.expect(t, strings.contains(k.e.message.text, "new file"), k.e.message.text)
	testkit.press(&k, "\x1e")
	testkit.press(&k, "x:wq\r")
	testing.expect_value(t, testkit.content(dir, "a.txt"), "hell\n")
	testing.expect(t, k.e.quit)
}

// Keys typed while a file is still being opened belong to that file.
@(test)
typing_ahead_keeps_its_order :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "ahead")
	defer testkit.discard(dir)
	testkit.write(t, dir, "f", "one two\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	editor.open(&k.e, fmt.tprintf("%s/f", dir))
	testkit.send(&k, "dwx")
	testing.expect_value(t, testkit.text(&k), "")
	testkit.press(&k, "")
	testing.expect_value(t, testkit.text(&k), "wo\n")
}

@(test)
save_as_named_document :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "saveas")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "one\n")
	testkit.write(t, dir, "exists.txt", "keep\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/a.txt", dir))
	testkit.press(&k, "ix\x1b")

	// new path
	testkit.press(&k, fmt.tprintf(":w %s/b.txt\r", dir))
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/b.txt", dir))
	testing.expect_value(t, testkit.content(dir, "b.txt"), "xone\n")
	testing.expect_value(t, testkit.content(dir, "a.txt"), "one\n")
	testing.expect(t, !editor.modified(k.e.current))

	// existing file refused without !
	testkit.press(&k, "iy\x1b")
	testkit.press(&k, fmt.tprintf(":w %s/exists.txt\r", dir))
	testing.expect(t, k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "exists.txt"), "keep\n")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/b.txt", dir))
	testing.expect(t, editor.modified(k.e.current))

	// original path still works after failed save-as (source_state preserved)
	testkit.press(&k, ":w\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "b.txt"), "yxone\n")

	// :w! existing overwrites
	testkit.press(&k, "iz\x1b")
	testkit.press(&k, fmt.tprintf(":w! %s/exists.txt\r", dir))
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "exists.txt"), "zyxone\n")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/exists.txt", dir))
}

@(test)
save_as_already_open_refused :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "saveas-open")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "a\n")
	testkit.write(t, dir, "b.txt", "b\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/a.txt", dir))
	testkit.open(&k, fmt.tprintf("%s/b.txt", dir))
	testkit.press(&k, fmt.tprintf(":w %s/a.txt\r", dir))
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "already open"), k.e.message.text)
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/b.txt", dir))
}

@(test)
save_as_then_quit :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "saveas-quit")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "one\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/a.txt", dir))
	testkit.press(&k, "ix\x1b")
	testkit.press(&k, fmt.tprintf(":wq %s/new.txt\r", dir))
	testing.expect(t, k.e.quit)
	testing.expect_value(t, testkit.content(dir, "new.txt"), "xone\n")
	testing.expect_value(t, testkit.content(dir, "a.txt"), "one\n")
}
