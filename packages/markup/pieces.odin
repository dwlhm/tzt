package markup

// Text with a form, as decor for a document. The text is taken in pieces that
// do not depend on each other, so after an edit only the pieces it touched are
// worked out again. A piece counts bytes and lines from its own start.

import "core:hash/xxhash"
import "core:strings"
import "tzt:editor"
import "tzt:layout"

// Look is how things are to be shown.
Look :: struct {
	theme:     editor.Theme,
	highlight: editor.Highlight,
	width:     int, // of a row
	emoji:     bool,
	indent:    string, // stands before every row
	pictures:  editor.Pictures,
	document:  ^editor.Document, // that this is for
	base:      string, // the directory that addresses are seen from
}

look_of :: proc(e: ^editor.Editor, d: ^editor.Document, base: string, indent := "") -> Look {
	return {e.theme, e.highlight, d.look.width, d.look.emoji, indent, e.pictures, d, base}
}

// Out takes the decor of one piece. Swaps, frames and spans must come in the
// order of the text. Strings are borrowed until the piece is kept.
Out :: struct {
	swaps:   [dynamic]editor.Decor_Swap,
	frames:  [dynamic]editor.Decor_Frame,
	spans:   [dynamic]editor.Span,
	figures: [dynamic]editor.Decor_Figure,
	above:   editor.Decor_Frame, // for the line before the piece, if that is empty; behind "": none
}

out_make :: proc() -> Out {
	return {
		swaps   = make([dynamic]editor.Decor_Swap, context.temp_allocator),
		frames  = make([dynamic]editor.Decor_Frame, context.temp_allocator),
		spans   = make([dynamic]editor.Span, context.temp_allocator),
		figures = make([dynamic]editor.Decor_Figure, context.temp_allocator),
	}
}

Piece :: struct {
	bytes, lines: int, // lines: how many line breaks it has
	hash:         u64,
	blank_end:    bool, // its last line is empty
	line_end:     bool, // it ends with a line break
	swaps:       []editor.Decor_Swap,
	frames:       []editor.Decor_Frame,
	spans:        []editor.Span,
	figures:      []editor.Decor_Figure,
	above:        editor.Decor_Frame,
	strings:      []u8, // what all of the above point into
	place:        int, // among those that a Whole shows, from 1 on; 0: it does not
}

// Render works out the decor of one piece.
Render :: proc(out: ^Out, text: string, look: Look, data: rawptr)

pieces_free :: proc(pieces: ^[dynamic]Piece) {
	for piece in pieces do _free_piece(piece)
	delete(pieces^)
	pieces^ = nil
}

@(private)
_free_piece :: proc(piece: Piece) {
	delete(piece.swaps)
	delete(piece.frames)
	delete(piece.spans)
	for figure in piece.figures do delete(figure.runs)
	delete(piece.figures)
	delete(piece.strings)
}

// refresh makes pieces fit text, which must start at the start of a line. What
// is the same at both ends as before is kept; after a change of the look, clear
// pieces first. For Markdown (render nil) text is taken apart, else it is one
// piece, and data goes to render.
refresh :: proc(pieces: ^[dynamic]Piece, text: string, look: Look, render: Render = nil, data: rawptr = nil) {
	old := pieces^
	is_at :: proc(piece: Piece, text: string, at: int) -> bool {
		return at >= 0 && at + piece.bytes <= len(text) && _hash(text[at:at + piece.bytes]) == piece.hash
	}
	head, tail := 0, 0
	at, behind := 0, len(text) // where the pieces kept at the start end, and those at the end start
	for head < len(old) && is_at(old[head], text, at) {
		at += old[head].bytes
		head += 1
	}
	if head == len(old) && at == len(text) do return
	// Where a piece ends can depend on the first line of the next one.
	if head > 0 {
		head -= 1
		at -= old[head].bytes
	}
	for tail < len(old) - head && behind - old[len(old) - 1 - tail].bytes >= at && is_at(old[len(old) - 1 - tail], text, behind - old[len(old) - 1 - tail].bytes) {
		tail += 1
		behind -= old[len(old) - tail].bytes
	}

	// Taking apart starts anew with every piece. So once it comes to where an
	// old one starts that has the same text behind it, all of that is the same.
	fresh := make([dynamic]Piece, 0, len(old), context.temp_allocator)
	for {
		for behind < at {
			behind += old[len(old) - tail].bytes
			tail -= 1
		}
		if behind == at do break
		size := _piece_end(text[at:]) if render == nil else len(text) - at
		part := text[at:at + size]
		piece := Piece{
			bytes = size, lines = strings.count(part, "\n"), hash = _hash(part),
			blank_end = strings.has_suffix(part, "\n\n") || part == "\n",
			line_end = strings.has_suffix(part, "\n"),
		}
		// The one that was gone back to mostly ends where it did.
		if len(fresh) == 0 && head < len(old) - tail && old[head].bytes == size && old[head].hash == piece.hash {
			head += 1
			at += size
			continue
		}
		out := out_make()
		if render == nil do _markdown(&out, part, look)
		else do render(&out, part, look, data)
		_keep(&piece, &out)
		append(&fresh, piece)
		at += size
	}
	for piece in old[head:len(old) - tail] do _free_piece(piece)
	changed := len(old) - tail
	count := head + len(fresh) + tail
	resize(pieces, max(len(old), count))
	copy(pieces[head + len(fresh):], pieces[changed:changed + tail])
	copy(pieces[head:], fresh[:])
	resize(pieces, count)
}

