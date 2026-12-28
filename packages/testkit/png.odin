package testkit

import "core:hash"

// png returns a PNG file of width by height pixels, each red, green, blue and
// how solid.
png :: proc(width, height: int, pixel: proc(x, y: int) -> [4]u8) -> []u8 {
	be :: proc(out: ^[dynamic]u8, n: u32) {
		append(out, u8(n >> 24), u8(n >> 16), u8(n >> 8), u8(n))
	}
	chunk :: proc(out: ^[dynamic]u8, kind: string, data: []u8) {
		be(out, u32(len(data)))
		start := len(out)
		append(out, kind)
		append(out, ..data)
		be(out, hash.crc32(out[start:]))
	}
	raw := make([dynamic]u8, context.temp_allocator)
	for y in 0 ..< height {
		append(&raw, 0)
		for x in 0 ..< width {
			p := pixel(x, y)
			append(&raw, ..p[:])
		}
	}
	// zlib without compression, in blocks of at most 65535 bytes.
	packed := make([dynamic]u8, context.temp_allocator)
	append(&packed, 0x78, 0x01)
	for rest := raw[:]; len(rest) > 0; {
		size := min(len(rest), 65535)
		append(&packed, u8(size == len(rest)), u8(size), u8(size >> 8), ~u8(size), ~u8(size >> 8))
		append(&packed, ..rest[:size])
		rest = rest[size:]
	}
	be(&packed, hash.adler32(raw[:]))

	out := make([dynamic]u8, context.temp_allocator)
	append(&out, "\x89PNG\r\n\x1a\n")
	head := make([dynamic]u8, context.temp_allocator)
	be(&head, u32(width))
	be(&head, u32(height))
	append(&head, 8, 6, 0, 0, 0)
	chunk(&out, "IHDR", head[:])
	chunk(&out, "IDAT", packed[:])
	chunk(&out, "IEND", nil)
	return out[:]
}
