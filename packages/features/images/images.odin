package images

// Pictures in documents: found and made small by a process of their own, kept
// while a document shows them, and drawn with what the terminal can do.

import "core:bytes"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:markup"
import "tzt:picture"
import "tzt:rope"

// Rows a picture takes at most: among text, and in a document of its own.
@(private)
ROWS :: 20
@(private)
ROWS_ALONE :: 40

// LIMIT is how many pictures all documents show together.
@(private)
LIMIT :: 64

// FIRST_ID is that of the first picture in the terminal. It is a colour as
// well, and those below it are the ones that people choose.
@(private)
FIRST_ID :: 16

// AT_ONCE is how many processes read pictures at the same time.
@(private)
AT_ONCE :: 2

// KEEP_BYTES is how much is kept of pictures that are in no file.
@(private)
KEEP_BYTES :: 64 * 1024 * 1024

// Read returns what picture.serve writes for w, or why there is nothing; both
// allocated. data are the bytes of the picture if it is in no file. It runs on
// a thread of its own.
Read :: proc(w: picture.Wish, data: []u8) -> (written: []u8, problem: string)

// reader is set before the first job and never again. nil: nothing is read. It
// is not set by add, since in a test this program is not tzt.
reader: Read

begin :: proc() {
	reader = _read
}

Images :: struct {
	e:          ^editor.Editor,
	shown:      [dynamic]^Shown,
	kept:       [dynamic]Kept, // path is markup.KEPT and the number, from 1
	kept_bytes: int,
	reading:    int,
	changed:    bool, // decor is made for a change of the text, and not for a new look
}

@(private)
Kept :: struct {
	path: string,
	data: []u8,
}

@(private)
State :: enum {
	Waiting,
	Reading,
	Ready,
	Failed,
}

// Shown is a picture in one size.
@(private)
Shown :: struct {
	wish:     picture.Wish, // owns its path
	state:    State,
	problem:  string,
	rows:     int,
	runs:     []editor.Decor_Run, // own their texts
	id:       u8, // in the terminal; 0: its pixels are not there
	users:    [dynamic]u64, // ids of the documents that show it
	outdated: bool, // the file may be another one by now
}

@(private)
Job :: struct {
	im:      ^Images,
	shown:   ^Shown,
	data:    []u8,
	id:      u8,
	problem: string,
	rows:    int,
	runs:    []editor.Decor_Run,
	upload:  editor.Upload,
}

// add must come before file, which takes every name, and before what makes
// decor: on_look has to be here first.
add :: proc(e: ^editor.Editor) -> ^Images {
	im := new(Images)
	im.e = e
	e.pictures = {show = _show, keep = _keep, data = im}
	append(&e.sources, editor.Source{load = _load})
	editor.add_hook(e, {on_open = _on_open, on_change = _on_change, on_look = _on_look, on_close = _on_close, data = im})
	editor.add_hook(e, {on_look = _look_alone, data = im})
	return im
}

remove :: proc(im: ^Images) {
	im.e.pictures = {}
	for s in im.shown do _free_shown(s)
	delete(im.shown)
	for kept in im.kept {
		delete(kept.path)
		delete(kept.data)
	}
	delete(im.kept)
	free(im)
}

@(private)
_free_runs :: proc(runs: []editor.Decor_Run) {
	for run in runs do delete(run.text)
	delete(runs)
}

@(private)
_free_shown :: proc(s: ^Shown) {
	delete(s.wish.path)
	delete(s.problem)
	delete(s.users)
	_free_runs(s.runs)
	free(s)
}

@(private)
_keep :: proc(data: rawptr, image: []u8) -> string {
	im := (^Images)(data)
	for kept in im.kept do if bytes.equal(kept.data, image) {
		delete(image)
		return kept.path
	}
	if im.kept_bytes + len(image) > KEEP_BYTES {
		delete(image)
		return ""
	}
	im.kept_bytes += len(image)
	append(&im.kept, Kept{fmt.aprintf("%s%d", markup.KEPT, len(im.kept) + 1), image})
	return im.kept[len(im.kept) - 1].path
}

