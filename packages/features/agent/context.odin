package agent

// :agent-send puts what the person looks at into the prompt, as text with the
// path and the lines it came from. It sends nothing: the person sees it, can
// change it, and sends it with :w.

import "core:fmt"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

// CONTEXT_MAX is the most that is put into a prompt at once.
@(private)
CONTEXT_MAX :: 1024 * 1024

@(private)
_cmd_send :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	d := e.current
	what := strings.trim_space(arguments)
	if what != "" && what != "all" && what != "diagnostics" {
		editor.fail(e, "Usage: agent-send [all or diagnostics]")
		return
	}
	for t in a.talks do if t.document == d.id {
		editor.fail(e, "This is the conversation itself; :w sends the prompt")
		return
	}
	selected := d.view.selection
	first, last := 0, layout.last_line(d.text)
	switch {
	case what != "":
	case e.mode == editor.VISUAL_BLOCK:
		editor.fail(e, "A block cannot be sent; select lines with V")
		return
	case selected[1] > selected[0]:
		first, last = rope.line_of(d.text, selected[0]), rope.line_of(d.text, selected[1] - 1)
	case strings.has_prefix(d.path, "/"):
		first = min(rope.line_of(d.text, d.view.cursor), last)
		last = first
	}
	if rope.line_end(d.text, last) - rope.line_start(d.text, first) > CONTEXT_MAX {
		editor.fail(e, "That is more than 1 MiB; select less")
		return
	}
	t := _want_talk(a, "")
	if t == nil do return

	label := d.path if d.path != "" else "[new document]"
	if within, ok := _within(t.cwd, label); ok do label = within
	b := strings.builder_make(context.temp_allocator)
	count := 0
	if what != "diagnostics" {
		_write_lines(&b, d, label, first, last)
		count = _write_notes(&b, d, label, first, last)
	} else if count = _write_notes(&b, d, label, first, last); count == 0 {
		editor.fail(e, "There are no diagnostics in %s", label)
		return
	}
	text := strings.to_string(b)
	if _occupied(t) {
		append(&t.next, strings.clone(text))
		editor.say(e, "%s is still at work; this is in the next prompt", t.name)
		return
	}
	talk := _document(t)
	editor.show(e, talk)
	_wake(t)
	size := rope.length(talk.text)
	head := "\n" if size > 0 && rope.line_start(talk.text, rope.line_count(talk.text) - 1) != size else ""
	editor.insert(e, size, size, fmt.tprintf("%s%s\n", head, text))
	if what == "diagnostics" do editor.say(e, "%d diagnostics are in the prompt; :w sends it", count)
	else do editor.say(e, "%d lines are in the prompt; :w sends it", last - first + 1)
}

// HERE stands before the place the person came from.
@(private)
HERE :: "Open in the editor: "

// _mention names the file from, and the line of its cursor, at the top of the
// prompt, so that "this file" says something. There is one such line in a
// prompt: it follows the person, and once it was deleted that file is not named
// again. During a turn it waits for the next prompt.
@(private)
_mention :: proc(t: ^Talk, from: ^editor.Document) {
	d := _document(t)
	if d == nil || d.saving do return // that prompt is on its way
	label := from.path
	if within, ok := _within(t.cwd, label); ok do label = within
	line := min(rope.line_of(from.text, from.view.cursor), layout.last_line(from.text)) + 1
	here := fmt.aprintf("%s%s:%d", HERE, label, line)
	area := t.area
	before := area.here
	defer delete(before)
	sync.lock(&area.mutex)
	area.here = here
	start := _prompt_start(area, d.text)
	sync.unlock(&area.mutex)
	if start < 0 do return

	prompt := string(rope.read(d.text, start, make([]u8, rope.length(d.text) - start, context.temp_allocator)))
	blank := strings.trim_space(prompt) == ""
	at, end, text := start, start, fmt.tprintf("%s\n\n", here)
	if before != "" {
		if old := _line_in(prompt, before); old >= 0 {
			at, end, text = start + old, start + old + len(before), here
		} else if _file_of(before) == _file_of(here) {
			return
		}
	}
	node := rope.from_bytes(&t.a.e.pool, transmute([]u8)text)
	defer rope.release(&t.a.e.pool, node)
	unchanged := !editor.modified(d)
	editor.change_document(t.a.e, d, {{at, end, node}})
	if unchanged do d.saved = d.state // nobody would miss it
	if blank do editor.move(d, rope.length(d.text))
}

// _line_in returns where line stands in text as a line of its own, or -1.
@(private)
_line_in :: proc(text, line: string) -> int {
	for from := 0; from < len(text); {
		at := strings.index(text[from:], line)
		if at < 0 do return -1
		at += from
		end := at + len(line)
		if (at == 0 || text[at - 1] == '\n') && (end == len(text) || text[end] == '\n') do return at
		from = end
	}
	return -1
}

// _file_of returns a line of _mention without the number.
@(private)
_file_of :: proc(here: string) -> string {
	return here[:strings.last_index_byte(here, ':')]
}

@(private)
_write_lines :: proc(b: ^strings.Builder, d: ^editor.Document, label: string, first, last: int) {
	fmt.sbprintf(b, "%s:%d", label, first + 1)
	if last > first do fmt.sbprintf(b, "-%d", last + 1)
	if editor.modified(d) && strings.has_prefix(d.path, "/") do strings.write_string(b, " (with unsaved changes)")
	lines := strings.builder_make(context.temp_allocator)
	flow := layout.Flow{text = d.text, width = 1, margin = d.source.margin}
	for line in first ..= last {
		start, end := layout.text_start(flow, line), rope.line_end(d.text, line)
		strings.write_bytes(&lines, rope.read(d.text, start, make([]u8, end - start, context.temp_allocator)))
		strings.write_byte(&lines, '\n')
	}
	// The fence is longer than any in the text.
	longest, run := 0, 0
	for c in lines.buf {
		run = run + 1 if c == '`' else 0
		longest = max(longest, run)
	}
	fence := strings.repeat("`", max(longest + 1, 3), context.temp_allocator)
	fmt.sbprintf(b, "\n%s\n%s%s\n", fence, strings.to_string(lines), fence)
}

@(private)
_write_notes :: proc(b: ^strings.Builder, d: ^editor.Document, label: string, first, last: int) -> int {
	count := 0
	for layer in d.notes {
		if layer.version != d.version do continue
		for note in layer.notes {
			if note.line < first || note.line > last do continue
			// It is no text of the person: it must not send a file along.
			text, _ := strings.replace_all(note.text, "![", "! [", context.temp_allocator)
			fmt.sbprintf(b, "%s:%d: %s\n", label, note.line + 1, text)
			count += 1
		}
	}
	return count
}
