package markup

// Text with a form, as decor for a document. The text is taken in pieces that
// do not depend on each other, so after an edit only the pieces it touched are
// worked out again. A piece counts bytes and lines from its own start.

import "core:hash"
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
	swaps:        []editor.Decor_Swap,
	frames:       []editor.Decor_Frame,
	spans:        []editor.Span,
	figures:      []editor.Decor_Figure,
	above:        editor.Decor_Frame,
	strings:      []u8, // what all of the above point into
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
	fresh := make([dynamic]Piece, 0, len(old) + 1)
	texts := make([dynamic]string, 0, len(old) + 1, context.temp_allocator)
	for rest := text; rest != ""; {
		size := _piece_end(rest) if render == nil else len(rest)
		part := rest[:size]
		append(&texts, part)
		append(&fresh, Piece{
			bytes = size, lines = strings.count(part, "\n"), hash = hash.fnv64a(transmute([]u8)part),
			blank_end = strings.has_suffix(part, "\n\n") || part == "\n",
		})
		rest = rest[size:]
	}
	same :: proc(a, b: Piece) -> bool {
		return a.bytes == b.bytes && a.hash == b.hash
	}
	head, tail := 0, 0
	for head < min(len(old), len(fresh)) && same(old[head], fresh[head]) {
		fresh[head] = old[head]
		head += 1
	}
	for tail < min(len(old), len(fresh)) - head && same(old[len(old) - 1 - tail], fresh[len(fresh) - 1 - tail]) {
		fresh[len(fresh) - 1 - tail] = old[len(old) - 1 - tail]
		tail += 1
	}
	for i in head ..< len(old) - tail do _free_piece(old[i])
	for i in head ..< len(fresh) - tail {
		out := out_make()
		if render == nil do _markdown(&out, texts[i], look)
		else do render(&out, texts[i], look, data)
		_keep(&fresh[i], &out)
	}
	delete(old)
	pieces^ = fresh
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

// Whole puts the pieces of a document together.
Whole :: struct {
	out:         Out,
	bytes, line: int, // where the next piece starts
	blank:       bool, // the line before that is empty
}

whole_make :: proc() -> Whole {
	return {out = out_make()}
}

add_pieces :: proc(w: ^Whole, pieces: []Piece) {
	for piece in pieces {
		if piece.above.behind != "" && w.blank {
			frame := piece.above
			frame.line = w.line - 1
			if n := len(w.out.frames); n > 0 && w.out.frames[n - 1].line == frame.line do w.out.frames[n - 1] = frame
			else do append(&w.out.frames, frame)
		}
		for swap in piece.swaps {
			append(&w.out.swaps, swap)
			last := &w.out.swaps[len(w.out.swaps) - 1]
			last.start += w.bytes
			last.end += w.bytes
		}
		for frame in piece.frames {
			append(&w.out.frames, frame)
			w.out.frames[len(w.out.frames) - 1].line += w.line
		}
		for span in piece.spans do append(&w.out.spans, editor.Span{span.start + w.bytes, span.end + w.bytes, span.style})
		for figure in piece.figures {
			append(&w.out.figures, figure)
			last := &w.out.figures[len(w.out.figures) - 1]
			last.first += w.line
			last.last += w.line
		}
		w.bytes += piece.bytes
		w.line += piece.lines
		w.blank = piece.blank_end
	}
}

@(private)
LAYER :: "markup"

// show_whole makes w the decor of d, whose whole text it must be for.
show_whole :: proc(d: ^editor.Document, w: ^Whole) {
	editor.set_decor(d, d.version, w.out.swaps[:], w.out.frames[:], w.out.figures[:])
	editor.set_spans(d, LAYER, d.version, w.out.spans[:])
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