@(private)
_show :: proc(data: rawptr, d: ^editor.Document, path: string, columns, rows: int) -> editor.Picture_View {
	im := (^Images)(data)
	kept := strings.has_prefix(path, markup.KEPT)
	if kept && _kept(im, path) == nil do return {problem = "not kept any more"}
	if !kept && !picture.is_name(path) do return {problem = "neither PNG nor JPEG"}
	if columns < 1 || rows < 1 do return {problem = "no room"}
	editor.want_graphics(im.e)
	wish := picture.Wish {
		path    = path,
		columns = min(columns, picture.MAX_COLUMNS),
		rows    = min(rows, ROWS_ALONE if picture.is_name(d.path) else ROWS),
		cell    = im.e.graphics.cell,
		halves  = !im.e.graphics.pixels,
	}
	s: ^Shown
	for known in im.shown {
		if known.outdated || known.wish.path != path do continue
		// A text that changed may name a file that was just made or made again. A
		// new look never reads again: it is what follows each reading.
		if im.changed && !kept && (known.state == .Ready || known.state == .Failed) {
			known.outdated = true
			_leave_out(known, d)
		} else if known.wish == wish {
			s = known
		}
	}
	if s == nil {
		if len(im.shown) >= LIMIT && !_make_room(im) do return {problem = "too many pictures at once"}
		s = new(Shown)
		s.wish = wish
		s.wish.path = strings.clone(path)
		append(&im.shown, s)
	}
	if !slice.contains(s.users[:], d.id) do append(&s.users, d.id)
	_read_more(im)
	return {ready = s.state == .Ready, problem = s.problem, rows = s.rows, runs = s.runs}
}

@(private)
_kept :: proc(im: ^Images, path: string) -> []u8 {
	for kept in im.kept do if kept.path == path do return kept.data
	return nil
}

// _make_room forgets a picture that no document shows.
@(private)
_make_room :: proc(im: ^Images) -> bool {
	for s, i in im.shown do if len(s.users) == 0 && s.state != .Reading {
		if s.id != 0 do editor.upload(im.e, {id = s.id})
		_free_shown(s)
		ordered_remove(&im.shown, i)
		return true
	}
	return false
}

@(private)
_leave_out :: proc(s: ^Shown, d: ^editor.Document) -> bool {
	for id, i in s.users do if id == d.id {
		unordered_remove(&s.users, i)
		return true
	}
	return false
}

// _on_look: what makes the decor of d is about to ask again for all it needs.
@(private)
_on_look :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	im := (^Images)(data)
	im.changed = false
	for s in im.shown do _leave_out(s, d)
}

@(private)
_on_change :: proc(_: ^editor.Editor, data: rawptr, _: ^editor.Document) {
	(^Images)(data).changed = true
}

@(private)
_on_close :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	for s in (^Images)(data).shown do _leave_out(s, d)
}

// _on_open is also for a document that was read again, and then its pictures
// are, too.
@(private)
_on_open :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	for s in (^Images)(data).shown do if _leave_out(s, d) do s.outdated = true
	editor.look_again(d)
	// The text below the picture, so that the cursor does not hide it.
	if d.source.load == _load do editor.move(d, rope.length(d.text))
}

// _look_alone shows a document that is a picture.
@(private)
_look_alone :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	if d.source.load != _load do return
	pieces: [dynamic]markup.Piece
	defer markup.pieces_free(&pieces)
	text := string(rope.read(d.text, 0, make([]u8, rope.length(d.text), context.temp_allocator)))
	markup.refresh(&pieces, text, markup.look_of(e, d, ""))
	whole := markup.whole_make()
	markup.add_pieces(&whole, pieces[:])
	markup.show_whole(d, &whole)
}

@(private)
_read_more :: proc(im: ^Images) {
	for s in im.shown {
		if im.reading >= AT_ONCE do return
		if s.state != .Waiting || len(s.users) == 0 do continue
		s.state = .Reading
		im.reading += 1
		job := new_clone(Job{im = im, shown = s, data =_kept(im, s.wish.path)})
		if !s.wish.halves do job.id = _free_id(im)
		s.id = job.id
		jobs.start(&im.e.jobs, job, _work, _done)
	}
}

// _free_id returns one of LIMIT ids, so there is one for each picture.
@(private)
_free_id :: proc(im: ^Images) -> u8 {
	search: for id in u8(FIRST_ID) ..< FIRST_ID + LIMIT {
		for s in im.shown do if s.id == id do continue search
		return id
	}
	panic("images: more pictures than LIMIT")
}

