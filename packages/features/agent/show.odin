package agent

// How a conversation looks. The text of the document says it all and stays as
// it is, since it is what is sent, searched and copied. What each part of it
// is gets written down when it is added, so nothing that an agent says can
// pass for something else.

import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:markup"
import "tzt:rope"

// MEASURE is how wide rows get: longer ones are hard to read.
@(private)
MEASURE :: 88

@(private)
INDENT :: "  "

@(private)
Part_Kind :: enum {
	Intro,
	You, // the line above a prompt
	They, // the line above an answer
	Prompt,
	Said,
	Thought,
	Work, // a tool at work, a plan, a question
	Result, // of a tool
	Note, // from tzt itself
	Stop, // the same, why there is no more
	Trouble, // the same, what went wrong
	Changes, // the files a turn changed
}

@(private)
Outcome :: enum {
	Open,
	Good,
	Bad,
	Stopped, // the person wanted no more of it
}

// Passage is a part of a conversation. It goes to the start of the next one.
@(private)
Passage :: struct {
	kind:    Part_Kind,
	start:   int,
	outcome: Outcome, // of the tool
	paired:  bool, // a result right below its tool: they are folded as one
	pictured: bool, // the result has a picture, so it stays open
	folded:  bool, // that was done, and is the person's from then on
	info:    string, // for They, on the right
	pieces:  [dynamic]markup.Piece,
}

// Page is all parts of a conversation. A part stays in it even when all its
// text was deleted, so an index is good for ever.
@(private)
Page :: struct {
	parts:   [dynamic]Passage,
	version: u64, // of the text that the starts are for
	dirty:   int, // what is before this is shown as it should be
	whole:   markup.Whole,
}

@(private)
_free_page :: proc(page: ^Page) {
	for &part in page.parts {
		markup.pieces_free(&part.pieces)
		delete(part.info)
	}
	delete(page.parts)
}

// _start_part makes what is added from now on a part of its own.
@(private)
_start_part :: proc(page: ^Page, d: ^editor.Document, kind: Part_Kind) {
	_follow_edits(page, d)
	append(&page.parts, Passage{kind = kind, start = rope.length(d.text)})
}

// _follow_edits moves the starts along with what the person changed.
@(private)
_follow_edits :: proc(page: ^Page, d: ^editor.Document) {
	if d.version == page.version do return
	_, change, ok := buffer.changes_since(&d.buffer, page.version)
	page.version = d.version
	if !ok do return
	page.dirty = min(page.dirty, change.first)
	for &part in page.parts {
		switch {
		case part.start <= change.first:
		case part.start >= change.old_end: part.start += change.new_end - change.old_end
		case: part.start = change.new_end
		}
	}
}

@(private)
_part_end :: proc(page: ^Page, d: ^editor.Document, index: int) -> int {
	return page.parts[index + 1].start if index + 1 < len(page.parts) else rope.length(d.text)
}

// _repaint has part index worked out again.
@(private)
_repaint :: proc(page: ^Page, index: int) {
	markup.pieces_free(&page.parts[index].pieces)
	page.dirty = min(page.dirty, page.parts[index].start)
}

@(private)
_on_look :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	a := (^Agent)(data)
	if t := _shown_in(a, d); t != nil {
		for i in 0 ..< len(t.area.page.parts) do _repaint(&t.area.page, i)
		_show_page(t, d)
	}
}

// _show_page brings the screen up to the text.
@(private)
_show_page :: proc(t: ^Talk, d: ^editor.Document) {
	page := &t.area.page
	_follow_edits(page, d)
	look := markup.look_of(t.a.e, d, t.cwd, INDENT)
	pieces := make([][]markup.Piece, len(page.parts), context.temp_allocator)
	for &part, i in page.parts {
		end := _part_end(page, d, i)
		if end >= page.dirty {
			text := string(rope.read(d.text, part.start, make([]u8, end - part.start, context.temp_allocator)))
			render: markup.Render
			switch part.kind {
			case .Prompt, .Said: // Markdown
			case .You, .They: render = _render_head
			case .Thought: render = _render_thought
			case .Work, .Result: render = _render_work
			case .Intro, .Note, .Stop, .Trouble, .Changes: render = _render_note
			}
			markup.refresh(&part.pieces, text, look, render, &part)
		}
		pieces[i] = part.pieces[:]
	}
	page.dirty = max(int)
	markup.show_whole(d, &page.whole, ..pieces)

	// The newest part may still grow, and is read while it does.
	for &part, i in page.parts do if !part.folded && i + 1 < len(page.parts) && i != _newest(t) {
		#partial switch part.kind {
		case .Thought:
		case .Work, .Result:
			if part.outcome != .Good || part.pictured do continue
			if page.parts[i + 1].paired { // that one does it
				part.folded = true
				continue
			}
		case:
			continue
		}
		part.folded = true
		if range, ok := _part_fold(page, d.text, i); ok do editor.fold_lines(t.a.e, d, range)
	}
}

