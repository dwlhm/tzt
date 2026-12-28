package testkit

// A whole editor without a terminal: press keys, look at text and screen.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:features/all"
import "tzt:keys"
import "tzt:rope"

Kit :: struct {
	e:        editor.Editor,
	features: all.All,
	decoder:  keys.Decoder,
}

start :: proc(k: ^Kit, rows := 24, columns := 80) {
	// Without it, tests would write to the recovery files, sessions and recent
	// files of the person who runs them.
	assert(os.get_env("XDG_STATE_HOME", context.temp_allocator) != "", "testkit: XDG_STATE_HOME is not set, see test.sh")
	ok := editor.init(&k.e)
	assert(ok)
	k.features = all.add(&k.e)
	editor.set_size(&k.e, rows, columns)
}

stop :: proc(k: ^Kit) {
	press(k, "") // jobs may still need the features
	all.remove(k.features)
	editor.destroy(&k.e)
	keys.destroy(&k.decoder)
}

// send presses the keys the terminal would send as these bytes, without
// waiting for jobs.
send :: proc(k: ^Kit, bytes: string) {
	keys.feed(&k.decoder, transmute([]u8)bytes)
	for key in keys.next(&k.decoder, settle = true) do editor.press(&k.e, key)
}

// press is send, and then waits until nothing runs any more.
press :: proc(k: ^Kit, bytes: string) {
	send(k, bytes)
	for k.e.jobs.running > 0 do editor.collect(&k.e, wait = true)
}

// wait_until lets jobs, processes, watchers and timers go on until done says
// so. It returns false when that takes too long.
wait_until :: proc(k: ^Kit, done: proc(k: ^Kit) -> bool, limit := 10 * time.Second) -> bool {
	begin := time.tick_now()
	for !done(k) {
		left := limit - time.tick_since(begin)
		if left <= 0 do return false
		pause := i32(left / time.Millisecond) + 1
		if timer := editor.timeout_ms(&k.e); timer >= 0 do pause = min(pause, timer)
		poll := posix.pollfd{fd = k.e.jobs.wake[0], events = {.IN}}
		posix.poll(&poll, 1, pause)
		editor.collect(&k.e)
		editor.tick(&k.e)
	}
	return true
}

open :: proc(k: ^Kit, path: string) {
	editor.open(&k.e, path)
	press(k, "")
}

// put makes text the whole content of the new document, cursor at the start.
put :: proc(k: ^Kit, text: string) {
	d := k.e.current
	editor.insert(&k.e, 0, rope.length(d.text), text)
	editor.move(d, 0)
}

text :: proc(k: ^Kit) -> string {
	root := k.e.current.text
	return string(rope.read(root, 0, make([]u8, rope.length(root), context.temp_allocator)))
}

// row returns what the screen shows in row, without trailing spaces.
row :: proc(k: ^Kit, row: int) -> string {
	editor.draw(&k.e)
	s := &k.e.display
	b := strings.builder_make(context.temp_allocator)
	for &cell in s.next[row * s.columns:(row + 1) * s.columns] do strings.write_bytes(&b, cell.text[:cell.size])
	return strings.trim_right_space(strings.to_string(b))
}

// scratch makes an empty directory that belongs to this test alone and points
// tzt's trash into it.
scratch :: proc(t: ^testing.T, name: string) -> string {
	base := os.get_env("TMPDIR", context.temp_allocator)
	dir := fmt.tprintf("%s/tzt-%d-%s", strings.trim_suffix(base, "/"), posix.getpid(), name)
	testing.expect(t, os.make_directory_all(dir) == nil, "scratch directory")
	real := posix.realpath(strings.clone_to_cstring(dir, context.temp_allocator))
	defer posix.free(rawptr(real))
	os.set_env("XDG_STATE_HOME", fmt.tprintf("%s-state", dir))
	return strings.clone_from(real, context.temp_allocator)
}

discard :: proc(dir: string) {
	os.remove_all(dir)
	os.remove_all(fmt.tprintf("%s-state", dir))
}

write :: proc(t: ^testing.T, dir, name, content: string) {
	err := os.write_entire_file(fmt.tprintf("%s/%s", dir, name), transmute([]u8)content)
	testing.expectf(t, err == nil, "write %s: %v", name, err)
}

// content returns what is on disk, or "<none>".
content :: proc(dir, name: string) -> string {
	data, err := os.read_entire_file(fmt.tprintf("%s/%s", dir, name), context.temp_allocator)
	return string(data) if err == nil else "<none>"
}
