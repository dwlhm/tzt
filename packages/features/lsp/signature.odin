package lsp

// What a call takes, shown while its arguments are typed.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:rope"

@(private)
SIGNATURE_TIMER :: "lsp-signature"

// SIGNATURE_PAUSE_MS is how long typing inside a call rests before the server
// is asked again which argument it is.
@(private)
SIGNATURE_PAUSE_MS :: 80

@(private)
Signature :: struct {
	document: ^editor.Document, // nil: the cursor is in no call that matters
	start:    int, // where it was asked first: before it the call is left
	shown:    bool,
	// What was last seen, to find out what a key did.
	seen:         u64, // the id of the document
	seen_version: u64,
	seen_cursor:  int,
}

// _on_settle follows the cursor in Insert mode.
@(private)
_on_settle :: proc(e: ^editor.Editor, data: rawptr) {
	c := (^Client)(data)
	d := e.current
	sig := &c.signature
	if e.mode != editor.INSERT || d != sig.document && sig.document != nil do _close_signature(c)
	same := sig.seen == d.id
	changed := !same || sig.seen_version != d.version
	moved := !same || sig.seen_cursor != d.view.cursor
	sig.seen, sig.seen_version, sig.seen_cursor = d.id, d.version, d.view.cursor
	if e.mode != editor.INSERT || !same || !changed && !moved do return
	if sig.document != nil && d.view.cursor < sig.start {
		_close_signature(c)
		return
	}
	f := c.files[d]
	if f == nil || f.server == nil || .Signature not_in f.server.can do return
	if trigger := _trigger_before(d, f.server.signature_triggers[:]); changed && trigger != "" {
		_request_signature(c, trigger)
	} else if sig.document != nil {
		editor.schedule_timer(e, SIGNATURE_TIMER, SIGNATURE_PAUSE_MS, proc(_: ^editor.Editor, data: rawptr) {
			_request_signature((^Client)(data), "")
		}, c)
	}
}

// _trigger_before returns the one of triggers that ends at the cursor, or "".
@(private)
_trigger_before :: proc(d: ^editor.Document, triggers: []string) -> string {
	buf: [utf8.UTF_MAX]u8
	size := min(d.view.cursor, len(buf))
	before := string(rope.read(d.text, d.view.cursor - size, buf[:size]))
	for trigger in triggers do if trigger != "" && strings.has_suffix(before, trigger) do return trigger
	return ""
}

@(private)
_request_signature :: proc(c: ^Client, trigger: string) {
	TYPED, MOVED :: 2, 3 // trigger kinds of the protocol
	s, f := _asked_about(c, .Signature, quiet = true)
	if s == nil do return
	sig := &c.signature
	again := "true" if sig.shown else "false"
	if sig.document == nil do sig.document, sig.start = f.document, f.document.view.cursor
	editor.cancel_timer(c.e, SIGNATURE_TIMER)
	why := fmt.tprintf(`"triggerKind":%d`, MOVED)
	if trigger != "" do why = fmt.tprintf(`"triggerKind":%d,"triggerCharacter":"%s"`, TYPED, _escape_json(trigger))
	_ask_here(s, .Signature, fmt.tprintf(`{{%s,"context":{{%s,"isRetrigger":%s}}}}`, _here_json(f), why, again), auto = true)
}

@(private)
_close_signature :: proc(c: ^Client) {
	sig := &c.signature
	if sig.document == nil do return
	editor.cancel_timer(c.e, SIGNATURE_TIMER)
	if sig.shown do editor.hint_close(c.e)
	sig.document, sig.shown = nil, false
}

@(private)
_show_signature :: proc(s: ^Server, asked: Pending, result: json.Value) {
	c := s.client
	d := c.e.current
	if c.signature.document != d || d.id != asked.id do return // it is over
	// Another question is about to follow the cursor.
	if d.version != asked.version || d.view.cursor != asked.cursor do return
	text, mark := _signature_text(result, s.encoding)
	if text == "" {
		_close_signature(c)
		return
	}
	c.signature.shown = true
	editor.hint_show(c.e, text, mark)
}

// _signature_text returns the active signature on one line, and where in it
// the active parameter is.
@(private)
_signature_text :: proc(result: json.Value, encoding: Encoding) -> (text: string, mark: [2]int) {
	help, _ := result.(json.Object)
	signatures, _ := help["signatures"].(json.Array)
	if len(signatures) == 0 do return
	active := _json_int(help["activeSignature"])
	if active < 0 || active >= len(signatures) do active = 0
	signature, _ := signatures[active].(json.Object)
	label, _ := signature["label"].(json.String)
	from, to := _active_parameter(help, signature, label, encoding)

	b := strings.builder_make(context.temp_allocator)
	if len(signatures) > 1 do fmt.sbprintf(&b, "(%d/%d) ", active + 1, len(signatures))
	// Labels may span lines. Every run of blanks becomes one space.
	blank := true
	for c, i in transmute([]u8)label {
		if i == from do mark[0] = strings.builder_len(b)
		if i == to do mark[1] = strings.builder_len(b)
		is_blank := c == ' ' || c == '\t' || c == '\n' || c == '\r'
		if !is_blank do strings.write_byte(&b, c)
		else if !blank do strings.write_byte(&b, ' ')
		blank = is_blank
	}
	if to >= len(label) do mark[1] = strings.builder_len(b)
	if from >= to do mark = {}
	return strings.to_string(b) if strings.trim_space(label) != "" else "", mark
}

// _active_parameter returns which bytes of label are the parameter in turn;
// nothing when there is none.
@(private)
_active_parameter :: proc(help, signature: json.Object, label: string, encoding: Encoding) -> (from, to: int) {
	parameters, _ := signature["parameters"].(json.Array)
	number, given := signature["activeParameter"]
	if !given do number, given = help["activeParameter"]
	if _, none := number.(json.Null); given && none || len(parameters) == 0 do return
	active := _json_int(number)
	if active < 0 || active >= len(parameters) do active = 0 // as the protocol wants
	for entry, i in parameters[:active + 1] {
		parameter, _ := entry.(json.Object)
		#partial switch name in parameter["label"] {
		case json.String:
			// Names repeat, so each is looked for after the one before.
			at := strings.index(label[to:], name)
			if at < 0 || name == "" do continue
			from, to = to + at, to + at + len(name)
			if i < active do from = to
		case json.Array:
			if i == active && len(name) == 2 {
				from = _bytes_for(label, _json_int(name[0]), encoding)
				to = max(from, _bytes_for(label, _json_int(name[1]), encoding))
			}
		}
	}
	return
}

// _bytes_for returns how many bytes of text units of encoding are.
@(private)
_bytes_for :: proc(text: string, units: int, encoding: Encoding) -> int {
	used := 0
	for r, i in text {
		if used >= units do return i
		used += _units(r, encoding)
	}
	return len(text)
}
