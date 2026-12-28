package picture

// Pictures from files, made as small as they are shown. Decoders are no match
// for every damaged file, so this runs in a process of its own: read asks for
// it, and serve is what that process does.

import "core:bytes"
import "core:fmt"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

// FLAG is the first argument of a process that serves.
FLAG :: "--picture"
// STDIN is the path of a picture that comes from standard input.
STDIN :: "-"

// REFUSED is the exit code when standard error says why, in a few words. With
// any other the picture is damaged.
REFUSED :: 1
@(private)
BROKEN :: 3

MAX_BYTES :: 32 * 1024 * 1024
@(private)
MAX_PIXELS :: 40_000_000
@(private)
MAX_SECONDS :: 10
// MAX_SENT is how many pixels a terminal gets for one picture at most.
@(private)
MAX_SENT :: 500_000

Wish :: struct {
	path:          string,
	columns, rows: int, // of cells it must fit in
	cell:          [2]int, // width and height of one in pixels
	halves:        bool, // two pixels for each cell, one above the other; else as many as there are
}

Picture :: struct {
	size:          [2]int, // as it is in the file
	columns, rows: int, // of cells it takes
	width, height: int,
	pixels:        []u8, // red, green, blue and how solid
}

// is_name tells whether path is named like a picture that can be read.
is_name :: proc(path: string) -> bool {
	lower := strings.to_lower(path, context.temp_allocator)
	for end in ([]string{".png", ".jpg", ".jpeg"}) do if strings.has_suffix(lower, end) do return true
	return false
}

// arguments are those of a process that serves w.
arguments :: proc(w: Wish) -> []string {
	list := make([]string, 7, context.temp_allocator)
	list[0], list[1] = FLAG, w.path
	for n, i in ([4]int{w.columns, w.rows, w.cell.x, w.cell.y}) do list[2 + i] = fmt.tprint(n)
	list[6] = "halves" if w.halves else "pixels"
	return list
}

@(private)
Header :: struct #packed {
	magic:                          [4]u8,
	size_x, size_y, columns, rows, width, height: u32le,
}

@(private)
MAGIC :: [4]u8{'t', 'z', 't', 'p'}

// parse takes what serve wrote apart. Pixels point into it.
parse :: proc(written: []u8, w: Wish) -> (p: Picture, ok: bool) {
	if len(written) < size_of(Header) do return
	h := (^Header)(raw_data(written))^
	if h.magic != MAGIC do return
	p = {{int(h.size_x), int(h.size_y)}, int(h.columns), int(h.rows), int(h.width), int(h.height), written[size_of(Header):]}
	if p.columns < 1 || p.rows < 1 || p.columns > w.columns || p.rows > w.rows do return
	if p.width < 1 || p.height < 1 || p.width > 1 << 16 || p.height > 1 << 16 || len(p.pixels) != p.width * p.height * 4 do return
	if w.halves && (p.width != p.columns || p.height != 2 * p.rows) do return
	return p, true
}

// serve reads the picture that list, from arguments, asks for and writes it to
// standard output. It returns the exit code.
serve :: proc(list: []string) -> int {
	posix.setrlimit(.CPU, &posix.rlimit{MAX_SECONDS, MAX_SECONDS})
	// The system must not write a report about each damaged picture.
	stop := posix.sigaction_t{sa_handler = proc "c" (_: posix.Signal) {posix._exit(BROKEN)}}
	for signal in ([]posix.Signal{.SIGTRAP, .SIGSEGV, .SIGBUS, .SIGILL, .SIGABRT, .SIGFPE, .SIGXCPU}) do posix.sigaction(signal, &stop, nil)
	w: Wish
	numbers: [4]int
	if len(list) != 7 do return 2
	for &n, i in numbers {
		ok: bool
		n, ok = strconv.parse_int(list[2 + i], 10)
		if !ok || n < 1 || n > 1 << 14 do return 2
	}
	w = {list[1], numbers[0], numbers[1], {numbers[2], numbers[3]}, list[6] == "halves"}
	p: Picture
	data, problem := _read_file(w.path)
	if problem == "" do p, problem = make_picture(data, w)
	if problem != "" {
		fmt.eprint(problem)
		return REFUSED
	}
	return 0 if _write(pack(p)) else BROKEN
}

// pack is the reverse of parse.
pack :: proc(p: Picture) -> []u8 {
	written := make([]u8, size_of(Header) + len(p.pixels))
	(^Header)(raw_data(written))^ = {MAGIC, u32le(p.size.x), u32le(p.size.y), u32le(p.columns), u32le(p.rows), u32le(p.width), u32le(p.height)}
	copy(written[size_of(Header):], p.pixels)
	return written
}

@(private)
_write :: proc(all: []u8) -> bool {
	for rest := all; len(rest) > 0; {
		n := posix.write(1, raw_data(rest), len(rest))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do return false
		rest = rest[n:]
	}
	return true
}

