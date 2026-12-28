package lsp

// The person's own snippets, from ~/.config/tzt/snippets/<extension>.json in
// the format of VS Code. They are completions like those of a server, and the
// command snippet-expand puts in the one the word before the cursor names.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

@(private)
SNIPPETS_MAX_BYTES :: 1 << 20
@(private)
SNIPPET_PREFIX_MAX :: 128

// SNIPPET_COMMAND types a snippet; it belongs to the keyboard feature.
@(private)
SNIPPET_COMMAND :: "snippet-insert"

@(private)
User_Snippet :: struct {
	prefix, body: string, // owned
}

@(private)
Snippet_Job :: struct {
	using work: Work,
	extension:  string, // owned
	path:       string, // owned
	snippets:   [dynamic]User_Snippet,
	problem:    string, // owned; "": none
}

@(private)
_free_snippets :: proc(snippets: ^[dynamic]User_Snippet) {
	for s in snippets {
		delete(s.prefix)
		delete(s.body)
	}
	delete(snippets^)
}

@(private)
_forget_snippets :: proc(c: ^Client) {
	for extension, &snippets in c.snippets {
		delete(extension)
		_free_snippets(&snippets)
	}
	delete(c.snippets)
}

@(private)
_snippet_path :: proc(extension: string) -> (path: string, ok: bool) {
	return disk.config_path("", fmt.tprintf("snippets/%s.json", extension))
}

// _snippets_of returns the snippets for d. It is valid until they are read again.
@(private)
_snippets_of :: proc(c: ^Client, d: ^editor.Document) -> []User_Snippet {
	if SNIPPET_COMMAND not_in c.e.commands do return nil
	return c.snippets[strings.trim_prefix(filepath.ext(d.path), ".")][:]
}

// _want_snippets reads the snippets for d, unless they are known.
@(private)
_want_snippets :: proc(c: ^Client, d: ^editor.Document) {
	extension := strings.trim_prefix(filepath.ext(d.path), ".")
	if extension == "" || !_is_file(d) || extension in c.snippets do return
	c.snippets[strings.clone(extension)] = {}
	_read_snippets(c, extension)
}

// _snippets_saved reads a snippet file again that was just changed here.
@(private)
_snippets_saved :: proc(c: ^Client, d: ^editor.Document) {
	extension := filepath.stem(d.path)
	path, ok := _snippet_path(extension)
	if ok && path == d.path && extension in c.snippets do _read_snippets(c, extension)
}

@(private)
_read_snippets :: proc(c: ^Client, extension: string) {
	path, ok := _snippet_path(extension)
	if !ok do return
	job := new(Snippet_Job)
	job.extension, job.path = strings.clone(extension), strings.clone(path)
	_start_work(c, &job.work, job, proc(data: rawptr) {
		job := (^Snippet_Job)(data)
		info, err := os.stat(job.path, context.temp_allocator)
		if err == .Not_Exist do return
		if err == nil && info.size > SNIPPETS_MAX_BYTES {
			job.problem = fmt.aprintf("it is longer than %d KiB", SNIPPETS_MAX_BYTES >> 10)
			return
		}
		bytes, read_err := os.read_entire_file(job.path, context.temp_allocator)
		if read_err != nil do job.problem = fmt.aprintf("%v", read_err)
		else do _parse_snippets(job, string(bytes))
	}, proc(data: rawptr) {
		job := (^Snippet_Job)(data)
		if c := _end_work(&job.work); c != nil {
			// What was read before stays when the file is broken now.
			if job.problem != "" {
				editor.fail(c.e, "Snippets %s%s%s", job.path, "" if job.problem[0] == ':' else ": ", job.problem)
			} else if known, ok := &c.snippets[job.extension]; ok {
				known^, job.snippets = job.snippets, known^
			}
		}
		_free_snippets(&job.snippets)
		delete(job.extension)
		delete(job.path)
		delete(job.problem)
		free(job)
	})
}

