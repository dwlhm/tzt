package editor

// Pictures between features, which make figures of them, and the host, whose
// terminal may be able to show their pixels.

// Pictures shows files as figures. nil: there are no pictures.
Pictures :: struct {
	// Returns what stands for the picture at path in d, on at most columns by
	// rows cells. It is called while decor is made, so it never waits: not
	// ready means that d gets another look once it is.
	show: proc(data: rawptr, d: ^Document, path: string, columns, rows: int) -> Picture_View,
	// Keeps the bytes of a picture that is in no file, which it owns from then
	// on. It returns a path that show knows, valid until the next call; "" when
	// there is no room for more.
	keep: proc(data: rawptr, bytes: []u8) -> string,
	data: rawptr,
}

Picture_View :: struct {
	ready:   bool,
	problem: string, // why it is never ready
	rows:    int,
	runs:    []Decor_Run, // valid until the next call
}

// Graphics is what the terminal can do with pictures.
Graphics :: struct {
	wanted: bool, // the host is to find out about pixels
	pixels: bool, // it shows them where picture.holders are
	cell:   [2]int, // width and height of one in pixels
	queue:  [dynamic]Upload, // for the host, which takes them out
}

// Upload gives the terminal the pixels of a picture, four bytes each. No
// pixels: it is not needed any more.
Upload :: struct {
	id:            u8, // not 0; the colour of the text that shows it
	columns, rows: int,
	width, height: int,
	pixels:        []u8, // owned
}

// CELL is the size that is assumed when a terminal does not tell.
@(private)
CELL :: [2]int{10, 20}

// want_graphics has the host find out what the terminal can do.
want_graphics :: proc(e: ^Editor) {
	e.graphics.wanted = true
}

// set_graphics is for the host, once the terminal has answered.
set_graphics :: proc(e: ^Editor, pixels: bool) {
	if e.graphics.pixels == pixels do return
	e.graphics.pixels = pixels
	for d in e.documents do look_again(d)
}

// set_cell is for the host: 0 when the terminal does not tell.
set_cell :: proc(e: ^Editor, width, height: int) {
	cell := [2]int{width, height} if width > 0 && height > 0 else CELL
	if cell == e.graphics.cell do return
	e.graphics.cell = cell
	for d in e.documents do look_again(d)
}

upload :: proc(e: ^Editor, u: Upload) {
	append(&e.graphics.queue, u)
}

// look_again has on_look called for d before the next frame that shows it.
look_again :: proc(d: ^Document) {
	d.look = {}
}

@(private)
_destroy_graphics :: proc(g: ^Graphics) {
	for u in g.queue do delete(u.pixels)
	delete(g.queue)
}