// _part_fold returns the lines below the first one of a part that can be
// folded. A tool and its result have one fold.
@(private)
_part_fold :: proc(page: ^Page, text: ^rope.Node, index: int) -> (range: editor.Line_Range, ok: bool) {
	first, last := index, index
	if page.parts[index].paired do first -= 1
	if index + 1 < len(page.parts) && page.parts[index + 1].paired do last += 1
	#partial switch page.parts[first].kind {
	case .Thought, .Work, .Result:
	case: return
	}
	start := page.parts[first].start
	end := page.parts[last + 1].start if last + 1 < len(page.parts) else rope.length(text)
	body := string(rope.read(text, start, make([]u8, end - start, context.temp_allocator)))
	head := len(body) - len(strings.trim_left_space(body))
	body = strings.trim_right_space(body)
	if head >= len(body) do return
	range.first = rope.line_of(text, start + head) + 1
	range.last = rope.line_of(text, start + len(body))
	return range, range.last >= range.first
}

// _block is for the keys that fold.
@(private)
_block :: proc(state: rawptr, text: ^rope.Node, line: int) -> (range: editor.Line_Range, ok: bool) {
	page := &(^Area)(state).page
	at := rope.line_start(text, line)
	#reverse for part, i in page.parts do if part.start <= at {
		range = _part_fold(page, text, i) or_return
		return range, line >= range.first - 1 && line <= range.last
	}
	return
}

// _icon is a picture, or a sign of one column for who does not want those.
@(private)
_icon :: proc(look: markup.Look, picture, sign: string) -> string {
	return strings.concatenate({picture if look.emoji else sign, " "}, context.temp_allocator)
}

// _render_head draws "=== name ===" as a line over the whole width.
@(private)
_render_head :: proc(out: ^markup.Out, text: string, look: markup.Look, data: rawptr) {
	EDGE :: "==="
	part := (^Passage)(data)
	name := strings.trim_right(text, "\n")
	if len(name) < 2 * len(EDGE) + 2 || !strings.has_prefix(name, EDGE + " ") || !strings.has_suffix(name, " " + EDGE) do return
	if strings.index_byte(name, '\n') >= 0 || !markup.is_short({0, len(name)}) do return
	style := look.theme.mine if part.kind == .You else look.theme.theirs
	icon := _icon(look, "🧑", "●") if part.kind == .You else _icon(look, "🤖", "◆")
	markup.put_swap(out, 0, len(EDGE) + 1, "", {})
	markup.put_span(out, len(EDGE) + 1, len(name) - len(EDGE) - 1, style)
	markup.put_swap(out, len(name) - len(EDGE) - 1, len(name), " ", {})
	line := look
	line.indent = ""
	frame := markup.put_frame(out, line, 0, strings.concatenate({"━━ ", icon}, context.temp_allocator), "", style)
	frame.fill = "━"
	if part.info != "" do frame.tail = strings.concatenate({" ", part.info, " ━━"}, context.temp_allocator)
}

@(private)
_render_thought :: proc(out: ^markup.Out, text: string, look: markup.Look, _: rawptr) {
	style := editor.Style{fg = look.theme.faint.fg, attrs = {.Italic}}
	for line, i in markup.lines_of(text) {
		markup.put_frame(out, look, i, "", "", {})
		start := line.start
		if i == 0 && strings.has_prefix(text, THINKING) && markup.is_short(line) {
			start += len(THINKING)
			markup.put_swap(out, line.start, start, _icon(look, "💭", "◇"), style)
		}
		markup.put_inline(out, text, look.theme, start, line.end, style, markup.is_short(line))
	}
}

// _render_note is for what tzt says itself, in brackets.
@(private)
_render_note :: proc(out: ^markup.Out, text: string, look: markup.Look, data: rawptr) {
	theme := look.theme
	style, icon := theme.faint, ""
	#partial switch (^Passage)(data).kind {
	case .Stop: style, icon = theme.warn, _icon(look, "🛑", "■")
	case .Trouble: style, icon = theme.bad, _icon(look, "❌", "✗")
	case .Changes: style, icon = theme.warn, _icon(look, "📝", "✎")
	}
	bracket := false
	for line, i in markup.lines_of(text) {
		markup.put_frame(out, look, i, "", "", {})
		start, end := line.start, line.end
		if !markup.is_short(line) || start == end {
			markup.put_span(out, start, end, style)
			continue
		}
		if text[start] == '[' && !bracket {
			bracket = true
			markup.put_swap(out, start, start + 1, icon, style)
			start += 1
		}
		closes := bracket && text[end - 1] == ']' && end > start
		if closes do end -= 1
		markup.put_span(out, start, end, style)
		if closes {
			markup.put_swap(out, end, end + 1, "", {})
			bracket = false
			style = theme.faint // what follows are details
		}
	}
}

// TOOL_ICONS are for the kinds of tools the protocol knows, and for what tzt
// does for an agent.
@(private)
TOOL_ICONS := [?]struct {
	word, picture, sign: string,
} {
	{"read", "📖", "▤"},
	{"edit", "📝", "✎"},
	{"wrote", "📝", "✎"},
	{"delete", "🧹", "⌫"},
	{"move", "📦", "→"},
	{"search", "🔍", "⌕"},
	{"execute", "🔧", "$"},
	{"think", "💭", "◇"},
	{"fetch", "🌐", "↓"},
	{"subagent", "🧩", "⧉"},
	{"terminal", "💻", "$"},
}