@(private)
_read_file :: proc(path: string) -> (data: []u8, problem: string) {
	fd := posix.FD(0)
	if path != STDIN {
		// Opening a pipe must not wait for a writer.
		fd = posix.open(strings.clone_to_cstring(path), {.NONBLOCK, .CLOEXEC})
		if fd < 0 do return nil, string(posix.strerror(posix.errno()))
		info: posix.stat_t
		if posix.fstat(fd, &info) != .OK || !posix.S_ISREG(info.st_mode) do return nil, "not a regular file"
	}
	found: [dynamic]u8
	piece := make([]u8, 1 << 16)
	for {
		n := posix.read(fd, raw_data(piece), len(piece))
		if n < 0 && posix.errno() == .EINTR do continue
		if n < 0 do return nil, string(posix.strerror(posix.errno()))
		if n == 0 do return found[:], ""
		append(&found, ..piece[:n])
		if len(found) > MAX_BYTES do return nil, "too large"
	}
}

// What a decoder may ask for at once: some for itself, and for each pixel more
// than its widest form takes.
@(private)
SPARE_BYTES :: 16 * 1024 * 1024
@(private)
PIXEL_BYTES :: 16

// Limit is an allocator that refuses what is larger than most.
@(private)
Limit :: struct {
	inner: mem.Allocator,
	most:  int,
}

@(private)
_limited :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, mem.Allocator_Error) {
	if size > (^Limit)(data).most do return nil, .Out_Of_Memory
	inner := (^Limit)(data).inner
	return inner.procedure(inner.data, mode, size, alignment, old, old_size, loc)
}

@(private)
UNKNOWN :: "damaged, or of an unknown kind"

// make_picture decodes data and makes it as small as w wants. It may stop the
// program when data is damaged.
make_picture :: proc(data: []u8, w: Wish) -> (p: Picture, problem: string) {
	load: proc(data: []u8, options: image.Options) -> (^image.Image, image.Error)
	switch {
	case bytes.has_prefix(data, {0x89, 'P', 'N', 'G'}):
		load = proc(data: []u8, options: image.Options) -> (^image.Image, image.Error) {return png.load_from_bytes(data, options)}
	case bytes.has_prefix(data, {0xff, 0xd8, 0xff}):
		load = proc(data: []u8, options: image.Options) -> (^image.Image, image.Error) {return jpeg.load_from_bytes(data, options)}
	case:
		return {}, "neither PNG nor JPEG"
	}
	// Look at the size first: a small file can stand for a huge picture.
	about, about_error := load(data, {.info})
	defer image.destroy(about)
	if about_error != nil || about == nil do return {}, UNKNOWN
	if about.width < 1 || about.height < 1 do return {}, "it is empty"
	if about.width * about.height > MAX_PIXELS do return {}, "too large"
	// Nor may it unpack to more than its size says.
	limit := Limit{context.allocator, SPARE_BYTES + PIXEL_BYTES * about.width * about.height}
	context.allocator = {_limited, &limit}
	img, load_error := load(data, {})
	defer image.destroy(img)
	if load_error != nil || img == nil do return {}, UNKNOWN
	step := img.channels * img.depth / 8
	if step < 1 || img.width * img.height * step != len(img.pixels.buf) do return {}, UNKNOWN

	p.size = {img.width, img.height}
	size := [2]f64{f64(img.width), f64(img.height)}
	box := [2]f64{f64(w.columns * w.cell.x), f64(w.rows * w.cell.y)}
	scale := min(box.x / size.x, box.y / size.y, 1)
	p.columns = clamp(int(math.ceil(size.x * scale / f64(w.cell.x))), 1, w.columns)
	p.rows = clamp(int(math.ceil(size.y * scale / f64(w.cell.y))), 1, w.rows)
	if w.halves {
		p.width, p.height = p.columns, 2 * p.rows
	} else {
		scale = min(scale, math.sqrt(MAX_SENT / (size.x * size.y)))
		p.width, p.height = max(int(size.x * scale), 1), max(int(size.y * scale), 1)
	}
	p.pixels = _smaller(img, p.width, p.height)
	return p, ""
}

// _smaller makes every pixel the mean of those it stands for.
@(private)
_smaller :: proc(img: ^image.Image, width, height: int) -> []u8 {
	out := make([]u8, width * height * 4)
	wide := img.depth / 8 // bytes of one value; the high one says enough
	step := img.channels * wide
	high := wide - 1 when ODIN_ENDIAN == .Little else 0
	for y in 0 ..< height do for x in 0 ..< width {
		x0, y0 := x * img.width / width, y * img.height / height
		x1, y1 := max((x + 1) * img.width / width, x0 + 1), max((y + 1) * img.height / height, y0 + 1)
		sum: [3]int
		solid := 0
		for sy in y0 ..< y1 do for sx in x0 ..< x1 {
			from := img.pixels.buf[(sy * img.width + sx) * step:][:step]
			color: [3]int
			alpha := 255
			for &c, i in color do c = int(from[(i if img.channels >= 3 else 0) * wide + high])
			if img.channels == 2 || img.channels == 4 do alpha = int(from[(img.channels - 1) * wide + high])
			sum += color * alpha
			solid += alpha
		}
		to := out[(y * width + x) * 4:][:4]
		if solid > 0 do for c, i in sum do to[i] = u8(c / solid)
		to[3] = u8(solid / ((x1 - x0) * (y1 - y0)))
	}
	return out
}
