package buffer_tests

import "core:math/rand"
import "core:strings"
import "core:testing"
import "tzt:buffer"
import "tzt:rope"

@(private = "file")
content :: proc(text: ^rope.Node) -> string {
	return string(rope.read(text, 0, make([]u8, rope.length(text), context.temp_allocator)))
}

@(private = "file")
extend :: proc(b: ^buffer.Buffer, text: string) {
	node := rope.from_bytes(b.pool, transmute([]u8)text)
	defer rope.release(b.pool, node)
	buffer.extend(b, node)
}

// expect_change checks what take_change says against the two texts.
@(private = "file")
expect_change :: proc(t: ^testing.T, before: string, b: ^buffer.Buffer) -> bool {
	old := strings.split(before, "\n", context.temp_allocator)
	new := strings.split(content(b.text), "\n", context.temp_allocator)
	c, ok := buffer.take_change(b)
	if !ok do return testing.expect(t, len(old) == len(new))
	fits := c.first >= 0 && c.first <= c.old_end && c.first <= c.new_end && c.old_end <= len(old) && c.new_end <= len(new)
	fits &&= len(old) - c.old_end == len(new) - c.new_end
	if !testing.expectf(t, fits, "%v does not fit %d and %d lines", c, len(old), len(new)) do return false
	for line, i in old[:c.first] do if !testing.expectf(t, line == new[i], "line %d before %v", i, c) do return false
	for line, i in old[c.old_end:] do if !testing.expectf(t, line == new[c.new_end + i], "line %d after %v", i, c) do return false
	return true
}

@(test)
a_change_names_the_lines_that_differ :: proc(t: ^testing.T) {
	Case :: struct {
		start, end: int,
		text:       string,
		change:     buffer.Change,
	}
	for c in ([]Case {
		{0, 0, "x", {0, 1, 1}},
		{1, 1, "\n", {0, 1, 2}},
		{2, 4, "", {1, 2, 1}}, // a whole line goes: the next is untouched
		{2, 2, "new\n", {1, 1, 2}},
		{3, 3, "\n", {1, 2, 3}},
		{5, 7, "", {2, 4, 3}},
		{0, 8, "", {0, 4, 0}},
	}) {
		pool: rope.Pool
		rope.pool_init(&pool)
		defer rope.pool_destroy(&pool)
		b: buffer.Buffer
		buffer.init(&b, &pool, rope.from_bytes(&pool, transmute([]u8)string("a\nb\nc\nd\n")))
		defer buffer.destroy(&b)
		with := rope.from_bytes(&pool, transmute([]u8)c.text)
		defer rope.release(&pool, with)
		_, any := buffer.take_change(&b)
		testing.expect(t, !any)
		testing.expect_value(t, buffer.apply(&b, b.version, {{c.start, c.end, with}}), buffer.Error.None)
		got, _ := buffer.take_change(&b)
		testing.expect_value(t, got, c.change)
		buffer.undo(&b)
		back, _ := buffer.take_change(&b)
		testing.expect_value(t, back, buffer.Change{c.change.first, c.change.new_end, c.change.old_end})
	}
}

@(test)
changes_add_up_over_any_history :: proc(t: ^testing.T) {
	PIECES := []string{"", "a", "\n", "b\n", "\nc", "d\n\ne\n", "漢"}
	for _ in 0 ..< 300 {
		defer free_all(context.temp_allocator)
		pool: rope.Pool
		rope.pool_init(&pool)
		defer rope.pool_destroy(&pool)
		b: buffer.Buffer
		buffer.init(&b, &pool, rope.from_bytes(&pool, transmute([]u8)string("1\n2\n3\n4\n5\n6")))
		defer buffer.destroy(&b)
		for _ in 0 ..< 12 {
			before := content(b.text)
			for _ in 0 ..< 1 + rand.int_max(4) {
				size := rope.length(b.text)
				switch rand.int_max(8) {
				case 0:
					buffer.undo(&b)
				case 1:
					buffer.redo(&b)
				case 2:
					extend(&b, rand.choice(PIECES))
				case 3:
					buffer.group_begin(&b)
				case 4:
					buffer.group_end(&b)
				case:
					with := rope.from_bytes(&pool, transmute([]u8)rand.choice(PIECES))
					defer rope.release(&pool, with)
					first := rand.int_max(size + 1)
					middle := first + rand.int_max(min(size - first, 4) + 1)
					last := middle + rand.int_max(min(size - middle, 6) + 1)
					buffer.apply(&b, b.version, {{first, middle, with}, {last, last, with}})
				}
			}
			if !expect_change(t, before, &b) do return
		}
	}
}

@(test)
extending_is_not_a_step_of_the_history :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	b: buffer.Buffer
	buffer.init(&b, &pool, nil)
	defer buffer.destroy(&b)

	extend(&b, "one\n")
	extend(&b, "")
	testing.expect_value(t, b.state, 0)
	testing.expect_value(t, b.version, 1)
	testing.expect_value(t, buffer.undo_len(&b), 0)

	x := rope.from_bytes(&pool, {'x'})
	defer rope.release(&pool, x)
	buffer.apply(&b, b.version, {{0, 0, x}})
	typed := b.state
	extend(&b, "two\n")
	buffer.group_begin(&b)
	buffer.apply(&b, b.version, {{1, 1, x}})
	extend(&b, "three\n")
	buffer.apply(&b, b.version, {{2, 2, x}})
	buffer.group_end(&b)
	extend(&b, "four\n")
	testing.expect_value(t, content(b.text), "xxxone\ntwo\nthree\nfour\n")
	testing.expect_value(t, buffer.undo_len(&b), 2)

	// Undo takes back what was typed and nothing that arrived.
	buffer.undo(&b)
	testing.expect_value(t, content(b.text), "xone\ntwo\nthree\nfour\n")
	testing.expect_value(t, b.state, typed)
	extend(&b, "five\n")
	buffer.undo(&b)
	testing.expect_value(t, content(b.text), "one\ntwo\nthree\nfour\nfive\n")
	testing.expect_value(t, b.state, 0)
	extend(&b, "six\n")
	buffer.redo(&b)
	buffer.redo(&b)
	testing.expect_value(t, content(b.text), "xxxone\ntwo\nthree\nfour\nfive\nsix\n")
}
