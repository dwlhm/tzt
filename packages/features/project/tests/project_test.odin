package project_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
chdir :: proc(path: string) {
	posix.chdir(strings.clone_to_cstring(path, context.temp_allocator))
}

@(private = "file")
setup_tree :: proc(t: ^testing.T, name: string) -> (dir, old_cwd: string) {
	old, err := os.get_working_directory(context.temp_allocator)
	testing.expect(t, err == nil)
	dir = testkit.scratch(t, name)
	for sub in ([]string{"src", ".git", "build", "node_modules", ".ruff_cache"}) {
		os.make_directory(fmt.tprintf("%s/%s", dir, sub))
	}
	testkit.write(t, dir, "README.md", "# Project\nsee main for details\n")
	testkit.write(t, dir, "src/main.odin", "package main\nalpha := 1\nneedle here\nfourth\n")
	testkit.write(t, dir, "src/util.odin", "package main\nhelper :: proc() {}\nneedle there\n")
	testkit.write(t, dir, ".git/config", "needle in git\n")
	testkit.write(t, dir, "build/out.txt", "needle in build\n")
	testkit.write(t, dir, "node_modules/mod.js", "needle in node_modules\n")
	testkit.write(t, dir, ".ruff_cache/cache.txt", "needle in ruff_cache\n")
	testkit.write(t, dir, "src/blob.bin", "hdr\x00needle in binary\n")
	testkit.write(t, dir, ".gitignore", "build\nnode_modules\n.ruff_cache\n.gitignore\n")

	chdir(dir)
	return dir, old
}

@(test)
find_lists_files_skips_ignored_dirs_and_follows :: proc(t: ^testing.T) {
	dir, old_cwd := setup_tree(t, "find")
	defer chdir(old_cwd)
	defer testkit.discard(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// :find without query lists all non-ignored files sorted.
	testkit.press(&k, ":find\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, "[find]")

	got := testkit.text(&k)
	lines := strings.split_lines(got, context.temp_allocator)
	testing.expect_value(t, len(lines), 4)
	testing.expect_value(t, lines[0], "README.md")
	testing.expect_value(t, lines[1], "src/blob.bin")
	testing.expect_value(t, lines[2], "src/main.odin")
	testing.expect_value(t, lines[3], "src/util.odin")

	// :find with query filters files, and Enter opens the selected file.
	testkit.press(&k, ":find util\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.text(&k), "src/util.odin")

	testkit.press(&k, "\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/src/util.odin", dir))
	testing.expect(t, strings.contains(testkit.text(&k), "helper :: proc()"))
}

@(test)
grep_finds_lines_skips_binary_and_jumps_to_line :: proc(t: ^testing.T) {
	dir, old_cwd := setup_tree(t, "grep")
	defer chdir(old_cwd)
	defer testkit.discard(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.press(&k, ":grep needle\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, "[grep]")

	got := testkit.text(&k)
	lines := strings.split_lines(got, context.temp_allocator)
	testing.expect_value(t, len(lines), 2)
	testing.expect_value(t, lines[0], "src/main.odin:3: needle here")
	testing.expect_value(t, lines[1], "src/util.odin:3: needle there")

	// Press Enter on line 1 -> opens src/main.odin at 0-based line 2 (1-based line 3).
	testkit.press(&k, "gg\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/src/main.odin", dir))
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 2)

	// Re-open [grep] and follow line 2 -> opens src/util.odin at line 2.
	testkit.press(&k, ":b [grep]\r")
	testkit.press(&k, "ggj\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/src/util.odin", dir))
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 2)
}

@(test)
find_and_grep_no_matches_and_invalid_input :: proc(t: ^testing.T) {
	dir, old_cwd := setup_tree(t, "nomatch")
	defer chdir(old_cwd)
	defer testkit.discard(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.press(&k, ":find zzz_not_here\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.current.path, "")

	testkit.press(&k, ":grep zzz_not_here\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.current.path, "")

	testkit.press(&k, ":grep\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.current.path, "")
}

@(test)
grep_can_be_cancelled_with_escape :: proc(t: ^testing.T) {
	dir, old_cwd := setup_tree(t, "cancel")
	defer chdir(old_cwd)
	defer testkit.discard(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// Start async job without waiting, then cancel immediately via Escape.
	testkit.send(&k, ":grep needle\r")
	if k.e.hold.active {
		testkit.send(&k, "\x1b")
		testing.expect(t, !k.e.hold.active)
		testing.expect_value(t, k.e.message.text, "Cancelled")
	}
	testkit.press(&k, "")
	if k.e.message.text == "Cancelled" {
		testing.expect_value(t, k.e.current.path, "")
	}
}

@(test)
editable_grep_buffer_replaces_across_files_with_consent :: proc(t: ^testing.T) {
	dir, old_cwd := setup_tree(t, "grep-replace")
	defer chdir(old_cwd)
	defer testkit.discard(dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.press(&k, ":grep needle\r")
	testing.expect_value(t, k.e.current.path, "[grep]")

	// Replace across all matched lines in [grep] using :%s, then :w.
	testkit.press(&k, ":%s/needle/PINNACLE/g\r")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.consent.active, "editing [grep] must preview plan before touching disk")

	// Confirm with 'y' and verify both files updated on disk.
	testkit.press(&k, "y")
	testing.expect(t, !k.e.consent.active)
	testing.expect(t, strings.contains(testkit.content(dir, "src/main.odin"), "PINNACLE here"))
	testing.expect(t, strings.contains(testkit.content(dir, "src/util.odin"), "PINNACLE there"))
}

@(test)
interactive_fuzzy_picker_filters_navigates_and_opens :: proc(t: ^testing.T) {
	dir, old_cwd := setup_tree(t, "pick")
	defer chdir(old_cwd)
	defer testkit.discard(dir)

	k: testkit.Kit
	testkit.start(&k, 16, 60)
	defer testkit.stop(&k)

	// Ctrl-p opens the fuzzy picker popup with all 4 non-ignored files.
	testkit.press(&k, "\x10")
	testing.expect(t, k.e.prompt.active)
	testing.expect(t, k.e.popup.active)
	testing.expect_value(t, len(k.e.popup.items), 4)

	// Typing "smn" fuzzy-matches "src/main.odin".
	testkit.press(&k, "smn")
	testing.expect(t, len(k.e.popup.items) >= 1)
	testing.expect_value(t, k.e.popup.items[0], "src/main.odin")

	// Render the popup without crashing, then press Enter to open it.
	editor.draw(&k.e)
	testkit.press(&k, "\r")
	testing.expect(t, !k.e.prompt.active)
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/src/main.odin", dir))

	// Opening picker again and pressing Escape closes cleanly without leaks.
	testkit.press(&k, ":pick\r")
	testing.expect(t, k.e.popup.active)
	testkit.press(&k, "\x0e\x1b") // Ctrl-n then Escape
	testing.expect(t, !k.e.popup.active)
}