// PICTURE starts the line of a picture that the agent sent.
@(private)
PICTURE :: "![image](" + markup.KEPT

@(private)
_render_work :: proc(out: ^markup.Out, text: string, look: markup.Look, data: rawptr) {
	part := (^Passage)(data)
	theme := look.theme
	inside := false // of a difference
	for line, i in markup.lines_of(text) {
		body := text[line.start:line.end]
		if !markup.is_short(line) {
			markup.put_frame(out, look, i, "", "", {})
			markup.put_span(out, line.start, line.end, theme.faint)
			continue
		}
		if part.pictured && strings.has_prefix(body, "  " + PICTURE) && markup.put_picture(out, text, line, i, look) do continue
		if strings.has_prefix(body, "  ") {
			_render_output(out, text, line, i, look, part, &inside)
			continue
		}
		frame := markup.put_frame(out, look, i, "", "   ", {})
		switch {
		case strings.has_prefix(body, "* "):
			_render_step(out, line, body, look)
			if i == 0 && part.kind == .Work do switch part.outcome {
			case .Open:
			case .Good: frame.behind, frame.behind_style = " ✓", theme.good
			case .Bad: frame.behind, frame.behind_style = " ✗ failed", theme.bad
			case .Stopped: frame.behind, frame.behind_style = " ■ stopped", theme.faint
			}
		case strings.has_prefix(body, "? "):
			markup.put_swap(out, line.start, line.start + 2, _icon(look, "❓", "?"), theme.warn)
			markup.put_span(out, line.start + 2, line.end, theme.warn)
		case body == PLAN:
			markup.put_swap(out, line.start, line.end, _icon(look, "📋", "≡"), theme.heading)
			frame.behind, frame.behind_style = "Plan", theme.heading
		}
	}
}

// _render_step shows a line like "* read: a file".
@(private)
_render_step :: proc(out: ^markup.Out, line: markup.Line, body: string, look: markup.Look) {
	theme := look.theme
	word, colon, _ := strings.partition(body[2:], ": ")
	start := line.start + 2 + len(word) + len(colon)
	switch {
	case colon != "" && word == "completed":
		markup.put_swap(out, line.start, start, "✓ ", theme.good)
		markup.put_span(out, start, line.end, theme.faint)
		return
	case colon != "" && word == "failed":
		markup.put_swap(out, line.start, start, "✗ ", theme.bad)
		markup.put_span(out, start, line.end, theme.bad)
		return
	case colon != "" && word == STOPPED:
		markup.put_swap(out, line.start, start, "■ ", theme.faint)
		markup.put_span(out, start, line.end, theme.faint)
		return
	case strings.has_prefix(body, REFUSED):
		markup.put_swap(out, line.start, line.start + 2, "✗ ", theme.bad)
		markup.put_span(out, line.start + 2, line.end, theme.bad)
		return
	}
	first, _, _ := strings.partition(body[2:], " ")
	first = strings.trim_suffix(first, ":")
	icon := _icon(look, "🔹", "◆")
	hide := false
	for known in TOOL_ICONS do if known.word == first {
		icon = _icon(look, known.picture, known.sign)
		// The picture says what kind it is, unless there is nothing else.
		hide = colon != "" && word == first && start < line.end
	}
	markup.put_swap(out, line.start, start if hide else line.start + 2, icon, theme.type_name)
}

// _render_output shows a line that belongs to the one above it.
@(private)
_render_output :: proc(out: ^markup.Out, text: string, line: markup.Line, index: int, look: markup.Look, part: ^Passage, inside: ^bool) {
	theme := look.theme
	body := text[line.start:line.end]
	bad := part.outcome == .Bad && part.kind == .Result
	if bad {
		markup.put_frame(out, look, index, "│ ", "│ ", theme.bad)
		markup.put_swap(out, line.start, line.start + 2, "", {})
	} else {
		markup.put_frame(out, look, index, "", "  ", {})
	}
	rest := body[2:]
	for box in ([?]struct {
		text, sign: string,
		style:      editor.Style,
	} {
		{"[x] ", "☑ ", theme.good},
		{"[>] ", "▶ ", theme.warn},
		{"[ ] ", "☐ ", theme.faint},
	}) {
		if part.kind == .Work && strings.has_prefix(rest, box.text) {
			markup.put_swap(out, line.start + 2, line.start + 2 + len(box.text), box.sign, box.style)
			return
		}
	}
	style := theme.faint
	if strings.has_prefix(rest, "@@ ") {
		inside^, style = true, theme.type_name
	} else if inside^ && rest != "" do switch rest[0] {
	case '+': style = theme.sign_add
	case '-': style = theme.sign_delete
	case ' ', '\\':
	case: inside^ = false
	}
	markup.put_span(out, line.start, line.end, style)
}
