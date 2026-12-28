package rope

// Persistent text: every edit returns a new root and leaves the old one
// intact, so a snapshot is one retained pointer and undo is an old root.
//
// Ownership: a ^Node returned by this package is owned by the caller and is
// given back with release(). Parameters are borrowed. Reference counts and
// the pool are not atomic: one thread owns a pool and every tree in it.
// Another thread may read a tree while the owner keeps a reference to it.

import "base:intrinsics"
import "core:bytes"
import "core:mem"
import "core:simd"

// A leaf is 4080 bytes, not 4096: Odin's heap allocator asks malloc for 15
// bytes more than the size (padding and a pointer to the block), and macOS
// would round 4111 up to 4608.
LEAF_MAX :: 4080 - size_of(Node)

#assert(size_of(Leaf) == 4080)

Node :: struct {
	refs:      int,
	bytes:     int,
	newlines:  int,
	height:    int, // 0: a Leaf, else an Inner
	next_free: ^Node, // while the node waits in a Pool
}

@(private)
Leaf :: struct {
	using node: Node,
	data:       [LEAF_MAX]u8,
}

@(private)
Inner :: struct {
	using node:  Node,
	left, right: ^Node,
}

// Pool recycles freed nodes, so editing stops allocating once it is warm.
Pool :: struct {
	leaves:    ^Node,
	inners:    ^Node,
	allocator: mem.Allocator,
}

pool_init :: proc(p: ^Pool, allocator := context.allocator) {
	p^ = {allocator = allocator}
}

// pool_destroy frees the recycled nodes. Trees still referenced are not freed.
pool_destroy :: proc(p: ^Pool) {
	for n := _pop(&p.leaves); n != nil; n = _pop(&p.leaves) do mem.free_with_size(n, size_of(Leaf), p.allocator)
	for n := _pop(&p.inners); n != nil; n = _pop(&p.inners) do mem.free_with_size(n, size_of(Inner), p.allocator)
}

// from_bytes builds a tree over a copy of text. The empty text is nil.
from_bytes :: proc(p: ^Pool, text: []u8) -> ^Node {
	if len(text) == 0 do return nil
	if len(text) <= LEAF_MAX do return _leaf(p, text)
	leaves := (len(text) + LEAF_MAX - 1) / LEAF_MAX
	at := min(leaves / 2 * LEAF_MAX, len(text))
	return _inner(p, from_bytes(p, text[:at]), from_bytes(p, text[at:]))
}

// Builder makes a tree out of text that arrives in pieces of any size. It
// owns what was appended until builder_finish.
Builder :: struct {
	pool:  ^Pool,
	leaf:  ^Node, // being filled; its newlines are not counted yet
	// Full trees over 2^i leaves each, the earlier text in the larger ones.
	trees: [64]^Node,
}

builder_init :: proc(b: ^Builder, p: ^Pool) {
	b^ = {pool = p}
}

// builder_append adds a copy of text at the end.
builder_append :: proc(b: ^Builder, text: []u8) {
	for rest := text; len(rest) > 0; {
		if b.leaf == nil do b.leaf = _leaf(b.pool)
		leaf := (^Leaf)(b.leaf)
		added := copy(leaf.data[leaf.bytes:], rest)
		leaf.bytes += added
		rest = rest[added:]
		if leaf.bytes < LEAF_MAX do return

		full := _take_leaf(b)
		i := 0
		for ; b.trees[i] != nil; i += 1 {
			full = _inner(b.pool, b.trees[i], full)
			b.trees[i] = nil
		}
		b.trees[i] = full
	}
}

// builder_finish returns the tree, nil for the empty text, and leaves the
// builder empty.
builder_finish :: proc(b: ^Builder) -> ^Node {
	root := _take_leaf(b)
	for &tree in b.trees {
		root = _join(b.pool, tree, root)
		tree = nil
	}
	return root
}

@(private)
_take_leaf :: proc(b: ^Builder) -> ^Node {
	leaf := b.leaf
	b.leaf = nil
	if leaf != nil do leaf.newlines = _count_newlines(_bytes(leaf))
	return leaf
}

retain :: proc(n: ^Node) -> ^Node {
	if n != nil do n.refs += 1
	return n
}

