package agent

// What an agent says, as text a person can trust to be what they see. All of
// this runs on the agent's own thread, so that it costs the editor nothing.

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "tzt:diff"
import "tzt:rope"
import "tzt:rpc"

// DIFF_MAX is the most text that is compared for a diff. A larger change is
// told by its size; :agent-review shows it once it is on the disk.
@(private)
DIFF_MAX :: 2 * 1024 * 1024

// Details is what a message says about a tool call: nil where it says nothing.
@(private)
Details :: struct {
	id, title, kind, status: Maybe(string), // the allocator of the message
	name:                    Maybe(string),
	places, input, content:  Maybe(string), // whole lines
	output:                  Maybe(string),
	sessions:                [dynamic]string, // that the content leads to; the texts are of the message
	terminals:               [dynamic]string, // as sessions
	pictures:                [dynamic][]u8, // the files of those in content, or of what is said
	names:                   []string, // of the fields of a form, in order; the arena of the message
}

// _read_details is for rpc.Prepare.
@(private)
_read_details :: proc(m: ^rpc.Message) {
	message, _ := m.value.(json.Object)
	params, _ := message["params"].(json.Object)
	call: json.Object
	switch method, _ := message["method"].(json.String); method {
	case "session/update":
		call, _ = params["update"].(json.Object)
		what, _ := call["sessionUpdate"].(json.String)
		if what == "agent_message_chunk" {
			said: Details
			_read_picture(&said, call["content"])
			if len(said.pictures) > 0 do m.extra = new_clone(said)
			return
		}
		if what != "tool_call" && what != "tool_call_update" do return
	case "session/request_permission":
		call, _ = params["toolCall"].(json.Object)
	case "elicitation/create":
		m.extra = new_clone(Details{names = rpc.names_in_order(m.payload, "params", "requestedSchema", "properties", allocator = virtual.arena_allocator(&m.arena))})
		return
	case:
		return
	}
	details: Details
	details.id = _text_of(call, "toolCallId")
	if title, ok := _text_of(call, "title").?; ok do details.title = _clone_visible(rpc.one_line(title))
	if kind, ok := _text_of(call, "kind").?; ok do details.kind = _clone_visible(rpc.one_line(kind))
	if name, ok := _text_of(call, "name").?; ok do details.name = _clone_visible(rpc.one_line(name))
	details.status = _text_of(call, "status")
	b := strings.builder_make(context.temp_allocator)
	if places, ok := call["locations"].(json.Array); ok {
		for entry in places {
			place, _ := entry.(json.Object)
			path, _ := place["path"].(json.String)
			_write_visible(&b, rpc.one_line(path))
			fmt.sbprintf(&b, ":%d\n", max(rpc.integer(place["line"]), 1))
		}
		details.places = _take_words(&b)
	}
	if input := call["rawInput"]; input != nil {
		_write_value(&b, input, 0)
		details.input = _take_words(&b)
	}
	if output := call["rawOutput"]; output != nil {
		_write_value(&b, output, 0)
		details.output = _take_words(&b)
	}
	if content, ok := call["content"].(json.Array); ok {
		for entry in content {
			block, _ := entry.(json.Object)
			type, _ := block["type"].(json.String)
			if type == "content" && _read_picture(&details, block["content"]) do continue
			if type == "session" {
				append(&details.sessions, _text_of(block, "sessionId").? or_else "")
				continue
			}
			if type == "terminal" {
				append(&details.terminals, _text_of(block, "terminalId").? or_else "")
				continue
			}
			_write_content(&b, entry)
		}
		details.content = _take_words(&b)
	}
	m.extra = new_clone(details)
}

// _read_picture takes the picture out of a content block, if it is one.
@(private)
_read_picture :: proc(details: ^Details, value: json.Value) -> bool {
	block, _ := value.(json.Object)
	if type, _ := block["type"].(json.String); type != "image" do return false
	data, _ := block["data"].(json.String)
	// The decoder takes only whole groups for granted.
	if data == "" || len(data) % 4 != 0 do return false
	file, err := base64.decode(data)
	if err != nil do return false
	append(&details.pictures, file)
	return true
}

@(private)
_free_details :: proc(extra: rawptr) {
	details := (^Details)(extra)
	for file in details.pictures do delete(file)
	delete(details.pictures)
	delete(details.sessions)
	delete(details.terminals)
	for text in ([?]Maybe(string){details.title, details.kind, details.name, details.places, details.input, details.content, details.output}) {
		if made, ok := text.?; ok do delete(made)
	}
	free(details)
}

@(private)
_take_words :: proc(b: ^strings.Builder) -> string {
	words := strings.clone(strings.to_string(b^))
	strings.builder_reset(b)
	return words
}

@(private)
_text_of :: proc(object: json.Object, name: string) -> Maybe(string) {
	if text, ok := object[name].(json.String); ok do return text
	return nil
}

@(private)
_write_content :: proc(b: ^strings.Builder, value: json.Value) {
	content, _ := value.(json.Object)
	switch type, _ := content["type"].(json.String); type {
	case "content":
		_write_visible(b, _block_text(content["content"]))
		_end_line(b)
	case "diff":
		path, _ := content["path"].(json.String)
		old, _ := content["oldText"].(json.String) // null: the file is new
		new, _ := content["newText"].(json.String)
		_write_visible(b, rpc.one_line(path))
		strings.write_string(b, ":1\n")
		_write_diff(b, old, new)
	case "":
	case:
		fmt.sbprintf(b, "[%s]\n", _clone_visible(rpc.one_line(type), context.temp_allocator))
	}
}

