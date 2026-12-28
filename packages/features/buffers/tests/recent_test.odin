package buffers_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "tzt:disk"
import "tzt:testkit"

@(private = "file")
expect_recent :: proc(t: ^testing.T, k: ^testkit.Kit, dir: string, names: ..string, loc := #caller_location) {
	testkit.press(k, ":recent\r")
	testing.expectf(t, !k.e.message.error, "%s", k.e.message.text, loc = loc)
	paths := make([dynamic]string, context.temp_allocator)
	for name in names do append(&paths, fmt.tprintf("%s/%s", dir, name))
	testing.expect_value(t, testkit.text(k), strings.join(paths[:], "\n", context.temp_allocator), loc)
}

@(test)
recent_files_outlive_the_session :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "recent")
	defer testkit.discard(dir)
	for name in ([]string{"a", "b", "c"}) do testkit.write(t, dir, name, "1\n2\n")
	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.press(&k, ":recent\r")
		testing.expect(t, k.e.message.error)
		testing.expect_value(t, k.e.message.text, "No recent files yet")

		// A directory and a file that does not exist are not remembered; one
		// that was made by saving it is.
		testkit.open(&k, dir)
		testkit.open(&k, fmt.tprintf("%s/a", dir))
		testkit.open(&k, fmt.tprintf("%s/b", dir))
		testkit.open(&k, fmt.tprintf("%s/a", dir))
		testkit.open(&k, fmt.tprintf("%s/new", dir))
		expect_recent(t, &k, dir, "b", "a")
		testkit.open(&k, fmt.tprintf("%s/new", dir))
		testkit.put(&k, "x\n")
		testkit.press(&k, ":w\r")
		expect_recent(t, &k, dir, "new", "b", "a")
		testkit.press(&k, "\x1b")
		testing.expect(t, k.e.current.path != "[recent]", "Esc closes it")
	}
	info: posix.stat_t
	testing.expect(t, posix.stat(disk.c_path(disk.state_dir("recent")), &info) == .OK)
	testing.expect_value(t, info.st_mode & {.IRGRP, .IROTH, .IWGRP, .IWOTH}, posix.mode_t{})

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	os.remove(fmt.tprintf("%s/new", dir))
	expect_recent(t, &k, dir, "b", "a")
	testkit.press(&k, "j\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/a", dir))
	// Opening a file from disk puts it first.
	expect_recent(t, &k, dir, "a", "b")
}

@(test)
a_damaged_file_is_no_problem :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "recent-damaged")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "")
	file := disk.state_dir("recent")
	os.make_directory_all(disk.state_dir(""))
	damaged := fmt.tprintf("\x00\xff\n\n../relative\n%s/a\n%s/gone\n%s", dir, dir, strings.repeat("x", 100_000, context.temp_allocator))
	testing.expect(t, os.write_entire_file(file, transmute([]u8)damaged) == nil)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	expect_recent(t, &k, dir, "a")
}

@(test)
what_cannot_be_written_is_said_once :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "recent-refused")
	defer testkit.discard(dir)
	for name in ([]string{"a", "b"}) do testkit.write(t, dir, name, "")
	// A file where the directory should be.
	os.set_env("XDG_STATE_HOME", fmt.tprintf("%s/a", dir))
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a", dir))
	testing.expect(t, k.e.message.error && strings.has_prefix(k.e.message.text, "Recent files are not remembered: "), k.e.message.text)
	testkit.open(&k, fmt.tprintf("%s/b", dir))
	testing.expect(t, !k.e.message.error, k.e.message.text)
}

@(test)
no_opened_file_is_lost_between_two_editors :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "recent-two")
	defer testkit.discard(dir)
	for i in 0 ..< 60 do testkit.write(t, dir, fmt.tprintf("f%d", i), "")
	kits: [2]testkit.Kit
	for &k in kits do testkit.start(&k)
	// Both write at the same time, neither waits for the other.
	for i in 0 ..< 60 do testkit.send(&kits[i % 2], fmt.tprintf(":e %s/f%d\r", dir, i))
	for &k in kits do testkit.press(&k, "")
	testkit.press(&kits[0], ":recent\r")
	testing.expect_value(t, strings.count(testkit.text(&kits[0]), "\n"), 59)
	for &k in kits do testkit.stop(&k)
}

@(test)
only_the_newest_are_kept :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "recent-many")
	defer testkit.discard(dir)
	os.make_directory_all(disk.state_dir(""))
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200 do fmt.sbprintf(&b, "/none/%d\n", i)
	testing.expect(t, os.write_entire_file(disk.state_dir("recent"), b.buf[:]) == nil)
	testkit.write(t, dir, "a", "")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a", dir))
	kept, err := os.read_entire_file(disk.state_dir("recent"), context.temp_allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, strings.count(string(kept), "\n"), 200)
	testing.expect(t, strings.has_prefix(string(kept), fmt.tprintf("%s/a\n/none/0\n", dir)))
	testing.expect(t, strings.has_suffix(string(kept), "/none/198\n"))
}

@(test)
one_at_a_time_holds_the_lock :: proc(t: ^testing.T) {
	Shared :: struct {
		path:  string,
		count: int, // only by who holds the lock
	}
	dir := testkit.scratch(t, "recent-lock")
	defer testkit.discard(dir)
	shared := Shared {
		path = fmt.tprintf("%s/lock", dir),
	}
	threads: [4]^thread.Thread
	for &other in threads do other = thread.create_and_start_with_poly_data(&shared, proc(shared: ^Shared) {
		for _ in 0 ..< 200 {
			held, problem := disk.lock(shared.path)
			assert(problem == "")
			count := sync.atomic_load(&shared.count)
			thread.yield()
			sync.atomic_store(&shared.count, count + 1)
			disk.unlock(held)
		}
	})
	for other in threads {
		thread.join(other)
		thread.destroy(other)
	}
	testing.expect_value(t, shared.count, 800)
	_, problem := disk.lock(fmt.tprintf("%s/none/lock", dir))
	testing.expect(t, problem != "")
	delete(problem)
}
