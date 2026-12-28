package file_tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
PIECE :: 64 * 1024

@(private = "file")
PIECES :: 128

// Moment is what the file was after one write: the first pieces have the letter
// of this pass, the others that of the pass before.
@(private = "file")
Moment :: struct {
	stamp:        u64,
	pass, pieces: int,
}

@(private = "file")
Writer :: struct {
	fd:      posix.FD,
	stop:    bool,
	moments: [dynamic]Moment,
}

// Read is a text that was loaded: its stamp, and the letter of each piece, or 0
// for a piece with several.
@(private = "file")
Read :: struct {
	stamp:   u64,
	letters: [PIECES]u8,
}

@(private = "file")
letter :: proc(pass: int) -> u8 {
	return 'a' + u8((pass + 26) % 26)
}

// A file is written over and over while it is loaded. What comes out must be the
// text that the file had when it had the identity that is kept with it, and not
// parts from before and after a write. (A writer that rests half way leaves such
// a text for real; waiting for it is not what load does.)
@(test)
a_text_read_during_a_write_is_refused :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "torn")
	defer testkit.discard(dir)
	testkit.write(t, dir, "f", strings.repeat("z", PIECE * PIECES, context.temp_allocator))
	path := fmt.tprintf("%s/f", dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, path)
	source := k.e.current.source

	w := Writer{fd = posix.open(fmt.ctprint(path), {.WRONLY})}
	testing.expect(t, w.fd >= 0)
	defer posix.close(w.fd)
	defer delete(w.moments)
	writing := thread.create_and_start_with_poly_data(&w, proc(w: ^Writer) {
		piece: [PIECE]u8
		for pass := 0; !sync.atomic_load(&w.stop); pass += 1 {
			slice.fill(piece[:], letter(pass))
			for i in 0 ..< PIECES {
				posix.pwrite(w.fd, &piece[0], PIECE, posix.off_t(i * PIECE))
				info: posix.stat_t
				posix.fstat(w.fd, &info)
				append(&w.moments, Moment{disk.stamp(disk.identity(info)), pass, i + 1})
			}
		}
	}, context)
	reads := make([dynamic]Read, context.temp_allocator)
	refused := 0
	for _ in 0 ..< 20 {
		if read, ok := load_once(t, source, path); ok do append(&reads, read)
		else do refused += 1
	}
	sync.atomic_store(&w.stop, true)
	thread.destroy(writing)
	testing.expect(t, refused > 0, "no load met a write")

	last, ok := load_once(t, source, path)
	testing.expect(t, ok, "it can be read once the writer is done")
	append(&reads, last)
	for &read in reads {
		known, same := false, false
		for m in w.moments do if m.stamp == read.stamp {
			known, same = true, true
			for got, i in read.letters do if got != letter(m.pass if i < m.pieces else m.pass - 1) do same = false
		}
		// Read before the first write, it has none of the stamps above.
		if !known do same = slice.all_of(read.letters[:], letter(-1))
		testing.expect(t, same, "the text is not the one that the file had")
	}
}

@(private = "file")
load_once :: proc(t: ^testing.T, source: editor.Source, path: string, loc := #caller_location) -> (read: Read, ok: bool) {
	loaded: editor.Loaded
	rope.pool_init(&loaded.pool)
	loaded.again = true
	status := source.load(path, &loaded)
	defer {
		if loaded.state != nil do source.forget(loaded.state)
		rope.release(&loaded.pool, loaded.text)
		rope.pool_destroy(&loaded.pool)
		delete(loaded.message)
	}
	if status != .Loaded {
		testing.expect(t, strings.contains(loaded.message, "still being written"), loaded.message, loc = loc)
		return
	}
	testing.expect_value(t, rope.length(loaded.text), PIECE * PIECES, loc)
	piece := make([]u8, PIECE)
	defer delete(piece)
	for &got, i in read.letters {
		rope.read(loaded.text, i * PIECE, piece)
		if slice.all_of(piece, piece[0]) do got = piece[0]
	}
	read.stamp = source.stamp(loaded.state)
	return read, true
}