@(private)
_write_diff :: proc(b: ^strings.Builder, old, new: string) {
	if len(old) + len(new) > DIFF_MAX {
		fmt.sbprintf(b, "[from %d to %d bytes, too much to show here]\n", len(old), len(new))
		return
	}
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	before, after := rope.from_bytes(&pool, transmute([]u8)old), rope.from_bytes(&pool, transmute([]u8)new)
	defer {
		rope.release(&pool, before)
		rope.release(&pool, after)
	}
	hunks := diff.compare(before, after, context.temp_allocator)
	if len(hunks) == 0 {
		differs := diff.final_break_differs(before, after)
		strings.write_string(b, "[only the line break at the end differs]\n" if differs else "[no difference]\n")
		return
	}
	lines := strings.builder_make(context.temp_allocator)
	diff.unified(&lines, before, after, hunks, context.temp_allocator)
	_write_visible(b, strings.to_string(lines))
	_end_line(b)
}

// _block_text returns what a content block shows. Sound is only named, like a
// picture that _read_picture does not take, and nothing is fetched.
@(private)
_block_text :: proc(value: json.Value) -> string {
	block, _ := value.(json.Object)
	text, _ := block["text"].(json.String)
	uri, _ := block["uri"].(json.String)
	switch type, _ := block["type"].(json.String); type {
	case "text":
		return text
	case "resource_link":
		return uri
	case "resource":
		resource, _ := block["resource"].(json.Object)
		text, _ = resource["text"].(json.String)
		uri, _ = resource["uri"].(json.String)
		return fmt.tprintf("%s\n%s", uri, text)
	case "":
		return ""
	case:
		return fmt.tprintf("[%s]", type)
	}
}

// _write_value writes JSON for reading: a text with several lines as lines,
// and nothing left out.
@(private)
_write_value :: proc(b: ^strings.Builder, value: json.Value, depth: int) {
	indent :: proc(b: ^strings.Builder, depth: int) {
		for _ in 0 ..< depth do strings.write_string(b, "  ")
	}
	switch v in value {
	case json.Null:
		strings.write_string(b, "null\n")
	case json.Boolean:
		fmt.sbprintf(b, "%v\n", v)
	case json.Integer:
		fmt.sbprintf(b, "%d\n", v)
	case json.Float:
		if v == f64(i64(v)) do fmt.sbprintf(b, "%d\n", i64(v))
		else do fmt.sbprintf(b, "%v\n", v)
	case json.String:
		if strings.index_byte(v, '\n') < 0 {
			_write_visible(b, v)
			strings.write_byte(b, '\n')
			return
		}
		strings.write_string(b, "|\n")
		rest := v
		for line in strings.split_iterator(&rest, "\n") {
			indent(b, depth)
			_write_visible(b, line)
			strings.write_byte(b, '\n')
		}
	case json.Array:
		strings.write_string(b, "[]\n" if len(v) == 0 else "\n")
		for item in v {
			indent(b, depth)
			strings.write_string(b, "- ")
			_write_value(b, item, depth + 1)
		}
	case json.Object:
		strings.write_string(b, "{}\n" if len(v) == 0 else "\n" if depth > 0 else "")
		names, _ := slice.map_keys(v, context.temp_allocator)
		slice.sort(names)
		for name in names {
			indent(b, depth)
			_write_visible(b, rpc.one_line(name))
			strings.write_string(b, ": ")
			_write_value(b, v[name], depth + 1)
		}
	case:
		strings.write_string(b, "null\n")
	}
}

@(private)
_end_line :: proc(b: ^strings.Builder) {
	if n := len(b.buf); n > 0 && b.buf[n - 1] != '\n' do strings.write_byte(b, '\n')
}

@(private)
_clone_visible :: proc(text: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(text), allocator)
	_write_visible(&b, text)
	return strings.to_string(b)
}

// _write_visible spells out what would hide in a line or reorder it, so that a
// path or a command cannot look like another one.
@(private)
_write_visible :: proc(b: ^strings.Builder, text: string) {
	for i := 0; i < len(text); {
		r, size := utf8.decode_rune(text[i:])
		size = max(size, 1)
		switch {
		case r == utf8.RUNE_ERROR && size == 1:
			fmt.sbprintf(b, "<0x%02X>", text[i])
		case r != '\n' && r != '\t' && _hides(r):
			fmt.sbprintf(b, "<U+%04X>", u32(r))
		case:
			strings.write_string(b, text[i:i + size])
		}
		i += size
	}
}

@(private)
_hides :: proc(r: rune) -> bool {
	switch r {
	case 0 ..< 0x20, 0x7f ..= 0x9f, // control
	     0xad, 0x34f, 0x61c, 0x115f ..= 0x1160, 0x17b4 ..= 0x17b5, 0x180b ..= 0x180f, 0x3164, 0xffa0,
	     0x200b ..= 0x200f, 0x2028 ..= 0x202e, 0x2060 ..= 0x206f, 0xfeff, 0xfff9 ..= 0xfffb,
	     0xfe00 ..= 0xfe0f, 0xe0000 ..= 0xe0fff:
		return true
	}
	return false
}