@(private)
_work :: proc(data: rawptr) {
	job := (^Job)(data)
	wish := job.shown.wish // does not change
	written: []u8
	written, job.problem = _ask(wish, job.data)
	defer delete(written)
	if job.problem != "" do return
	p, ok := picture.parse(written, wish)
	if !ok {
		job.problem = strings.clone(DAMAGED)
		return
	}
	job.rows = p.rows
	runs: [dynamic]editor.Decor_Run
	if wish.halves {
		for row in 0 ..< p.rows do _add_halves(&runs, p, row)
	} else {
		for row in 0 ..< p.rows do append(&runs, editor.Decor_Run{row, picture.holders(row, p.columns), {fg = _color(int(job.id))}})
		job.upload = {job.id, p.columns, p.rows, p.width, p.height, slice.clone(p.pixels)}
	}
	job.runs = runs[:]
}

@(private)
_color :: proc(index: int) -> editor.Color {
	return editor.Color(index + 1) // 0 is that of the terminal
}

// _add_halves adds one row of p, with a run for all cells that are the same.
@(private)
_add_halves :: proc(runs: ^[dynamic]editor.Decor_Run, p: picture.Picture, row: int) {
	for column := 0; column < p.columns; {
		half := picture.half(p, row, column)
		start := column
		for column < p.columns && picture.half(p, row, column) == half do column += 1
		text := "▀"
		style: editor.Style
		switch {
		case half.upper == half.lower:
			text = " "
			if half.upper >= 0 do style.bg = _color(half.upper)
		case half.upper < 0:
			text = "▄"
			style.fg = _color(half.lower)
		case:
			style.fg = _color(half.upper)
			if half.lower >= 0 do style.bg = _color(half.lower)
		}
		append(runs, editor.Decor_Run{row, strings.repeat(text, column - start), style})
	}
}

@(private)
_done :: proc(data: rawptr) {
	job := (^Job)(data)
	defer free(job)
	im, s := job.im, job.shown
	im.reading -= 1
	s.state = .Failed if job.problem != "" else .Ready
	s.problem, s.rows, s.runs = job.problem, job.rows, job.runs
	if s.state == .Ready && s.id != 0 do editor.upload(im.e, job.upload)
	for d in im.e.documents do if slice.contains(s.users[:], d.id) do editor.look_again(d)
	_read_more(im)
}

@(private)
DAMAGED :: "damaged"

@(private)
_ask :: proc(w: picture.Wish, data: []u8) -> (written: []u8, problem: string) {
	if reader == nil do return nil, strings.clone("pictures are not read here")
	return reader(w, data)
}

// _read has this program read the picture in another process.
@(private)
_read :: proc(w: picture.Wish, data: []u8) -> (written: []u8, problem: string) {
	program, err := os.get_executable_path(context.temp_allocator)
	if err != nil do return nil, strings.clone("tzt does not find itself")
	wish := w
	if data != nil do wish.path = picture.STDIN
	command := make([dynamic]string, context.temp_allocator)
	append(&command, program)
	append(&command, ..picture.arguments(wish))
	result := disk.run_command(command[:], "", string(data))
	defer delete(result.stderr)
	if result.ok && result.exit_code == 0 do return result.stdout, ""
	delete(result.stdout)
	if !result.ok do return nil, strings.clone("could not start")
	if result.exit_code == picture.REFUSED do return nil, strings.clone(string(result.stderr))
	return nil, strings.clone(DAMAGED)
}

// _load makes a text of a picture, so that opening one shows it.
@(private)
_load :: proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
	if strings.contains(path, "://") || !picture.is_name(path) do return .Not_Mine
	info: posix.stat_t
	if posix.stat(disk.c_path(path), &info) != .OK || !posix.S_ISREG(info.st_mode) do return .Not_Mine
	about := "cannot be shown"
	written, problem := _ask({path = path, columns = 1, rows = 1, cell = {1, 1}}, nil)
	defer delete(written)
	defer delete(problem)
	if problem == "" do if p, fine := picture.parse(written, {columns = 1, rows = 1}); fine {
		about = fmt.tprintf("%d × %d", p.size.x, p.size.y)
	}
	name, _ := strings.replace_all(filepath.base(path), "\n", " ", context.temp_allocator)
	text := fmt.tprintf("![](%s)\n\n%s · %s\n", markup.address_of(path), name, about)
	out.text = rope.from_bytes(&out.pool, transmute([]u8)text)
	out.message = fmt.aprintf("%s: %s", name, about)
	return .Loaded
}