// _parse_snippets reads {"name": {"prefix": …, "body": …}, …}, in which
// comments and commas at the end are allowed, as in VS Code.
@(private)
_parse_snippets :: proc(job: ^Snippet_Job, text: string) {
	// The parser frees what it has with this one when the text is broken.
	kept := context.allocator
	context.allocator = context.temp_allocator
	parser := json.make_parser(text, .JSON5)
	value, err := json.parse_value(&parser)
	context.allocator = kept
	at := parser.prev_token.pos // it goes past what it does not like
	if err == .None && parser.curr_token.kind != .EOF do err, at = .Unexpected_Token, parser.curr_token.pos
	if err != .None {
		what, _ := strings.replace_all(strings.to_lower(fmt.tprintf("%v", err), context.temp_allocator), "_", " ", context.temp_allocator)
		line, column := _place_in(text, at.offset)
		job.problem = fmt.aprintf(":%d:%d: %s", line, column, what)
		return
	}
	file, is_object := value.(json.Object)
	if !is_object {
		job.problem = strings.clone(":1:1: it is no object of snippets")
		return
	}
	for name, entry in file {
		snippet, _ := entry.(json.Object)
		body, has_body := _joined_lines(snippet["body"])
		prefixes := make([dynamic]string, context.temp_allocator)
		#partial switch prefix in snippet["prefix"] {
		case json.String:
			append(&prefixes, prefix)
		case json.Array:
			for item in prefix do if one, ok := item.(json.String); ok do append(&prefixes, one)
		}
		if !has_body || len(prefixes) == 0 {
			line, column := _place_in(text, max(strings.index(text, name) - 1, 0))
			job.problem = fmt.aprintf(`:%d:%d: "%s" needs a prefix and a body`, line, column, name)
			return
		}
		for prefix in prefixes {
			if prefix == "" || len(prefix) > SNIPPET_PREFIX_MAX do continue
			append(&job.snippets, User_Snippet{strings.clone(prefix), strings.clone(body)})
		}
	}
	slice.sort_by(job.snippets[:], proc(a, b: User_Snippet) -> bool {
		return a.prefix < b.prefix || a.prefix == b.prefix && a.body < b.body
	})
}

// _place_in returns the line and column of offset, counted from 1.
@(private)
_place_in :: proc(text: string, offset: int) -> (line, column: int) {
	before := text[:clamp(offset, 0, len(text))]
	return strings.count(before, "\n") + 1, len(before) - strings.last_index_byte(before, '\n')
}

// _joined_lines takes a text, or its lines.
@(private)
_joined_lines :: proc(v: json.Value) -> (text: string, ok: bool) {
	#partial switch body in v {
	case json.String:
		return body, true
	case json.Array:
		lines := make([dynamic]string, context.temp_allocator)
		for item in body do append(&lines, item.(json.String) or_return)
		return strings.join(lines[:], "\n", context.temp_allocator), len(lines) > 0
	}
	return
}

// _cmd_snippet_expand does nothing when the cursor is not behind a prefix, so
// that the key can mean something else then.
@(private)
_cmd_snippet_expand :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	d := e.current
	snippets := _snippets_of(c, d)
	if len(snippets) == 0 || e.mode != editor.INSERT do return
	cursor := d.view.cursor
	start := max(rope.line_start(d.text, rope.line_of(d.text, cursor)), cursor - SNIPPET_PREFIX_MAX - 1)
	buf: [SNIPPET_PREFIX_MAX + 1]u8
	before := string(rope.read(d.text, start, buf[:cursor - start]))
	found := -1
	for s, i in snippets {
		if !strings.has_suffix(before, s.prefix) || found >= 0 && len(s.prefix) <= len(snippets[found].prefix) do continue
		rest := before[:len(before) - len(s.prefix)]
		if rest != "" && _is_word_byte(s.prefix[0]) && _is_word_byte(rest[len(rest) - 1]) do continue // in a word
		found = i
	}
	if found < 0 do return
	_put_snippet(c, cursor - len(snippets[found].prefix), cursor, snippets[found].body)
}

// _put_snippet puts the snippet body in place of [start, end).
@(private)
_put_snippet :: proc(c: ^Client, start, end: int, body: string) {
	text := strings.clone(body, context.temp_allocator) // it may belong to what is cleared
	_cmd_complete_cancel(c.e, c, "", false)
	if start < end do _type_over(c, start, end, "")
	editor.run(c.e, SNIPPET_COMMAND, text)
}
