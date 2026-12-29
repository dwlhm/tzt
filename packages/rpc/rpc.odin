package rpc

// JSON-RPC with a program at the other end of a pipe: taking what it writes
// apart into messages, on the program's own thread, and writing JSON.

import "core:bytes"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "tzt:process"

METHOD_NOT_FOUND :: -32601

MAX_MESSAGE_BYTES :: 16 * 1024 * 1024

@(private)
MAX_HEADER_BYTES :: 8 * 1024

// MAX_DEPTH is how deep values may lie in each other. The parser calls itself
// for each level, so without a limit a message could end tzt.
MAX_DEPTH :: 256

// GARBLED_SHOWN is how much is kept of something that is no JSON.
GARBLED_SHOWN :: 200

Framing :: enum {
	Length, // a header with the length, then the message
	Line, // one message on each line
}

What :: enum {
	Value, // value holds the message
	Garbled, // it was no JSON; garbled is how it starts
	Broken, // where the next message starts is not known, or it is too long: the last one
	Closed, // the program writes no more
	Log, // the end of stderr: garbled is the last of what was written there
}

// LOG_KEPT is how much of stderr is kept for Log.
@(private)
LOG_KEPT :: 2 * 1024

// Message is one piece of what the program said. free_message frees it.
Message :: struct {
	what:    What,
	value:   json.Value,
	garbled: string,
	extra:   rawptr, // made by Prepare.run
	payload: []u8, // the text of value; only during Prepare.run
	arena:   virtual.Arena, // holds all of the above but extra and payload
	drop:    proc(extra: rawptr),
}

// Prepare is work on a message that should cost the owner's thread nothing.
Prepare :: struct {
	run:  proc(m: ^Message), // on the program's thread; it may set m.extra
	drop: proc(extra: rawptr), // frees extra, on either thread
}

@(private)
Frames :: struct {
	framing: Framing,
	prepare: Prepare,
	held:    [dynamic]u8, // not a whole message yet
	seen:    int, // so much of held has no line break
	size:    int, // of the body that comes next; 0: its header comes first
	broken:  bool,
	logs:    bool,
	log:     [dynamic]u8,
}

// reader is for Handlers.reader of a process. message gets a ^Message. With
// logs it also gets a Log, unless nothing was written there.
reader :: proc(
	framing: Framing,
	message: proc(p: ^process.Process, data: rawptr, message: rawptr),
	prepare := Prepare{},
	logs := false,
) -> process.Reader {
	return {
		state   = new_clone(Frames{framing = framing, prepare = prepare, logs = logs}),
		read    = _read,
		message = message,
		discard = free_message,
		forget  = proc(state: rawptr) {
			f := (^Frames)(state)
			delete(f.held)
			delete(f.log)
			free(f)
		},
	}
}

free_message :: proc(message: rawptr) {
	m := (^Message)(message)
	if m.extra != nil do m.drop(m.extra)
	virtual.arena_destroy(&m.arena)
	free(m)
}

@(private)
_read :: proc(p: ^process.Process, state: rawptr, stream: process.Stream, piece: []u8) {
	f := (^Frames)(state)
	if stream == .Err && f.logs {
		append(&f.log, ..piece)
		remove_range(&f.log, 0, max(len(f.log) - LOG_KEPT, 0))
		if len(piece) == 0 && len(f.log) > 0 {
			m := new_clone(Message{what = .Log})
			m.garbled = strings.clone(string(f.log[:]), virtual.arena_allocator(&m.arena))
			process.post(p, m)
			clear(&f.log)
		}
		return
	}
	if stream != .Out || f.broken do return
	if len(piece) == 0 {
		if f.framing == .Line do _take(p, f, f.held[:])
		process.post(p, new_clone(Message{what = .Closed}))
		return
	}
	append(&f.held, ..piece)
	at := _take_lines(p, f) if f.framing == .Line else _take_bodies(p, f)
	remove_range(&f.held, 0, at)
	if f.broken do process.post(p, new_clone(Message{what = .Broken}))
}

// _take_lines returns how much of held it has taken, like _take_bodies.
@(private)
_take_lines :: proc(p: ^process.Process, f: ^Frames) -> (at: int) {
	for {
		rest := f.held[at:]
		end := bytes.index_byte(rest[f.seen:], '\n')
		if end < 0 {
			f.seen = len(rest)
			f.broken = len(rest) > MAX_MESSAGE_BYTES
			return
		}
		end += f.seen
		f.seen = 0
		if f.broken = end > MAX_MESSAGE_BYTES; f.broken do return
		_take(p, f, rest[:end])
		at += end + 1
	}
}

@(private)
_take_bodies :: proc(p: ^process.Process, f: ^Frames) -> (at: int) {
	for !f.broken {
		rest := f.held[at:]
		if f.size == 0 {
			header := string(rest[:min(len(rest), MAX_HEADER_BYTES)])
			end := strings.index(header, "\r\n\r\n")
			if end < 0 {
				f.broken = len(header) == MAX_HEADER_BYTES
				return
			}
			f.size = _content_length(header[:end])
			f.broken = f.size <= 0 || f.size > MAX_MESSAGE_BYTES
			at += end + 4
			continue
		}
		if len(rest) < f.size do return
		_take(p, f, rest[:f.size])
		at += f.size
		f.size = 0
	}
	return
}

