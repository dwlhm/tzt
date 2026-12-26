package buffers

// Open buffer listing (:ls, :buffers), switching (:b, :buffer), and closing (:bd, :bdelete).

import "core:fmt"
import "core:strconv"
import "core:strings"
import "tzt:editor"

@(private)
BUFFER_NAME :: "[buffers]"

@(private)
List_State :: struct {
	docs: [dynamic]^editor.Document,
}

add :: proc(e: ^editor.Editor) {
	cmds := [?]struct {
		name: string,
		run:  proc(e: ^editor.Editor, data: rawptr, arguments: string, force: bool),
	} {
		{"ls", list},
		{"buffers", list},
		{"b", switch_to},
		{"buffer", switch_to},
		{"bd", close},
		{"bdelete", close},
	}
	for c in cmds do editor.add_command(e, c.name, {run = c.run})
}

@(private)
forget :: proc(state: rawptr) {
	if state == nil do return
	s := (^List_State)(state)
	delete(s.docs)
	free(s)
}

@(private)
follow :: proc(state: rawptr, _: string, line: string, _: int) -> editor.Follow_Target {
	if state == nil || line == "" do return {}
	s := (^List_State)(state)
	num_str, _, _ := strings.partition(line, " ")
	idx, ok := strconv.parse_int(num_str, 10)
	if !ok || idx < 1 || idx > len(s.docs) do return {}
	return {document = s.docs[idx - 1], line = -1}
}

@(private)
list :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	editor.new_scratch(e, BUFFER_NAME, {}, nil, nil)
	state := new(List_State)
	b := strings.builder_make(context.temp_allocator)
	for doc, i in e.documents {
		append(&state.docs, doc)
		name := doc.path if doc.path != "" else "[new]"
		mod := " [+]" if editor.modified(doc) else ""
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%d  %s%s", i + 1, name, mod)
	}
	editor.new_scratch(e, BUFFER_NAME, {forget = forget, follow = follow}, state, b.buf[:])
}

@(private)
switch_to :: proc(e: ^editor.Editor, _: rawptr, arguments: string, _: bool) {
	arg := strings.trim_space(arguments)
	if arg == "" {
		editor.fail(e, "Buffer number or name required")
		return
	}
	doc, ok := _resolve(e, arg)
	if ok do editor.show(e, doc)
}

@(private)
close :: proc(e: ^editor.Editor, _: rawptr, arguments: string, force: bool) {
	arg := strings.trim_space(arguments)
	target := e.current
	if arg != "" {
		ok: bool
		target, ok = _resolve(e, arg)
		if !ok do return
	}
	if editor.modified(target) && !force {
		editor.fail(e, "Unsaved changes in %s (:bd! throws them away)", target.path if target.path != "" else "a new document")
		return
	}
	editor.close_document(e, target)
}

@(private)
_resolve :: proc(e: ^editor.Editor, arg: string) -> (^editor.Document, bool) {
	if idx, ok := strconv.parse_int(arg, 10); ok {
		if idx < 1 || idx > len(e.documents) {
			editor.fail(e, "No buffer %d", idx)
			return nil, false
		}
		return e.documents[idx - 1], true
	}
	matches := make([dynamic]^editor.Document, context.temp_allocator)
	for d in e.documents {
		if d.path != "" && d.path == arg do return d, true
		name := d.path if d.path != "" else "[new]"
		if strings.contains(name, arg) do append(&matches, d)
	}
	switch len(matches) {
	case 0:
		editor.fail(e, "No buffer matching %s", arg)
		return nil, false
	case 1:
		return matches[0], true
	case:
		editor.fail(e, "More than one buffer matches %s", arg)
		return nil, false
	}
}
