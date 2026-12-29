package buffer_tests

// changes_since: anybody may ask what changed after the version they know.

import "base:runtime"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "tzt:buffer"
import "tzt:rope"

// LOG_MAX is the limit of the package.
@(private = "file")
LOG_MAX :: 512

@(private = "file")
content :: proc(text: ^rope.Node) -> string {
	return string(rope.read(text, 0, make([]u8, rope.length(text), context.temp_allocator)))
}

@(private = "file")
replace :: proc(b: ^buffer.Buffer, start, end: int, text: string) {
	node := rope.from_bytes(b.pool, transmute([]u8)text)
	defer rope.release(b.pool, node)
	assert(buffer.apply(b, b.version, {{start, end, node}}) == .None)
}

// fits tells whether a and b are the same before and behind the change.
@(private = "file")
fits :: proc(change: buffer.Change, a, b: []$T) -> bool {
	c := change
	if c.old_end == buffer.UNKNOWN do c.old_end = len(a)
	if c.first < 0 || c.first > min(c.old_end, c.new_end) || c.old_end > len(a) || c.new_end > len(b) do return false
	if len(a) - c.old_end != len(b) - c.new_end do return false
	for x, i in a[:c.first] do if x != b[i] do return false
	for x, i in a[c.old_end:] do if x != b[c.new_end + i] do return false
	return true
}

@(test)
everybody_is_told_what_changed_since :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	b: buffer.Buffer
	buffer.init(&b, &pool, rope.from_bytes(&pool, transmute([]u8)string("one\ntwo\nthree\n")))
	defer buffer.destroy(&b)

	_, _, ok := buffer.changes_since(&b, b.version)
	testing.expect(t, !ok, "nothing has changed yet")
	first := b.version
	replace(&b, 4, 7, "2\n2")
	second := b.version
	replace(&b, 0, 0, "zero\n")
	for _ in 0 ..< 2 { // asking takes nothing away
		lines, bytes, _ := buffer.changes_since(&b, first)
		testing.expect_value(t, lines, buffer.Change{0, 2, 4})
		testing.expect_value(t, bytes, buffer.Change{0, 7, 12})
		lines, bytes, _ = buffer.changes_since(&b, second)
		testing.expect_value(t, lines, buffer.Change{0, 0, 1})
		testing.expect_value(t, bytes, buffer.Change{0, 0, 5})
	}
	_, _, ok = buffer.changes_since(&b, b.version)
	testing.expect(t, !ok)
	// What take_change has taken is still told here.
	buffer.take_change(&b)
	_, _, ok = buffer.changes_since(&b, second)
	testing.expect(t, ok)
}

// Whatever happened, and however long ago: outside of what is told nothing
// changed. That goes for versions the log has long put together, too.
@(test)
the_log_never_says_too_little :: proc(t: ^testing.T) {
	PIECES := []string{"", "a", "\n", "b\n", "\nc", "漢"}
	for _ in 0 ..< 3 {
		defer free_all(context.temp_allocator)
		pool: rope.Pool
		rope.pool_init(&pool)
		defer rope.pool_destroy(&pool)
		b: buffer.Buffer
		buffer.init(&b, &pool, rope.from_bytes(&pool, transmute([]u8)string("1\n2\n3\n4\n5\n6")))
		defer buffer.destroy(&b)
		Known :: struct {
			version: u64,
			text:    string,
		}
		known := make([dynamic]Known, context.temp_allocator)
		for b.version < 3 * LOG_MAX {
			if b.version % 16 == 0 && (len(known) == 0 || known[len(known) - 1].version != b.version) do append(&known, Known{b.version, content(b.text)})
			size := rope.length(b.text)
			switch rand.int_max(10) {
			case 9:
				node := rope.from_bytes(&pool, transmute([]u8)rand.choice(PIECES))
				buffer.extend_at(&b, rand.int_max(size + 1), node)
				rope.release(&pool, node)
			case 0:
				buffer.undo(&b)
			case 1:
				buffer.redo(&b)
			case 2:
				node := rope.from_bytes(&pool, transmute([]u8)rand.choice(PIECES))
				buffer.extend(&b, node)
				rope.release(&pool, node)
			case 3:
				buffer.group_begin(&b)
			case 4:
				buffer.group_end(&b)
			case 5:
				version, text := b.version, content(b.text)
				buffer.keep_redo(&b)
				testing.expect(t, b.version == version && content(b.text) == text)
			case:
				start := rand.int_max(size + 1)
				replace(&b, start, min(start + rand.int_max(6), size), rand.choice(PIECES))
			}
		}
		now := content(b.text)
		for k in known {
			lines, bytes, _ := buffer.changes_since(&b, k.version)
			whole := fits(bytes, transmute([]u8)k.text, transmute([]u8)now)
			whole &&= fits(lines, strings.split(k.text, "\n", context.temp_allocator), strings.split(now, "\n", context.temp_allocator))
			if !testing.expectf(t, whole, "since %d: %v %v", k.version, lines, bytes) do return
		}
	}
}

@(test)
the_log_has_a_limit_and_stays_exact_for_the_last_steps :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	b: buffer.Buffer
	buffer.init(&b, &pool, rope.from_bytes(&pool, transmute([]u8)string("start\nend\n")))
	defer buffer.destroy(&b)
	replace(&b, 0, 5, "START")
	for _ in 0 ..< 5 * LOG_MAX {
		before := b.version
		at := rope.length(b.text)
		replace(&b, at, at, "x")
		_, bytes, _ := buffer.changes_since(&b, before)
		if !testing.expect_value(t, bytes, buffer.Change{at, at, at + 1}) do return
		testing.expect(t, len(b.log) <= LOG_MAX)
	}
	// Half the log is always told apart.
	at := rope.length(b.text) - LOG_MAX / 2
	_, bytes, _ := buffer.changes_since(&b, b.version - LOG_MAX / 2)
	testing.expect_value(t, bytes, buffer.Change{at, at, at + LOG_MAX / 2})
	// Of an older one only the start of the changes is known.
	for version in ([]u64{0, 1, 700}) {
		lines: buffer.Change
		lines, bytes, _ = buffer.changes_since(&b, version)
		testing.expect_value(t, lines, buffer.Change{0, buffer.UNKNOWN, 3})
		testing.expect_value(t, bytes, buffer.Change{0, buffer.UNKNOWN, 10 + 5 * LOG_MAX})
	}
}

@(private = "file")
Counted :: struct {
	inner: runtime.Allocator,
	count: int,
}

@(test)
typing_does_not_allocate_once_the_log_is_full :: proc(t: ^testing.T) {
	counted := Counted{inner = context.allocator}
	context.allocator = {proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
		c := (^Counted)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			c.count += 1
		}
		return c.inner.procedure(c.inner.data, mode, size, alignment, old, old_size, loc)
	}, &counted}
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	b: buffer.Buffer
	buffer.init(&b, &pool, rope.from_bytes(&pool, transmute([]u8)string("one\ntwo\n")))
	defer buffer.destroy(&b)
	buffer.group_begin(&b) // as Insert mode does
	type_and_erase :: proc(b: ^buffer.Buffer, times: int) {
		for _ in 0 ..< times {
			replace(b, 3, 3, "x")
			replace(b, 3, 4, "")
		}
	}
	type_and_erase(&b, LOG_MAX)
	testing.expect(t, counted.count > 0)
	before := counted.count
	type_and_erase(&b, 3 * LOG_MAX)
	testing.expect_value(t, counted.count, before)
}
