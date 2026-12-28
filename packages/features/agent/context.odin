package agent

// :agent-send puts what the person looks at into the prompt, as text with the
// path and the lines it came from. It sends nothing: the person sees it, can
// change it, and sends it with :w.

import "core:fmt"
import "core:strings"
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
	if turn := _turn(t); turn != nil {
		append(&t.next, strings.clone(text))
		editor.say(e, "%s is still at work; this is in the next prompt", t.name)
		return
	}
	talk := _document(t)
	editor.show(e, talk)
	size := rope.length(talk.text)
	head := "\n" if size > 0 && rope.line_start(talk.text, rope.line_count(talk.text) - 1) != size else ""
	editor.insert(e, size, size, fmt.tprintf("%s%s\n", head, text))
	if what == "diagnostics" do editor.say(e, "%d diagnostics are in the prompt; :w sends it", count)
	else do editor.say(e, "%d lines are in the prompt; :w sends it", last - first + 1)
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
			fmt.sbprintf(b, "%s:%d: %s\n", label, note.line + 1, note.text)
			count += 1
		}
	}
	return count
}