release :: proc(p: ^Pool, n: ^Node) {
	if n == nil do return
	n.refs -= 1
	assert(n.refs >= 0, "rope: node released twice")
	if n.refs > 0 do return
	if n.height == 0 {
		_push(&p.leaves, n)
		return
	}
	in_ := (^Inner)(n)
	left, right := in_.left, in_.right
	_push(&p.inners, n)
	release(p, left)
	release(p, right)
}

length :: proc(n: ^Node) -> int {
	return n.bytes if n != nil else 0
}

// line_count: a text has one line more than it has newlines.
line_count :: proc(n: ^Node) -> int {
	return (n.newlines if n != nil else 0) + 1
}

// splice returns n with the bytes [start, end) replaced by the text of with.
splice :: proc(p: ^Pool, n: ^Node, start, end: int, with: ^Node) -> ^Node {
	assert(0 <= start && start <= end && end <= length(n), "rope: edit outside the text")
	if with == nil || with.height == 0 {
		text := _bytes(with) if with != nil else nil
		if r, ok := _replace_in_leaf(p, n, start, end, text); ok do return r
	}
	left := slice(p, n, 0, start)
	right := slice(p, n, end, length(n))
	return _concat(p, _concat(p, left, retain(with)), right)
}

// replace is splice for plain bytes.
replace :: proc(p: ^Pool, n: ^Node, start, end: int, text: []u8) -> ^Node {
	with := from_bytes(p, text)
	defer release(p, with)
	return splice(p, n, start, end, with)
}

// chunk_at returns the stored run of bytes that holds offset, and where it
// starts. At or past the end it is empty.
chunk_at :: proc(n: ^Node, offset: int) -> (chunk: []u8, start: int) {
	if n == nil || offset >= n.bytes do return nil, length(n)
	assert(offset >= 0, "rope: negative offset")
	chunk, start, _ = _leaf_at(n, offset)
	return
}

// read copies the text from offset into buf and returns the part it filled.
read :: proc(n: ^Node, offset: int, buf: []u8) -> []u8 {
	got := 0
	for got < len(buf) {
		chunk, start := chunk_at(n, offset + got)
		if len(chunk) == 0 do break
		got += copy(buf[got:], chunk[offset + got - start:])
	}
	return buf[:got]
}

// line_start returns the offset of the first byte of line (0-based). Lines
// past the last one start at the end of the text.
line_start :: proc(n: ^Node, line: int) -> int {
	if line <= 0 || n == nil do return 0
	if line > n.newlines do return n.bytes
	want, node, base := line, n, 0
	for node.height > 0 {
		in_ := (^Inner)(node)
		if want <= in_.left.newlines {
			node = in_.left
		} else {
			want -= in_.left.newlines
			base += in_.left.bytes
			node = in_.right
		}
	}
	return base + _nth_newline(_bytes(node), want) + 1
}

// line_of returns the line that holds offset.
line_of :: proc(n: ^Node, offset: int) -> int {
	if n == nil do return 0
	if offset >= n.bytes do return n.newlines
	leaf, base, line := _leaf_at(n, offset)
	return line + _count_newlines(leaf[:offset - base])
}

// line_end returns the offset of the newline that ends line, or the end of
// the text for the last line.
line_end :: proc(n: ^Node, line: int) -> int {
	if n == nil do return 0
	return line_start(n, line + 1) - 1 if line < n.newlines else n.bytes
}

// Line is the bytes [start, end) of one line, without its line break.
Line :: struct {
	number, start, end: int,
}

// line_at returns the line that holds offset. All of it costs one search, unless
// the line goes on in another leaf.
line_at :: proc(n: ^Node, offset: int) -> (line: Line) {
	if n == nil do return
	if offset >= n.bytes do return {n.newlines, line_start(n, n.newlines), n.bytes}
	leaf, base, before := _leaf_at(n, offset)
	head := leaf[:offset - base]
	line.number = before + _count_newlines(head)
	if i := bytes.last_index_byte(head, '\n'); i >= 0 do line.start = base + i + 1
	else if base > 0 do line.start = line_start(n, line.number)
	line.end = _end_from(n, line.number, offset, leaf[offset - base:])
	return
}