@(private)
_content_length :: proc(header: string) -> int {
	for line in strings.split_lines(header, context.temp_allocator) {
		name, _, value := strings.partition(line, ":")
		if !strings.equal_fold(strings.trim_space(name), "content-length") do continue
		if n, ok := strconv.parse_int(strings.trim_space(value), 10); ok do return n
	}
	return -1
}

@(private)
_take :: proc(p: ^process.Process, f: ^Frames, payload: []u8) {
	if len(bytes.trim_space(payload)) > 0 do process.post(p, read_message(payload, f.prepare))
}

// read_message makes a Message of the text of one.
read_message :: proc(payload: []u8, prepare := Prepare{}) -> ^Message {
	m := new(Message)
	m.drop = prepare.drop
	arena := virtual.arena_allocator(&m.arena)
	readable := !_too_deep(payload)
	if readable {
		err: json.Error
		// Nothing but JSON: quotes and comments of its dialects would hide
		// nesting from _too_deep, and the parser calls itself for a comment.
		m.value, err = json.parse(payload, spec = .JSON, allocator = arena)
		readable = err == nil
	}
	if !readable {
		m.what, m.value = .Garbled, nil
		m.garbled = strings.clone(string(payload[:min(len(payload), GARBLED_SHOWN)]), arena)
		return m
	}
	if prepare.run != nil {
		m.payload = payload
		prepare.run(m)
		m.payload = nil
	}
	return m
}

// names_in_order returns the names in the object that path leads to, as they
// are written: json.Object forgets the order. payload is readable JSON.
names_in_order :: proc(payload: []u8, path: ..string, allocator := context.allocator) -> []string {
	names := make([dynamic]string, allocator)
	tokens := json.make_tokenizer(string(payload), .JSON)
	depth, found := 0, 0 // found is how much of path leads to where the token is
	here, name := false, false // the next value is on the path; the next string is a name
	is_object: [MAX_DEPTH + 1]bool
	for {
		token, err := json.get_token(&tokens)
		if err != nil || token.kind == .EOF do return names[:]
		#partial switch token.kind {
		case .Open_Brace, .Open_Bracket:
			if depth == MAX_DEPTH do return names[:]
			depth += 1
			is_object[depth] = token.kind == .Open_Brace
			if here && is_object[depth] do found += 1
			here, name = false, is_object[depth]
		case .Close_Brace, .Close_Bracket:
			if depth == found + 1 do return names[:] // nothing more is on the path
			depth -= 1
			name = false
		case .Comma:
			here, name = false, is_object[depth]
		case .String:
			if !name || depth != found + 1 do continue
			name = false
			text, bad := json.unquote_string(token, .JSON, allocator)
			if bad != nil do return names[:]
			if found == len(path) do append(&names, text)
			else {
				here = text == path[found]
				delete(text, allocator)
			}
		}
	}
}

@(private)
_too_deep :: proc(payload: []u8) -> bool {
	depth, quoted := 0, false
	for i := 0; i < len(payload); i += 1 {
		switch payload[i] {
		case '\\': if quoted do i += 1
		case '"': quoted = !quoted
		case '[', '{': if !quoted do depth += 1
		case ']', '}': if !quoted do depth -= 1
		}
		if depth > MAX_DEPTH do return true
	}
	return false
}

// escape makes s the inside of a JSON string. Bytes that are not text become
// U+FFFD, because JSON has no place for them.
escape :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(0, len(s) + len(s) / 8, allocator)
	for i := 0; i < len(s); {
		c := s[i]
		if c >= utf8.RUNE_SELF {
			r, size := utf8.decode_rune(s[i:])
			if r == utf8.RUNE_ERROR && size <= 1 {
				strings.write_rune(&b, utf8.RUNE_ERROR)
			} else {
				strings.write_string(&b, s[i:i + size])
			}
			i += max(size, 1)
			continue
		}
		i += 1
		switch c {
		case '"': strings.write_string(&b, `\"`)
		case '\\': strings.write_string(&b, `\\`)
		case '\n': strings.write_string(&b, `\n`)
		case '\r': strings.write_string(&b, `\r`)
		case '\t': strings.write_string(&b, `\t`)
		case 0 ..< 0x20: fmt.sbprintf(&b, "\\u%04x", c)
		case: strings.write_byte(&b, c)
		}
	}
	return strings.to_string(b)
}

// integer returns 0 for what is no number.
integer :: proc(v: json.Value) -> int {
	LIMIT :: 1 << 40 // far from where numbers stop fitting
	#partial switch x in v {
	case json.Integer: return int(clamp(x, -LIMIT, LIMIT))
	case json.Float: return int(clamp(x, -LIMIT, LIMIT)) if x == x else 0
	}
	return 0
}

// id_json writes the id of a question for its answer, just as it was. Numbers
// are exact up to 2^53, as in most programs.
id_json :: proc(id: json.Value) -> string {
	#partial switch v in id {
	case json.String: return fmt.tprintf(`"%s"`, escape(v))
	case json.Integer: return fmt.tprintf("%d", v)
	case json.Float: return fmt.tprintf("%.0f" if v == math.trunc(v) else "%v", v)
	}
	return "null"
}

// one_line puts text on a single line. The result is temporary.
one_line :: proc(text: string) -> string {
	if strings.index_any(text, "\r\n\t") < 0 do return strings.trim_space(text)
	return strings.join(strings.fields(text, context.temp_allocator), " ", context.temp_allocator)
}
