package lsp

// How the protocol writes things down: positions, file names and JSON.

import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "tzt:layout"
import "tzt:rope"
import "tzt:rpc"

// Encoding is what a column of a position counts.
Encoding :: enum {
	Utf16, // unless the server and tzt agree on another
	Utf8,
}

@(private)
_encoding_named :: proc(name: string) -> (encoding: Encoding, ok: bool) {
	switch name {
	case "", "utf-16": return .Utf16, true
	case "utf-8": return .Utf8, true
	}
	return
}

// _units returns how many units of encoding r takes. A byte that is not text
// goes to the server as U+FFFD, so it counts like that.
@(private)
_units :: proc(r: rune, encoding: Encoding) -> int {
	if encoding == .Utf8 do return utf8.rune_size(r)
	return 2 if r >= 0x10000 else 1
}

// _walk goes through the text from from towards to, until units are used up,
// and returns where it stopped and how many units that took. It never stops
// inside a character.
@(private)
_walk :: proc(text: ^rope.Node, from, to, units: int, encoding: Encoding) -> (at, used: int) {
	at = from
	buf: [512]u8 = ---
	for at < to && used < units {
		got := rope.read(text, at, buf[:min(len(buf), to - at)])
		if len(got) == 0 do break
		last := at + len(got) >= to
		i := 0
		for i < len(got) && used < units {
			if !last && i > 0 && i + utf8.UTF_MAX > len(got) do break // it may be cut: read on from here
			r, size := utf8.decode_rune(got[i:])
			step := _units(r, encoding)
			if used + step > units do return at + i, used
			used += step
			i += size
		}
		at += i
	}
	return
}

// _offset returns the place in text of a position. What lies outside the text
// is moved to the nearest place in it.
@(private)
_offset :: proc(text: ^rope.Node, line, column: int, encoding: Encoding) -> int {
	row := clamp(line, 0, layout.last_line(text))
	start, end := rope.line_start(text, row), rope.line_end(text, row)
	last: [1]u8
	if end > start && string(rope.read(text, end - 1, last[:])) == "\r" do end -= 1
	at, _ := _walk(text, start, end, column, encoding)
	return at
}

@(private)
_position :: proc(text: ^rope.Node, offset: int, encoding: Encoding) -> (line, column: int) {
	line = rope.line_of(text, offset)
	_, column = _walk(text, rope.line_start(text, line), offset, max(int), encoding)
	return
}

@(private)
_path_to_uri :: proc(path: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, FILE_SCHEME)
	for c in transmute([]u8)path {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '.', '_', '~', '/':
			strings.write_byte(&b, c)
		case:
			fmt.sbprintf(&b, "%%%02X", c)
		}
	}
	return strings.to_string(b)
}

@(private)
FILE_SCHEME :: "file://"

// _uri_to_path returns "" for what is not a file on this machine.
@(private)
_uri_to_path :: proc(uri: string, allocator := context.temp_allocator) -> string {
	if len(uri) < len(FILE_SCHEME) || !strings.equal_fold(uri[:len(FILE_SCHEME)], FILE_SCHEME) do return ""
	rest := uri[len(FILE_SCHEME):]
	rest = strings.trim_prefix(rest, "localhost")
	if !strings.has_prefix(rest, "/") do return ""
	b := strings.builder_make(allocator)
	for i := 0; i < len(rest); i += 1 {
		c := rest[i]
		if c == '%' && i + 2 < len(rest) {
			if value, ok := strconv.parse_uint(rest[i + 1:i + 3], 16); ok {
				c = u8(value)
				i += 2
			}
		}
		if c == 0 { // no file is called that
			strings.builder_destroy(&b)
			return ""
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

_escape_json :: rpc.escape
_json_int :: rpc.integer
_one_line :: rpc.one_line

// Position is one of a server: its column counts units of an Encoding.
Position :: struct {
	line, column: int,
}

@(private)
_parse_position :: proc(v: json.Value) -> (p: Position, ok: bool) {
	obj := v.(json.Object) or_return
	return {max(_json_int(obj["line"]), 0), max(_json_int(obj["character"]), 0)}, true
}

@(private)
_parse_range :: proc(v: json.Value) -> (first, last: Position, ok: bool) {
	obj := v.(json.Object) or_return
	first = _parse_position(obj["start"]) or_return
	last = _parse_position(obj["end"]) or_return
	return first, last, true
}

// _first_line returns the first line of s that is not blank, trimmed.
@(private)
_first_line :: proc(s: string) -> string {
	line, _, _ := strings.partition(strings.trim_space(s), "\n")
	return strings.trim_space(line)
}
