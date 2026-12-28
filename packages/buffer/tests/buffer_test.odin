package buffer_tests

import "core:testing"
import "tzt:buffer"
import "tzt:rope"

@(private = "file")
expect_text :: proc(t: ^testing.T, b: ^buffer.Buffer, want: string, loc := #caller_location) {
	buf: [256]u8
	testing.expect_value(t, string(rope.read(b.text, 0, buf[:])), want, loc)
}

@(private = "file")
insert :: proc(b: ^buffer.Buffer, at: int, text: string) {
	node := rope.from_bytes(b.pool, transmute([]u8)text)
	defer rope.release(b.pool, node)
	assert(buffer.apply(b, b.version, {{at, at, node}}) == .None)
}

@(test)
forgotten_steps_do_not_come_back :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	b: buffer.Buffer
	buffer.init(&b, &pool, nil)
	defer buffer.destroy(&b)

	insert(&b, 0, "one")
	insert(&b, 3, " two")
	more := rope.from_bytes(&pool, transmute([]u8)string("!"))
	defer rope.release(&pool, more)
	buffer.extend(&b, more)
	buffer.undo(&b)
	state := b.state
	buffer.forget_steps(&b)
	_, undone := buffer.undo(&b)
	_, redone := buffer.redo(&b)
	testing.expect(t, !undone && !redone)
	expect_text(t, &b, "one!")
	testing.expect_value(t, b.state, state)

	insert(&b, 0, "x")
	buffer.undo(&b)
	expect_text(t, &b, "one!")
}

@(test)
history_and_refusals :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	b: buffer.Buffer
	buffer.init(&b, &pool, nil)
	defer buffer.destroy(&b)

	insert(&b, 0, "one two")
	saved := b.state
	testing.expect_value(t, buffer.apply(&b, b.version, {{0, 3, nil}, {4, 7, nil}}), buffer.Error.None)
	expect_text(t, &b, " ")
	testing.expect(t, b.state != saved)

	at, ok := buffer.undo(&b)
	testing.expect(t, ok && at == 0)
	expect_text(t, &b, "one two")
	testing.expect_value(t, b.state, saved)

	old := b.version - 1
	testing.expect_value(t, buffer.apply(&b, old, {{0, 1, nil}}), buffer.Error.Stale)
	testing.expect_value(t, buffer.apply(&b, b.version, {{0, 3, nil}, {2, 4, nil}}), buffer.Error.Overlap)
	testing.expect_value(t, buffer.apply(&b, b.version, {{0, 1, nil}, {5, 99, nil}}), buffer.Error.Out_Of_Range)
	expect_text(t, &b, "one two")

	_, ok = buffer.redo(&b)
	testing.expect(t, ok)
	expect_text(t, &b, " ")

	buffer.group_begin(&b)
	insert(&b, 0, "a")
	insert(&b, 1, "b")
	insert(&b, 2, "c")
	buffer.group_end(&b)
	expect_text(t, &b, "abc ")
	_, ok = buffer.undo(&b)
	expect_text(t, &b, " ")
	insert(&b, 0, "z")
	_, ok = buffer.redo(&b)
	testing.expect(t, !ok, "a new change ends the redo history")
}