@(private)
_hash :: proc(text: string) -> u64 {
	return xxhash.XXH3_64_default(transmute([]u8)text)
}

// _keep copies out, whose strings are not the piece's own, into piece.
@(private)
_keep :: proc(piece: ^Piece, out: ^Out) {
	frame_texts :: proc(frame: ^editor.Decor_Frame) -> [5]^string {
		return {&frame.first, &frame.rest, &frame.fill, &frame.tail, &frame.behind}
	}
	size := 0
	for swap in out.swaps do size += len(swap.text)
	for &frame in out.frames do for text in frame_texts(&frame) do size += len(text^)
	for text in frame_texts(&out.above) do size += len(text^)
	for figure in out.figures do for run in figure.runs do size += len(run.text)
	piece.strings = make([]u8, size)
	used := 0
	move :: proc(piece: ^Piece, used: ^int, text: ^string) {
		start := used^
		used^ += copy(piece.strings[start:], text^)
		text^ = string(piece.strings[start:used^])
	}
	for &swap in out.swaps do move(piece, &used, &swap.text)
	for &frame in out.frames do for text in frame_texts(&frame) do move(piece, &used, text)
	for text in frame_texts(&out.above) do move(piece, &used, text)
	piece.above = out.above
	piece.swaps = make([]editor.Decor_Swap, len(out.swaps))
	piece.frames = make([]editor.Decor_Frame, len(out.frames))
	piece.spans = make([]editor.Span, len(out.spans))
	copy(piece.swaps, out.swaps[:])
	copy(piece.frames, out.frames[:])
	copy(piece.spans, out.spans[:])
	piece.figures = make([]editor.Decor_Figure, len(out.figures))
	for figure, i in out.figures {
		piece.figures[i] = figure
		piece.figures[i].runs = make([]editor.Decor_Run, len(figure.runs))
		copy(piece.figures[i].runs, figure.runs)
		for &run in piece.figures[i].runs do move(piece, &used, &run.text)
	}
}

// Whole is what a document shows: how many pieces, how long they are together,
// and the version that they are for. The pieces know their places in it.
Whole :: struct {
	count:   int, // 0: nothing is shown yet
	size:    editor.Decor_Place,
	version: u64,
}

@(private)
LAYER :: "markup"

// show_whole makes parts, which together are for all of the text, the decor of
// d. w is what it showed before, and only what differs from that is made again.
show_whole :: proc(d: ^editor.Document, w: ^Whole, parts: ..[]Piece) {
	pieces := make([dynamic]^Piece, 0, max(w.count, len(parts)) + 1, context.temp_allocator)
	for part in parts do for &piece in part do append(&pieces, &piece)
	count := len(pieces)
	is_there := w.count > 0 && _shows(d, w.version)
	if !is_there do w^ = {}

	from: editor.Decor_Place
	head, tail := 0, 0
	if is_there {
		for head < count && pieces[head].place == head + 1 {
			from = _after(from, pieces[head])
			head += 1
		}
		for tail < count - head && pieces[count - 1 - tail].place == w.count - tail do tail += 1
		// A piece says how the line above it looks, so one more is made again at
		// both ends. So are those that share a line, as parts can meet inside one.
		for more := true; more && head > 0; more = head > 0 && !pieces[head - 1].line_end {
			head -= 1
			from.bytes -= pieces[head].bytes
			from.lines -= pieces[head].lines
		}
		for more := true; more && tail > 0; more = tail > 0 && !pieces[count - tail - 1].line_end do tail -= 1
	}
	behind: editor.Decor_Place
	for piece in pieces[count - tail:] do behind = _after(behind, piece)

	out := out_make()
	at, blank := from, false
	for piece in pieces[head:count - tail] {
		if blank do _put_above(&out, at.lines - 1, piece)
		_put_piece(&out, at, piece)
		at = _after(at, piece)
		blank = piece.blank_end
	}
	if tail > 0 && blank do _put_above(&out, at.lines - 1, pieces[count - tail])

	old_to := editor.Decor_Place{w.size.bytes - behind.bytes, w.size.lines - behind.lines}
	if is_there {
		new_to := at
		// The last line has no line break, but it can have a frame.
		if tail == 0 do old_to.lines, new_to.lines = old_to.lines + 1, new_to.lines + 1
		editor.change_decor(d, d.version, from, old_to, new_to, out.swaps[:], out.frames[:], out.figures[:])
		editor.change_spans(d, LAYER, d.version, from.bytes, old_to.bytes, at.bytes, out.spans[:])
	} else {
		editor.set_decor(d, d.version, out.swaps[:], out.frames[:], out.figures[:])
		editor.set_spans(d, LAYER, d.version, out.spans[:])
	}
	for piece, i in pieces[head:] do piece.place = head + i + 1
	w^ = {count, {at.bytes + behind.bytes, at.lines + behind.lines}, d.version}
}

