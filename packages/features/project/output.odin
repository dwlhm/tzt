package project

// Reads what rg prints, on the thread of the process: messages of --json, one
// per line, or file names that each end with a zero byte.

import "base:runtime"
import "core:bytes"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "tzt:disk"
import "tzt:pattern"
import "tzt:process"

// A line longer than this is shown in part, around its first match, and cannot
// be edited in the list.
@(private)
LINE_MAX :: 4096

// How much of a cut line is shown before the match.
@(private)
LINE_BEFORE :: 200

// A message longer than this is left out rather than kept in memory.
@(private)
MESSAGE_MAX :: 8 * 1024 * 1024

// Batch is what one piece of output held. text continues the document.
@(private)
Batch :: struct {
	text:     strings.Builder,
	files:   [dynamic]File,
	matches:  [dynamic]Match,
	names:    [dynamic]string, // for .Pick
	problem:  [dynamic]u8,
	count:    int,
	unnamed:  int,
	too_long: int,
	full:     bool, // there are more results than the limit
}

@(private)
Parser :: struct {
	mode:     Mode,
	root:     string,
	query:    string, // what the names must have in them
	any_case: bool,
	held:     [dynamic]u8, // a message without its end yet
	skipping: bool, // the rest of one that is too long
	path:     string, // of the file whose matches come now; "" when it is left out
	files:    int,
	count:    int,
	full:     bool,
	batch:    ^Batch,
}

@(private)
_reader :: proc(mode: Mode, root, query: string) -> process.Reader {
	parser := new(Parser)
	parser.mode = mode
	parser.root = strings.clone(root)
	if mode == .Find do parser.query = strings.clone(query)
	parser.any_case = !pattern.has_capital(query, false)
	return {
		state   = parser,
		read    = _read,
		message = _received,
		discard = proc(message: rawptr) {_free_batch((^Batch)(message))},
		forget  = proc(state: rawptr) {
			parser := (^Parser)(state)
			delete(parser.root)
			delete(parser.query)
			delete(parser.held)
			delete(parser.path)
			free(parser)
		},
	}
}

@(private)
_read :: proc(p: ^process.Process, state: rawptr, stream: process.Stream, piece: []u8) {
	parser := (^Parser)(state)
	parser.batch = new(Batch)
	switch stream {
	case .Err:
		append(&parser.batch.problem, ..piece)
	case .Out:
		_split(parser, piece)
	}
	b := parser.batch
	parser.batch = nil
	if b.count + b.unnamed + b.too_long + len(b.problem) > 0 || b.full do process.post(p, b)
	else do _free_batch(b)
}

// _split hands over every whole message in piece and keeps the rest.
@(private)
_split :: proc(parser: ^Parser, piece: []u8) {
	end := u8('\n') if parser.mode == .Grep else 0
	for rest := piece; len(rest) > 0 && !parser.full; {
		at := bytes.index_byte(rest, end)
		part := rest if at < 0 else rest[:at]
		if !parser.skipping && len(parser.held) + len(part) > MESSAGE_MAX {
			parser.skipping = true
			parser.batch.too_long += 1
		}
		if parser.skipping {
			clear(&parser.held)
		} else if at < 0 || len(parser.held) > 0 {
			append(&parser.held, ..part)
			part = parser.held[:]
		}
		if at < 0 do return
		if !parser.skipping do _message(parser, part)
		parser.skipping = false
		clear(&parser.held)
		rest = rest[at + 1:]
	}
}

@(private)
_message :: proc(parser: ^Parser, message: []u8) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if parser.mode == .Grep do _grep_message(parser, message)
	else do _name(parser, string(message))
}

@(private)
_name :: proc(parser: ^Parser, name: string) {
	path := strings.trim_prefix(name, "./")
	if !pattern.contains(path, parser.query, parser.any_case) do return
	b := parser.batch
	if strings.contains(path, "\n") {
		b.unnamed += 1
		return
	}
	if !_one_more(parser, FILES_MAX) do return
	if parser.mode == .Pick do append(&b.names, strings.clone(path))
	else do strings.write_string(&b.text, path)
}

