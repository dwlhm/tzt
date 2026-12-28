package testkit

import "base:runtime"
import "core:sync"
import "tzt:editor"

// Reuse gives the next document the memory of the last closed one, as a real
// allocator may. The sanitizer alone keeps freed memory apart for a long time.
Reuse :: struct {
	inner: runtime.Allocator,
	mutex: sync.Mutex,
	made:  [dynamic; 16]rawptr, // blocks as large as a document
	free:  rawptr, // the one that is given out again
	used:  int,
}

// reuse_begin returns the allocator to use as context.allocator from then on.
reuse_begin :: proc(r: ^Reuse) -> runtime.Allocator {
	r.inner = context.allocator
	return {_reuse_proc, r}
}

// reuse_end comes after stop.
reuse_end :: proc(r: ^Reuse) {
	if r.free != nil do free(r.free, r.inner)
	r.free = nil
}

@(private)
_reuse_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	r := (^Reuse)(data)
	if sync.guard(&r.mutex) {
		if mode == .Alloc && size == size_of(editor.Document) && r.free != nil {
			block := ([^]u8)(r.free)[:size]
			runtime.mem_zero(raw_data(block), size)
			r.free = nil
			r.used += 1
			return block, nil
		}
		if mode == .Free && old != nil && r.free == nil {
			for made in r.made do if made == old {
				r.free = old
				return nil, nil
			}
		}
	}
	block, err := r.inner.procedure(r.inner.data, mode, size, alignment, old, old_size, loc)
	if mode == .Alloc && size == size_of(editor.Document) && err == nil {
		sync.guard(&r.mutex)
		append(&r.made, raw_data(block))
	}
	return block, err
}