// _shows tells whether d still has what was made for version.
@(private)
_shows :: proc(d: ^editor.Document, version: u64) -> bool {
	if d.decor.version != version do return false
	for layer in d.layers do if layer.name == LAYER do return layer.version == version
	return false
}

@(private)
_after :: proc(at: editor.Decor_Place, piece: ^Piece) -> editor.Decor_Place {
	return {at.bytes + piece.bytes, at.lines + piece.lines}
}

@(private)
_put_above :: proc(out: ^Out, line: int, piece: ^Piece) {
	if piece.above.behind == "" do return
	frame := piece.above
	frame.line = line
	if n := len(out.frames); n > 0 && out.frames[n - 1].line == line do out.frames[n - 1] = frame
	else do append(&out.frames, frame)
}

// _put_piece adds the decor of piece, which starts at at. On a line that it
// shares with the piece before, the frame or figure of that one stays.
@(private)
_put_piece :: proc(out: ^Out, at: editor.Decor_Place, piece: ^Piece) {
	for swap in piece.swaps {
		append(&out.swaps, swap)
		last := &out.swaps[len(out.swaps) - 1]
		last.start += at.bytes
		last.end += at.bytes
	}
	for frame in piece.frames {
		if n := len(out.frames); n > 0 && out.frames[n - 1].line == frame.line + at.lines do continue
		append(&out.frames, frame)
		out.frames[len(out.frames) - 1].line += at.lines
	}
	for span in piece.spans do append(&out.spans, editor.Span{span.start + at.bytes, span.end + at.bytes, span.style})
	for figure in piece.figures {
		if n := len(out.figures); n > 0 && out.figures[n - 1].last == figure.first + at.lines do continue
		append(&out.figures, figure)
		last := &out.figures[len(out.figures) - 1]
		last.first += at.lines
		last.last += at.lines
	}
}

hide_whole :: proc(d: ^editor.Document) {
	editor.clear_decor(d)
	editor.clear_spans(d, LAYER)
}

// Line is one line of a piece, without its line break.
Line :: struct {
	start, end: int,
}

lines_of :: proc(text: string) -> []Line {
	lines := make([dynamic]Line, context.temp_allocator)
	start := 0
	for start < len(text) {
		end := strings.index_byte(text[start:], '\n')
		end = len(text) if end < 0 else start + end
		append(&lines, Line{start, end})
		start = end + 1
	}
	return lines[:]
}

// put_frame gives line the indent of the look, with first and rest after it.
put_frame :: proc(out: ^Out, look: Look, line: int, first, rest: string, style: editor.Style) -> ^editor.Decor_Frame {
	join :: proc(a, b: string) -> string {
		return a if b == "" else b if a == "" else strings.concatenate({a, b}, context.temp_allocator)
	}
	append(&out.frames, editor.Decor_Frame{line = line, first = join(look.indent, first), rest = join(look.indent, rest), style = style})
	return &out.frames[len(out.frames) - 1]
}

put_swap :: proc(out: ^Out, start, end: int, text: string, style: editor.Style) {
	if start < end do append(&out.swaps, editor.Decor_Swap{start, end, text, style})
}

put_span :: proc(out: ^Out, start, end: int, style: editor.Style) {
	if start < end && style != {} do append(&out.spans, editor.Span{start, end, style})
}

@(private)
_with :: proc(base, more: editor.Style) -> editor.Style {
	style := base
	if more.fg != 0 do style.fg = more.fg
	if more.bg != 0 do style.bg = more.bg
	style.attrs += more.attrs
	return style
}

// is_short tells whether a line may have swaps.
is_short :: proc(line: Line) -> bool {
	return line.end - line.start <= layout.SEGMENT
}
