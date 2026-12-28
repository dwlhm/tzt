package markdown

// Markdown files are shown with a form: headings, lists, tables and boxes
// around code. The file stays as it is, and so does the line that is typed in.

import "core:path/filepath"
import "core:strings"
import "tzt:editor"
import "tzt:markup"
import "tzt:rope"

// MAX_BYTES is the longest file shown like this. All of it is looked through
// with every key, so its size is time per key.
MAX_BYTES :: 64 * 1024

Markdown :: struct {
	files: map[u64]File, // by the id of the document
}

@(private)
File :: struct {
	pieces: [dynamic]markup.Piece,
	whole:  markup.Whole,
}

add :: proc(e: ^editor.Editor) -> ^Markdown {
	m := new(Markdown)
	editor.add_hook(e, {on_open = _show, on_change = _show, on_save = _show, on_look = _look_anew, on_close = _forget, data = m})
	return m
}

remove :: proc(m: ^Markdown) {
	for _, &file in m.files do markup.pieces_free(&file.pieces)
	delete(m.files)
	free(m)
}

@(private)
_is_markdown :: proc(d: ^editor.Document) -> bool {
	if strings.contains(d.path, "://") do return false // about a file, but not its text
	switch filepath.ext(d.path) {
	case ".md", ".markdown":
		return rope.length(d.text) <= MAX_BYTES
	}
	return false
}

@(private)
_show :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	m := (^Markdown)(data)
	if !_is_markdown(d) {
		if d.id in m.files {
			markup.hide_whole(d)
			_forget(e, data, d)
		}
		return
	}
	if d.look == {} do return // it was not drawn yet; then _look_anew comes
	file := m.files[d.id]
	text := string(rope.read(d.text, 0, make([]u8, rope.length(d.text), context.temp_allocator)))
	markup.refresh(&file.pieces, text, markup.look_of(e, d, filepath.dir(d.path)))
	markup.show_whole(d, &file.whole, file.pieces[:])
	m.files[d.id] = file
}

@(private)
_look_anew :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	_forget(e, data, d)
	_show(e, data, d)
}

@(private)
_forget :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	m := (^Markdown)(data)
	file, ok := m.files[d.id]
	if !ok do return
	markup.pieces_free(&file.pieces)
	delete_key(&m.files, d.id)
}