// line_numbered returns line number, which there must be.
line_numbered :: proc(n: ^Node, number: int) -> Line {
	assert(0 <= number && number < line_count(n), "rope: no such line")
	start := line_start(n, number)
	leaf, base := chunk_at(n, start)
	return {number, start, _end_from(n, number, start, leaf[start - base:])}
}

// line_after returns the line below line, which must not be the last one.
line_after :: proc(n: ^Node, line: Line) -> Line {
	assert(line.end < length(n), "rope: no line after the last one")
	start := line.end + 1
	leaf, base := chunk_at(n, start)
	return {line.number + 1, start, _end_from(n, line.number + 1, start, leaf[start - base:])}
}

// ends_line tells whether the last byte of the text is a line break.
ends_line :: proc(n: ^Node) -> bool {
	if length(n) == 0 do return false
	leaf, _ := chunk_at(n, n.bytes - 1)
	return leaf[len(leaf) - 1] == '\n'
}

// _end_from returns where line number ends. offset is in it, and rest is what its
// leaf has from there on.
@(private)
_end_from :: proc(n: ^Node, number, offset: int, rest: []u8) -> int {
	i := bytes.index_byte(rest, '\n')
	return offset + i if i >= 0 else line_end(n, number)
}

// _leaf_at returns the leaf that holds offset, which must be in the text, and
// how many bytes and lines are before it.
@(private)
_leaf_at :: proc(n: ^Node, offset: int) -> (leaf: []u8, base, line: int) {
	at, node := offset, n
	for node.height > 0 {
		in_ := (^Inner)(node)
		if at < in_.left.bytes {
			node = in_.left
		} else {
			at -= in_.left.bytes
			line += in_.left.newlines
			node = in_.right
		}
	}
	return _bytes(node), offset - at, line
}

@(private)
_bytes :: proc(n: ^Node) -> []u8 {
	return (^Leaf)(n).data[:n.bytes]
}

