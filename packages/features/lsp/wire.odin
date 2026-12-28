package lsp

// JSON-RPC: messages framed by their length, one after the other. Putting them
// together, taking them apart and parsing them happens on other threads.

import "core:encoding/json"
import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "tzt:editor"
import "tzt:jobs"
import "tzt:process"
import "tzt:rope"
import "tzt:rpc"

// Pending is a question that has no answer yet.
@(private)
Pending :: struct {
	kind:      Kind,
	document:  ^editor.Document, // where it was asked; it is withdrawn when that closes
	id:        u64, // of document
	version:  u64, // of its text
	cursor:    int,
	told:      int, // Server.told then
	then_save: bool, // Format
	auto:      bool, // nobody asked, so nobody is told of problems
}

// Outgoing is a message to a server that waits for its turn.
@(private)
Outgoing :: struct {
	id:      int, // of a request, 0 for others
	body:    string, // "": about a document, put together from what follows
	opens:   bool,
	path:    string,
	version: int,
	text:    ^rope.Node,
}

@(private)
Write_Job :: struct {
	server: ^Server, // nil once it is gone
	e:      ^editor.Editor,
	item:   Outgoing,
	frame:  string, // allocated by the job
}

// Incoming is one message of a server. Its extra is a ^Heard, or nil.
@(private)
Incoming :: rpc.Message

_free_incoming :: rpc.free_message

// Heard is a publishDiagnostics.
@(private)
Heard :: struct {
	path:   string,
	report: Report,
}

// _ask_here fills in where the question is asked, and asks it.
@(private)
_ask_here :: proc(s: ^Server, kind: Kind, params: string, then_save := false, auto := false) {
	d := s.client.e.current
	_ask(s, {kind = kind, document = d, id = d.id, version = d.version, cursor = d.view.cursor, told = s.told, then_save = then_save, auto = auto}, params)
}

// _ask sends a question. Only the last one of a kind is of interest, so the
// one before it is withdrawn; tokens are asked for each document.
@(private)
_ask :: proc(s: ^Server, asked: Pending, params: string) {
	if asked.kind != .Semantic_Tokens do _withdraw(s, nil, asked.kind)
	s.next_id += 1
	s.pending[s.next_id] = asked
	body := fmt.aprintf(`{{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}}`, s.next_id, KINDS[asked.kind].method, params)
	_enqueue(s, {id = s.next_id, body = body})
}

// _withdraw drops the questions of kind, or all about document d.
@(private)
_withdraw :: proc(s: ^Server, d: ^editor.Document, kind: Maybe(Kind) = nil) {
	dropped := make([dynamic]int, context.temp_allocator)
	wanted, by_kind := kind.?
	for id, asked in s.pending {
		if asked.kind == wanted if by_kind else asked.document == d do append(&dropped, id)
	}
	next: for id in dropped {
		delete_key(&s.pending, id)
		for &message, i in s.queue do if message.id == id {
			_free_outgoing(s.client.e, &message)
			ordered_remove(&s.queue, i)
			continue next
		}
		_notify(s, "$/cancelRequest", fmt.tprintf(`{{"id":%d}}`, id))
	}
}

@(private)
_notify :: proc(s: ^Server, method, params: string) {
	_enqueue(s, {body = fmt.aprintf(`{{"jsonrpc":"2.0","method":"%s","params":%s}}`, method, params)})
}

@(private)
_free_outgoing :: proc(e: ^editor.Editor, message: ^Outgoing) {
	delete(message.body)
	delete(message.path)
	if message.text != nil do rope.release(&e.pool, message.text)
	message^ = {}
}

@(private)
_enqueue :: proc(s: ^Server, message: Outgoing) {
	assert(s.process != nil, "lsp: there is no server to write to")
	append(&s.queue, message)
	_flush(s)
}

// _flush sends the oldest message once the server has taken the one before it.
// The rest waits here, where a newer text can replace an older one and a slow
// server does not pile them up.
@(private)
_flush :: proc(s: ^Server) {
	if s.framing != nil || s.writing || len(s.queue) == 0 do return
	job := new(Write_Job)
	job^ = {server = s, e = s.client.e, item = s.queue[0]}
	ordered_remove(&s.queue, 0)
	s.framing = job
	jobs.start(&s.client.e.jobs, job, _frame, _framed)
}

@(private)
_frame :: proc(data: rawptr) {
	job := (^Write_Job)(data)
	item := &job.item
	body := item.body
	if body == "" {
		text := string(rope.read(item.text, 0, make([]u8, rope.length(item.text), context.temp_allocator)))
		uri, escaped := _path_to_uri(item.path), _escape_json(text)
		if item.opens {
			body = fmt.tprintf(
				`{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":"%s","languageId":"%s","version":%d,"text":"%s"}}}}}}`,
				uri, _language_of(item.path).name, item.version, escaped,
			)
		} else {
			body = fmt.tprintf(
				`{{"jsonrpc":"2.0","method":"textDocument/didChange","params":{{"textDocument":{{"uri":"%s","version":%d}},"contentChanges":[{{"text":"%s"}}]}}}}`,
				uri, item.version, escaped,
			)
		}
	}
	job.frame = fmt.aprintf("Content-Length: %d\r\n\r\n%s", len(body), body)
}

@(private)
_framed :: proc(data: rawptr) {
	job := (^Write_Job)(data)
	defer {
		_free_outgoing(job.e, &job.item)
		delete(job.frame)
		free(job)
	}
	s := job.server
	if s == nil do return
	s.framing = nil
	s.writing = process.write(s.process, transmute([]u8)job.frame)
}

@(private)
_drained :: proc(_: ^process.Process, data: rawptr) {
	s := (^Server)(data)
	s.writing = false
	_flush(s)
}