// Bytes is how rg writes what may not be UTF-8: then it is in base64.
@(private)
Bytes :: struct {
	text:  string,
	bytes: string,
}

@(private)
Message :: struct {
	type: string,
	data: struct {
		path, lines: Bytes,
		line_number: int,
		submatches:  []struct {
			start: int,
		},
	},
}

@(private)
_grep_message :: proc(parser: ^Parser, bytes: []u8) {
	m: Message
	b := parser.batch
	if err := json.unmarshal(bytes, &m, allocator = context.temp_allocator); err != nil {
		if len(b.problem) == 0 do append(&b.problem, fmt.tprintf("rg printed something that cannot be read: %v", err))
		return
	}
	switch m.type {
	case "begin":
		delete(parser.path)
		parser.path = ""
		path := strings.trim_prefix(_decoded(m.data.path), "./")
		if strings.contains(path, "\n") {
			b.unnamed += 1
			return
		}
		if parser.count == MATCHES_MAX {
			parser.full, b.full = true, true
			return
		}
		parser.path = strings.clone(path)
		// A change before this moment goes unnoticed here, so a save also
		// compares the lines themselves.
		info, _ := disk.look(_real_file(parser.root, path))
		append(&b.files, File{strings.clone(path), disk.identity(info)})
		parser.files += 1
	case "match":
		if parser.path == "" do return
		line := strings.trim_suffix(strings.trim_suffix(_decoded(m.data.lines), "\n"), "\r")
		start := m.data.submatches[0].start if len(m.data.submatches) > 0 else 0
		_match(parser, line, m.data.line_number, start)
	}
}

@(private)
_match :: proc(parser: ^Parser, line: string, number, start: int) {
	if !_one_more(parser, MATCHES_MAX) do return
	b := parser.batch
	text, cut := _cut(line, start)
	append(&b.matches, Match{parser.files - 1, number, start, text, cut})
	fmt.sbprintf(&b.text, "%s:%d: %s", parser.path, number, text)
}

// _one_more counts a result and starts its line, unless there are limit.
@(private)
_one_more :: proc(parser: ^Parser, limit: int) -> bool {
	b := parser.batch
	if parser.count == limit {
		parser.full, b.full = true, true
		return false
	}
	if parser.count > 0 && parser.mode != .Pick do strings.write_byte(&b.text, '\n')
	parser.count += 1
	b.count += 1
	return true
}

// _cut returns a copy of line, or of the part around start of a long one.
@(private)
_cut :: proc(line: string, start: int) -> (text: string, cut: bool) {
	if len(line) <= LINE_MAX do return strings.clone(line), false
	from := clamp(start - LINE_BEFORE, 0, len(line) - LINE_MAX)
	to := from + LINE_MAX
	for from > 0 && !utf8.rune_start(line[from]) do from -= 1
	for to < len(line) && to > from && !utf8.rune_start(line[to]) do to -= 1
	return strings.concatenate({"…" if from > 0 else "", line[from:to], "…" if to < len(line) else ""}), true
}

// _decoded is valid until temporary memory is freed.
@(private)
_decoded :: proc(b: Bytes) -> string {
	if b.bytes == "" do return b.text
	decoded, err := base64.decode(b.bytes, allocator = context.temp_allocator)
	return string(decoded) if err == nil else b.bytes
}

@(private)
_free_batch :: proc(b: ^Batch) {
	strings.builder_destroy(&b.text)
	delete(b.problem)
	_free_files(&b.files)
	_free_matches(&b.matches)
	_free_names(&b.names)
	free(b)
}

@(private)
_free_files :: proc(files: ^[dynamic]File) {
	for file in files do delete(file.path)
	delete(files^)
}

@(private)
_free_matches :: proc(matches: ^[dynamic]Match) {
	for match in matches do delete(match.text)
	delete(matches^)
}

@(private)
_free_names :: proc(names: ^[dynamic]string) {
	for name in names do delete(name)
	delete(names^)
}