@(private)
_nth_newline :: proc(b: []u8, want: int) -> int {
	want := want
	nl: #simd[16]u8 = '\n'
	one: #simd[16]u8 = 1
	i := 0
	for i + 16 <= len(b) {
		v := intrinsics.unaligned_load((^#simd[16]u8)(&b[i]))
		c := int(simd.reduce_add_ordered(simd.lanes_eq(v, nl) & one))
		if c < want {
			want -= c
			i += 16
			continue
		}
		for k in 0 ..< 16 {
			if b[i + k] == '\n' {
				want -= 1
				if want == 0 do return i + k
			}
		}
		unreachable()
	}
	for ; i < len(b); i += 1 {
		if b[i] == '\n' {
			want -= 1
			if want == 0 do return i
		}
	}
	unreachable()
}

@(private)
_count_newlines :: proc(b: []u8) -> (count: int) {
	nl: #simd[16]u8 = '\n'
	i := 0
	for i + 16 <= len(b) {
		// Up to 255 iterations fit in u8 lanes without overflow.
		end := min(i + 255 * 16, len(b) - 15)
		acc: #simd[16]u8
		for i < end {
			v := intrinsics.unaligned_load((^#simd[16]u8)(&b[i]))
			acc -= simd.lanes_eq(v, nl)
			i += 16
		}
		for lane in simd.to_array(acc) do count += int(lane)
	}
	for ; i < len(b); i += 1 do count += int(b[i] == '\n')
	return
}

@(private)
_push :: proc(list: ^^Node, n: ^Node) {
	n.next_free = list^
	list^ = n
}

@(private)
_pop :: proc(list: ^^Node) -> ^Node {
	n := list^
	if n != nil do list^ = n.next_free
	return n
}

@(private)
_take :: proc(p: ^Pool, list: ^^Node, $T: typeid) -> ^T {
	n := (^T)(_pop(list))
	if n == nil {
		err: mem.Allocator_Error
		n, err = new(T, p.allocator)
		assert(err == nil, "rope: out of memory")
	}
	n.refs = 1
	return n
}

// _leaf builds one leaf from parts laid end to end.
@(private)
_leaf :: proc(p: ^Pool, parts: ..[]u8) -> ^Node {
	leaf := _take(p, &p.leaves, Leaf)
	leaf.height = 0
	leaf.bytes = 0
	for part in parts do leaf.bytes += copy(leaf.data[leaf.bytes:], part)
	leaf.newlines = _count_newlines(leaf.data[:leaf.bytes])
	return leaf
}

// _inner takes ownership of both children; they differ in height by at most 1.
@(private)
_inner :: proc(p: ^Pool, left, right: ^Node) -> ^Node {
	n := _take(p, &p.inners, Inner)
	n.left, n.right = left, right
	n.bytes = left.bytes + right.bytes
	n.newlines = left.newlines + right.newlines
	n.height = max(left.height, right.height) + 1
	return n
}

// _replace_in_leaf handles an edit that stays inside one leaf by copying the
// path to it. The shape of the tree does not change.
@(private)
_replace_in_leaf :: proc(p: ^Pool, n: ^Node, start, end: int, text: []u8) -> (edited: ^Node, ok: bool) {
	if n == nil do return nil, false
	if n.height == 0 {
		size := n.bytes - (end - start) + len(text)
		if size == 0 || size > LEAF_MAX do return nil, false
		b := _bytes(n)
		return _leaf(p, b[:start], text, b[end:]), true
	}
	in_ := (^Inner)(n)
	split := in_.left.bytes
	if end <= split {
		left := _replace_in_leaf(p, in_.left, start, end, text) or_return
		return _inner(p, left, retain(in_.right)), true
	}
	if start < split do return nil, false
	right := _replace_in_leaf(p, in_.right, start - split, end - split, text) or_return
	return _inner(p, retain(in_.left), right), true
}

// slice returns the bytes [start, end) as a tree of their own.
slice :: proc(p: ^Pool, n: ^Node, start, end: int) -> ^Node {
	if start >= end do return nil
	if start == 0 && end == n.bytes do return retain(n)
	if n.height == 0 do return _leaf(p, _bytes(n)[start:end])
	in_ := (^Inner)(n)
	split := in_.left.bytes
	left := slice(p, in_.left, start, min(end, split))
	right := slice(p, in_.right, max(start - split, 0), end - split)
	return _join(p, left, right)
}

// _concat joins two owned trees and merges the leaves that meet when they
// fit in one, so small edits do not leave small leaves behind.
@(private)
_concat :: proc(p: ^Pool, left, right: ^Node) -> ^Node {
	if left == nil do return right
	if right == nil do return left
	last, _ := chunk_at(left, left.bytes - 1)
	first, _ := chunk_at(right, 0)
	if len(last) + len(first) > LEAF_MAX do return _join(p, left, right)

	merged, ok := _replace_in_leaf(p, left, left.bytes, left.bytes, first)
	assert(ok)
	rest := slice(p, right, len(first), right.bytes)
	release(p, left)
	release(p, right)
	return _join(p, merged, rest)
}

// _join builds a balanced tree from two owned balanced trees of any height.
@(private)
_join :: proc(p: ^Pool, left, right: ^Node) -> ^Node {
	if left == nil do return right
	if right == nil do return left
	if left.height > right.height + 1 {
		a, b := _open(p, left)
		return _balance(p, a, _join(p, b, right))
	}
	if right.height > left.height + 1 {
		a, b := _open(p, right)
		return _balance(p, _join(p, left, a), b)
	}
	return _inner(p, left, right)
}

// _open trades an owned inner node for its two owned children.
@(private)
_open :: proc(p: ^Pool, n: ^Node) -> (left, right: ^Node) {
	in_ := (^Inner)(n)
	left, right = retain(in_.left), retain(in_.right)
	release(p, n)
	return
}

// _balance is _inner for owned children whose heights differ by at most 2.
@(private)
_balance :: proc(p: ^Pool, left, right: ^Node) -> ^Node {
	if left.height > right.height + 1 {
		a, b := _open(p, left)
		if a.height >= b.height do return _inner(p, a, _inner(p, b, right))
		b0, b1 := _open(p, b)
		return _inner(p, _inner(p, a, b0), _inner(p, b1, right))
	}
	if right.height > left.height + 1 {
		a, b := _open(p, right)
		if b.height >= a.height do return _inner(p, _inner(p, left, a), b)
		a0, a1 := _open(p, a)
		return _inner(p, _inner(p, left, a0), _inner(p, a1, b))
	}
	return _inner(p, left, right)
}