// _hear_report reads diagnostics on the server's own thread: there may be many.
@(private)
_hear_report :: proc(incoming: ^Incoming) {
	message, _ := incoming.value.(json.Object)
	if method, _ := message["method"].(json.String); method != "textDocument/publishDiagnostics" do return
	path, report := _parse_report(message["params"])
	if path != "" do incoming.extra = new_clone(Heard{path, report})
}

@(private)
_free_heard :: proc(extra: rawptr) {
	heard := (^Heard)(extra)
	delete(heard.path)
	_free_diagnostics(heard.report.items)
	free(heard)
}

@(private)
_received :: proc(p: ^process.Process, data: rawptr, message: rawptr) {
	s, incoming := (^Server)(data), (^Incoming)(message)
	kept := false
	defer if !kept do _free_incoming(incoming)
	switch incoming.what {
	case .Closed: // it can answer nothing any more; its end is told by _ended
		process.stop(p)
		return
	case .Broken:
		_give_up(s, "it does not speak the protocol")
		return
	case .Garbled, .Log:
		return
	case .Value:
	}
	if heard := (^Heard)(incoming.extra); heard != nil {
		_store_report(s, heard.path, heard.report)
		heard^ = {}
		return
	}
	obj, _ := incoming.value.(json.Object)
	id, has_id := obj["id"]
	method, has_method := obj["method"].(json.String)
	switch {
	case has_method && has_id:
		_answer(s, id, method, obj["params"])
	case has_method:
		if method == "window/showMessage" do _show_message(s, obj["params"])
	case has_id:
		number := _json_int(id)
		asked, waiting := s.pending[number]
		if !waiting do return // withdrawn
		delete_key(&s.pending, number)
		kept = _answered(s, asked, obj, incoming)
	}
}

// _answered hands the answer to whoever asked. It returns true when incoming
// is still needed.
@(private)
_answered :: proc(s: ^Server, asked: Pending, message: json.Object, incoming: ^Incoming) -> (kept: bool) {
	result := message["result"]
	if problem, failed := message["error"].(json.Object); failed {
		text, _ := problem["message"].(json.String)
		text = _one_line(text)
		if asked.kind == .Initialize {
			_give_up(s, text if text != "" else "it could not start")
			return
		}
		if !asked.auto do editor.fail(s.client.e, "LSP server %s: %s", _name(s), text if text != "" else "the request failed")
		result = nil
		if asked.kind != .Signature && asked.kind != .Semantic_Tokens do return
	}
	switch asked.kind {
	case .Initialize: _initialized(s, result)
	case .Definition: _show_definition(s, asked, result)
	case .References, .Document_Symbols, .Workspace_Symbols:
		_list_answer(s, asked, result, incoming)
		return true
	case .Hover: _show_hover(s, asked, result)
	case .Format: _handle_format(s, asked, result)
	case .Code_Action: _handle_code_actions(s, asked, result)
	case .Completion: _handle_completion(s, asked, result)
	case .Rename: _handle_rename(s, asked, result)
	case .Signature: _show_signature(s, asked, result)
	case .Semantic_Tokens: _handle_semantic_tokens(s, asked, result)
	}
	return
}

// _wanted tells whether the answer to what the person asked still fits: the
// text is the one asked about, and they did not go on to something else.
@(private)
_wanted :: proc(c: ^Client, asked: Pending) -> bool {
	e := c.e
	if e.current.id == asked.id && e.current.version == asked.version && e.mode != editor.INSERT && !e.prompt.active && !e.consent.active && !e.hold.active {
		return true
	}
	if !e.hold.active do editor.say(e, "The answer about %s came too late", KINDS[asked.kind].what)
	return false
}

// _answer answers a question of the server.
@(private)
_answer :: proc(s: ^Server, id: json.Value, method: string, params: json.Value) {
	options, _ := params.(json.Object)
	result := "null"
	switch method {
	case "workspace/configuration":
		// null for each: tzt has no settings for it.
		items, _ := options["items"].(json.Array)
		nulls := make([]string, len(items), context.temp_allocator)
		for &null in nulls do null = "null"
		result = fmt.tprintf("[%s]", strings.join(nulls, ",", context.temp_allocator))
	case "workspace/workspaceFolders":
		result = fmt.tprintf(`[{{"uri":"%s","name":"%s"}}]`, _path_to_uri(s.root), _escape_json(filepath.base(s.root)))
	case "workspace/applyEdit":
		result = `{"applied":false,"failureReason":"tzt changes files only when it is asked to"}`
	case "window/showDocument":
		result = `{"success":false}`
	case "window/showMessageRequest":
		_show_message(s, params)
	case "window/workDoneProgress/create":
	case "client/registerCapability":
		_register(s, options["registrations"], can = true)
	case "client/unregisterCapability":
		_register(s, options["unregisterations"], can = false) // spelled like this in the protocol
	case:
		_enqueue(s, {body = fmt.aprintf(
			`{{"jsonrpc":"2.0","id":%s,"error":{{"code":%d,"message":"tzt does not know %s"}}}}`,
			rpc.id_json(id), rpc.METHOD_NOT_FOUND, _escape_json(method),
		)})
		return
	}
	_enqueue(s, {body = fmt.aprintf(`{{"jsonrpc":"2.0","id":%s,"result":%s}}`, rpc.id_json(id), result)})
}

// _show_message shows errors; the rest is small talk.
@(private)
_show_message :: proc(s: ^Server, params: json.Value) {
	ERROR :: 1
	message, _ := params.(json.Object)
	text, _ := message["message"].(json.String)
	if _json_int(message["type"]) == ERROR && text != "" do editor.fail(s.client.e, "LSP server %s: %s", _name(s), _one_line(text))
}
