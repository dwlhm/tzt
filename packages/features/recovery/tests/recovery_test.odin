package recovery_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:disk"
import "tzt:editor"
import "tzt:features/recovery"
import "tzt:testkit"

@(test)
save_modified_writes_0600_recovery_files_only_for_unsaved_docs :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "recovery")
	defer testkit.discard(dir)

	state_home := fmt.tprintf("%s/state", dir)
	old_xdg := os.get_env("XDG_STATE_HOME", context.temp_allocator)
	os.set_env("XDG_STATE_HOME", state_home)
	defer {
		if old_xdg != "" do os.set_env("XDG_STATE_HOME", old_xdg)
		else do os.unset_env("XDG_STATE_HOME")
	}

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// Unmodified initial buffer produces no recovery files.
	testing.expect_value(t, recovery.save_modified(&k.e), 0)

	// Edit an unnamed buffer and a file-backed buffer.
	editor.insert(&k.e, 0, 0, "unsaved unnamed\n")
	file_path := fmt.tprintf("%s/note.txt", dir)
	testkit.write(t, dir, "note.txt", "before\n")
	testkit.open(&k, file_path)
	editor.insert(&k.e, 0, 0, "after ")

	count := recovery.save_modified(&k.e)
	testing.expect_value(t, count, 2)

	rec_dir := fmt.tprintf("%s/tzt/recovery", state_home)
	dir_info, dir_ok := disk.look(rec_dir)
	testing.expect(t, dir_ok)
	dir_mode := dir_info.st_mode & {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
	testing.expect_value(t, dir_mode, posix.mode_t{.IRUSR, .IWUSR, .IXUSR})

	// :recover opens the recovery directory listing both files.
	testkit.press(&k, ":recover\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, rec_dir)

	seen_unnamed := false
	seen_named := false
	for line in strings.split_lines(testkit.text(&k), context.temp_allocator) {
		name := strings.trim_space(line)
		if !strings.has_suffix(name, ".tzt") do continue
		tab := strings.index_byte(name, '\t')
		if tab >= 0 do name = name[tab + 1:]
		full := fmt.tprintf("%s/%s", rec_dir, name)
		info, ok := disk.look(full)
		testing.expect(t, ok)
		mode := info.st_mode & {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
		testing.expect_value(t, mode, posix.mode_t{.IRUSR, .IWUSR})
		data, rerr := os.read_entire_file(full, context.temp_allocator)
		testing.expect(t, rerr == nil)
		body := string(data)
		if strings.has_prefix(body, "# tzt-recovery [unnamed]\n") && strings.contains(body, "unsaved unnamed") {
			seen_unnamed = true
		}
		if strings.has_prefix(body, fmt.tprintf("# tzt-recovery %s\n", file_path)) && strings.contains(body, "after before") {
			seen_named = true
		}
	}
	testing.expect(t, seen_unnamed, "unnamed buffer recovered")
	testing.expect(t, seen_named, "named buffer recovered")
}

@(test)
persistent_undo_survives_reopen_and_ignores_external_change :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "persist-undo")
	defer testkit.discard(dir)

	state_home := fmt.tprintf("%s/state", dir)
	old_xdg := os.get_env("XDG_STATE_HOME", context.temp_allocator)
	os.set_env("XDG_STATE_HOME", state_home)
	defer {
		if old_xdg != "" do os.set_env("XDG_STATE_HOME", old_xdg)
		else do os.unset_env("XDG_STATE_HOME")
	}

	path := fmt.tprintf("%s/work.txt", dir)
	testkit.write(t, dir, "work.txt", "one\n")

	// Session 1: edit twice and save.
	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.open(&k, path)
		testkit.press(&k, "otwo\x1b")
		testkit.press(&k, "othree\x1b")
		testkit.press(&k, ":w\r")
		testing.expect(t, !k.e.message.error, k.e.message.text)
	}

	// Session 2: reopen and undo both edits from Session 1.
	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.open(&k, path)
		testing.expect_value(t, testkit.text(&k), "one\ntwo\nthree\n")
		testkit.press(&k, "u")
		testing.expect_value(t, testkit.text(&k), "one\ntwo\n")
		testkit.press(&k, "u")
		testing.expect_value(t, testkit.text(&k), "one\n")
	}

	// External modification invalidates persisted undo safely.
	testkit.write(t, dir, "work.txt", "external\n")
	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.open(&k, path)
		testing.expect_value(t, testkit.text(&k), "external\n")
		testkit.press(&k, "u")
		testing.expect_value(t, testkit.text(&k), "external\n")
	}
}
