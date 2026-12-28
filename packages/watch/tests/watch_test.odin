package watch_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:disk"
import "tzt:jobs"
import "tzt:testkit"
import "tzt:watch"

@(private = "file")
Seen :: struct {
	q:     jobs.Queue,
	w:     watch.Watcher,
	count: map[string]int,
	last:  map[string]watch.Look,
}

@(private = "file")
start :: proc(t: ^testing.T, s: ^Seen) {
	testing.expect(t, jobs.init(&s.q))
	watch.init(&s.w, &s.q, s, proc(data: rawptr, path: string, look: watch.Look) {
		s := (^Seen)(data)
		if path not_in s.count do s.count[strings.clone(path, context.temp_allocator)] = 0
		s.count[path] += 1
		key := path
		for known in s.count do if known == path do key = known
		s.last[key] = look
	})
}

@(private = "file")
stop :: proc(s: ^Seen) {
	watch.stop(&s.w)
	jobs.finish(&s.q)
	jobs.destroy(&s.q)
	delete(s.count)
	delete(s.last)
}

// collect takes in what is reported within limit.
@(private = "file")
collect :: proc(s: ^Seen, limit: time.Duration) {
	poll := posix.pollfd{fd = s.q.wake[0], events = {.IN}}
	posix.poll(&poll, 1, i32(limit / time.Millisecond))
	jobs.collect(&s.q)
}

// expect waits for the next report of path.
@(private = "file")
expect :: proc(t: ^testing.T, s: ^Seen, path: string, exists: bool, loc := #caller_location) -> watch.Look {
	before := s.count[path]
	begin := time.tick_now()
	for s.count[path] == before && time.tick_since(begin) < 5 * time.Second do collect(s, 100 * time.Millisecond)
	testing.expect(t, s.count[path] > before, "nothing was reported", loc = loc)
	testing.expect_value(t, s.last[path].exists, exists, loc)
	testing.expect_value(t, s.last[path].problem, posix.Errno.NONE, loc)
	return s.last[path]
}

@(private = "file")
expect_quiet :: proc(t: ^testing.T, s: ^Seen, path: string, loc := #caller_location) {
	before := s.count[path]
	begin := time.tick_now()
	for time.tick_since(begin) < 200 * time.Millisecond do collect(s, 50 * time.Millisecond)
	testing.expect_value(t, s.count[path], before, loc)
}

@(private = "file")
append_to :: proc(t: ^testing.T, path, text: string) {
	fd := posix.open(disk.c_path(path), {.WRONLY, .APPEND})
	testing.expect(t, fd >= 0 && disk.write_all(fd, transmute([]u8)text))
	posix.close(fd)
}

@(private = "file")
rename :: proc(t: ^testing.T, from, to: string) {
	testing.expect(t, posix.rename(disk.c_path(from), disk.c_path(to)) == 0)
}

@(test)
every_way_a_file_changes :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "watch-file")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "one")
	path := fmt.tprintf("%s/a", dir)
	other := fmt.tprintf("%s/b", dir)
	s: Seen
	start(t, &s)
	defer stop(&s)
	testing.expect_value(t, s.q.jobs, nil) // no thread without a path
	testing.expect(t, watch.add(&s.w, path))
	testing.expect(t, watch.add(&s.w, path))
	testing.expect(t, !watch.add(&s.w, "relative/path"))
	testing.expect_value(t, s.q.running, 0)

	first := expect(t, &s, path, true)
	testing.expect_value(t, first.identity.size, 3)
	append_to(t, path, " two")
	written := expect(t, &s, path, true)
	testing.expect_value(t, written.identity.size, 7)
	testing.expect_value(t, written.identity.inode, first.identity.inode)

	// Replaced as editors and git do it, more than once.
	for text in ([]string{"three", "fourth"}) {
		testkit.write(t, dir, "b", text)
		rename(t, other, path)
		replaced := expect(t, &s, path, true)
		testing.expect_value(t, replaced.identity.size, posix.off_t(len(text)))
	}
	append_to(t, path, "!") // the new file is watched too
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 7)
	testing.expect(t, posix.truncate(disk.c_path(path), 2) == .OK)
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 2)

	posix.unlink(disk.c_path(path))
	expect(t, &s, path, false)
	testkit.write(t, dir, "a", "back")
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 4)
	rename(t, path, other)
	expect(t, &s, path, false)
	rename(t, other, path)
	expect(t, &s, path, true)

	// What changes nothing is not news: other files, permissions.
	testkit.write(t, dir, "c", "other")
	posix.chmod(disk.c_path(path), {.IRUSR, .IWUSR})
	expect_quiet(t, &s, path)

	watch.remove(&s.w, path)
	watch.remove(&s.w, path)
	append_to(t, path, "unseen")
	expect_quiet(t, &s, path)
	testing.expect(t, watch.add(&s.w, path))
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 10)
}

