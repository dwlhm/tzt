package vim_tests

import "base:runtime"
import "core:mem"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// Reuse gives a new document the memory of the one closed last, which an
// ordinary allocator does only when it likes to.
@(private = "file")
Reuse :: struct {
	inner:  runtime.Allocator,
	closed: rawptr,
	made:   [dynamic]rawptr,
}

@(private = "file")
reuse :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	r := (^Reuse)(data)
	#partial switch mode {
	case .Alloc:
		if size != size_of(editor.Document) do break
		if r.closed != nil {
			taken := mem.byte_slice(r.closed, size)
			mem.zero_slice(taken)
			r.closed = nil
			return taken, nil
		}
		bytes, err := r.inner.procedure(r.inner.data, mode, size, alignment, old, old_size, loc)
		append(&r.made, raw_data(bytes))
		return bytes, err
	case .Free:
		for made in r.made do if made == old && r.closed == nil {
			r.closed = old
			return nil, nil
		}
	}
	return r.inner.procedure(r.inner.data, mode, size, alignment, old, old_size, loc)
}

@(test)
marks_and_jumps_do_not_follow_an_address :: proc(t: ^testing.T) {
	r := Reuse{inner = context.allocator}
	r.made.allocator = context.allocator
	context.allocator = {reuse, &r}
	k: testkit.Kit
	testkit.start(&k)
	first := k.e.current
	closed := editor.new_scratch(&k.e, "", {}, nil, transmute([]u8)string("one\ntwo\nthree\n"))
	testkit.press(&k, "jmaGgg")
	testing.expect(t, editor.close_document(&k.e, closed))
	testkit.press(&k, "")
	other := editor.new_scratch(&k.e, "", {}, nil, transmute([]u8)string("1\n2\n3\n4\n5\n"))
	testing.expect_value(t, other, closed) // the same address

	for keys in ([]string{"'a", "`a"}) {
		testkit.press(&k, keys)
		testing.expectf(t, k.e.message.error, "%s leads somewhere", keys)
		testing.expect_value(t, other.view.cursor, 0)
	}
	editor.move(other, 4)
	testkit.press(&k, "\x0f\x0f\x0f")
	testing.expect_value(t, k.e.current, other)
	testing.expect_value(t, other.view.cursor, 4)
	testing.expect(t, first != other)

	testkit.stop(&k)
	if r.closed != nil do mem.free(r.closed, r.inner)
	delete(r.made)
}
