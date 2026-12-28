package rope_tests

import "core:math/rand"
import "core:mem"
import "core:slice"
import "core:testing"
import rope "tzt:rope"

@(private = "file")
Snapshot :: struct {
	root: ^rope.Node,
	copy: []u8,
}

@(private = "file")
random_text :: proc(buf: []u8) -> []u8 {
	size := rand.int_max(8) if rand.int_max(40) > 0 else rand.int_max(len(buf))
	for &c in buf[:size] do c = '\n' if rand.int_max(100) == 0 else 'a' + u8(rand.int_max(26))
	return buf[:size]
}

@(private = "file")
expect_same :: proc(t: ^testing.T, root: ^rope.Node, want: []u8, loc := #caller_location) -> bool {
	got := make([]u8, rope.length(root))
	defer delete(got)
	return testing.expect(t, slice.equal(rope.read(root, 0, got), want), "text differs from the plain array", loc = loc)
}

@(private = "file")
expect_lines :: proc(t: ^testing.T, root: ^rope.Node, want: []u8) {
	line, start := 0, 0
	for i in 0 ..= len(want) {
		if i < len(want) && want[i] != '\n' do continue
		testing.expect_value(t, rope.line_start(root, line), start)
		testing.expect_value(t, rope.line_end(root, line), i)
		testing.expect_value(t, rope.line_of(root, start), line)
		testing.expect_value(t, rope.line_of(root, i), line)
		wanted := rope.Line{line, start, i}
		for offset in ([]int{start, (start + i) / 2, i}) do testing.expect_value(t, rope.line_at(root, offset), wanted)
		testing.expect_value(t, rope.line_numbered(root, line), wanted)
		if i < len(want) do testing.expect_value(t, rope.line_after(root, wanted).start, i + 1)
		if line > 0 do testing.expect_value(t, rope.line_after(root, rope.line_numbered(root, line - 1)), wanted)
		line, start = line + 1, i + 1
	}
	testing.expect_value(t, rope.line_count(root), line)
	testing.expect_value(t, rope.ends_line(root), len(want) > 0 && want[len(want) - 1] == '\n')
}

// Every random edit is mirrored in a plain array, and old roots must keep
// the text they had.
@(test)
random_edits_match_a_plain_array :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	{
		pool: rope.Pool
		rope.pool_init(&pool, mem.tracking_allocator(&tracker))
		defer rope.pool_destroy(&pool)

		plain: [dynamic]u8
		defer delete(plain)
		root: ^rope.Node
		snapshots: [8]Snapshot
		buf: [5 * rope.LEAF_MAX]u8
		large :: 40 * rope.LEAF_MAX // enough leaves for a tree worth balancing

		for i in 0 ..< 15_000 {
			size := len(plain)
			start := rand.int_max(size + 1)
			reach := 40 if size < large else 4 * rope.LEAF_MAX
			end := min(size, start + rand.int_max(reach))
			if size < large && rand.int_max(3) > 0 do end = start
			text := random_text(buf[:])

			next := rope.replace(&pool, root, start, end, text)
			rope.release(&pool, root)
			root = next
			remove_range(&plain, start, end)
			inject_at(&plain, start, ..text)

			if i % 101 != 0 do continue
			s := &snapshots[rand.int_max(len(snapshots))]
			if !expect_same(t, root, plain[:]) || !expect_same(t, s.root, s.copy) do break
			expect_lines(t, root, plain[:])
			rope.release(&pool, s.root)
			delete(s.copy)
			s^ = {rope.retain(root), slice.clone(plain[:])}
		}
		rope.release(&pool, root)
		for s in snapshots {
			rope.release(&pool, s.root)
			delete(s.copy)
		}
	}
	testing.expect_value(t, len(tracker.allocation_map), 0)
	testing.expect_value(t, len(tracker.bad_free_array), 0)
}

@(test)
empty_text_has_one_line :: proc(t: ^testing.T) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	expect_lines(t, nil, nil)

	one := rope.from_bytes(&pool, {'x'})
	none := rope.replace(&pool, one, 0, 1, nil)
	testing.expect(t, none == nil, "deleting everything gives the empty text")
	rope.release(&pool, one)
}

// The same text in pieces of any size gives the same tree content, and a tree
// that is balanced enough to edit.
@(test)
builder_takes_pieces_of_any_size :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	pool: rope.Pool
	rope.pool_init(&pool, mem.tracking_allocator(&tracker))

	text := make([]u8, 21 * rope.LEAF_MAX + 1)
	defer delete(text)
	for &c, i in text do c = '\n' if i % 61 == 0 else 'a' + u8(i % 26)

	b: rope.Builder
	rope.builder_init(&b, &pool)
	testing.expect(t, rope.builder_finish(&b) == nil, "nothing appended is the empty text")
	rope.builder_append(&b, nil)
	testing.expect(t, rope.builder_finish(&b) == nil, "an empty piece adds nothing")

	leaf :: rope.LEAF_MAX
	for size in ([]int{1, leaf - 1, leaf, leaf + 1, 2 * leaf, 7 * leaf, 7 * leaf + 5, 16 * leaf, len(text)}) {
		for piece in ([]int{1, 1000, leaf - 1, leaf, leaf + 1, 64 * 1024, len(text)}) {
			for at := 0; at < size; at += piece do rope.builder_append(&b, text[at:min(at + piece, size)])
			root := rope.builder_finish(&b)
			expect_same(t, root, text[:size])
			expect_lines(t, root, text[:size])
			leaves := (size + leaf - 1) / leaf
			widest := int(1) << uint(root.height)
			testing.expectf(t, widest <= 4 * leaves, "%d leaves in a tree of height %d", leaves, root.height)

			edited := rope.replace(&pool, root, size / 2, size / 2, {'x'})
			testing.expect_value(t, rope.length(edited), size + 1)
			rope.release(&pool, edited)
			rope.release(&pool, root)
		}
	}
	rope.pool_destroy(&pool)
	testing.expect_value(t, len(tracker.allocation_map), 0)
	testing.expect_value(t, len(tracker.bad_free_array), 0)
}

@(test)
editing_allocates_nothing_once_warm :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	pool: rope.Pool
	rope.pool_init(&pool, mem.tracking_allocator(&tracker))

	text := make([]u8, 100 * rope.LEAF_MAX)
	defer delete(text)
	slice.fill(text, 'a')
	root := rope.from_bytes(&pool, text)

	edit_round :: proc(pool: ^rope.Pool, root: ^rope.Node) -> ^rope.Node {
		root := root
		middle :: 50 * rope.LEAF_MAX
		typing :: 3 * rope.LEAF_MAX
		for i in 0 ..< typing {
			typed := rope.replace(pool, root, middle + i, middle + i, {'x'})
			rope.release(pool, root)
			root = typed
		}
		erased := rope.replace(pool, root, middle, middle + typing, nil)
		rope.release(pool, root)
		return erased
	}
	root = edit_round(&pool, root)
	before := tracker.total_allocation_count
	root = edit_round(&pool, root)
	testing.expect_value(t, tracker.total_allocation_count, before)

	rope.release(&pool, root)
	rope.pool_destroy(&pool)
}