@(test)
a_burst_is_reported_once :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "watch-burst")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "")
	path := fmt.tprintf("%s/a", dir)
	s: Seen
	start(t, &s)
	defer stop(&s)
	watch.add(&s.w, path)
	expect(t, &s, path, true)
	before := s.count[path]
	for _ in 0 ..< 500 do append_to(t, path, "x")
	begin := time.tick_now()
	for s.last[path].identity.size < 500 && time.tick_since(begin) < 5 * time.Second do collect(&s, 100 * time.Millisecond)
	testing.expect_value(t, s.last[path].identity.size, 500)
	reports := s.count[path] - before
	testing.expectf(t, reports <= 4, "%d reports", reports)
	expect_quiet(t, &s, path)
}

@(test)
directories_come_and_go :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "watch-dirs")
	defer testkit.discard(dir)
	deep := fmt.tprintf("%s/x/y", dir)
	path := fmt.tprintf("%s/z", deep)
	s: Seen
	start(t, &s)
	defer stop(&s)
	watch.add(&s.w, path)
	expect(t, &s, path, false)

	testing.expect(t, os.make_directory_all(deep) == nil)
	time.sleep(100 * time.Millisecond)
	testkit.write(t, deep, "z", "1")
	expect(t, &s, path, true)
	os.remove_all(fmt.tprintf("%s/x", dir))
	expect(t, &s, path, false)

	// All at once this time.
	testing.expect(t, os.make_directory_all(deep) == nil)
	testkit.write(t, deep, "z", "22")
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 2)

	// The directory is swapped for another one with the same name.
	next := fmt.tprintf("%s/x/next", dir)
	testing.expect(t, os.make_directory_all(next) == nil)
	testkit.write(t, next, "z", "333")
	rename(t, deep, fmt.tprintf("%s/x/old", dir))
	rename(t, next, deep)
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 3)
	append_to(t, path, "4")
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 4)
}

@(test)
a_link_is_followed :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "watch-link")
	defer testkit.discard(dir)
	there := fmt.tprintf("%s/there", dir)
	testing.expect(t, os.make_directory_all(there) == nil)
	testkit.write(t, there, "real", "1")
	testkit.write(t, dir, "plain", "4444")
	path, file := fmt.tprintf("%s/link", dir), fmt.tprintf("%s/real", there)
	testing.expect(t, posix.symlink(disk.c_path(file), disk.c_path(path)) == .OK)
	s: Seen
	start(t, &s)
	defer stop(&s)
	watch.add(&s.w, path)
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 1)
	testkit.write(t, there, "new", "22")
	rename(t, fmt.tprintf("%s/new", there), file)
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 2)
	posix.unlink(disk.c_path(file))
	expect(t, &s, path, false)
	testkit.write(t, there, "real", "333")
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 3)
	posix.unlink(disk.c_path(path))
	testing.expect(t, posix.symlink(disk.c_path(fmt.tprintf("%s/plain", dir)), disk.c_path(path)) == .OK)
	testing.expect_value(t, expect(t, &s, path, true).identity.size, 4)
}

// Reports that are already on their way do not reach an owner that stopped.
@(test)
stopping_is_final_and_leaves_nothing_open :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "watch-stop")
	defer testkit.discard(dir)
	open_descriptors :: proc() -> (count: int) {
		for fd in 0 ..< 256 do if posix.fcntl(posix.FD(fd), .GETFD) >= 0 do count += 1
		return
	}
	before := open_descriptors()
	for round in 0 ..< 10 {
		s: Seen
		start(t, &s)
		paths: [40]string
		for &path, i in paths {
			name := fmt.tprintf("f%d", i)
			testkit.write(t, dir, name, "x")
			path = fmt.tprintf("%s/%s", dir, name)
			watch.add(&s.w, path)
			if i % 3 == 0 do watch.remove(&s.w, path)
		}
		time.sleep(time.Duration(round) * time.Millisecond)
		watch.stop(&s.w)
		watch.stop(&s.w)
		jobs.finish(&s.q)
		testing.expect_value(t, len(s.count), 0)
		stop(&s)
	}
	testing.expect_value(t, open_descriptors(), before)
}
