package lsp

// The life of one server. Everything known about it and asked of it is kept
// here, so whatever happens to it ends with it.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "tzt:editor"
import "tzt:process"
import "tzt:rpc"

@(private)
State :: enum {
	New,
	Starting, // until it has said what it can do
	Ready,
	Gone, // stopped, died or never came up; only the person starts it again
}

Server :: struct {
	client:      ^Client,
	command:     string,
	root:        string,
	state:       State,
	process:     ^process.Process, // nil: none
	encoding:    Encoding,
	can:         bit_set[Kind],
	sync:        Sync,
	completion_triggers: [dynamic]string,
	signature_triggers:  [dynamic]string,
	token_types: [dynamic]string,
	next_id:     int,
	told:        int, // counts how often its text of any file became another
	pending:     map[int]Pending,
	diagnostics: map[string]Report, // by path
	queue:       [dynamic]Outgoing,
	framing:     ^Write_Job, // the message being put together
	writing:     bool, // it has not taken the last message yet
}

// _alive tells whether s runs, or is about to.
@(private)
_alive :: proc(s: ^Server) -> bool {
	return s != nil && (s.state == .Starting || s.state == .Ready)
}

// _name returns what to call s in messages.
@(private)
_name :: proc(s: ^Server) -> string {
	program, _, _ := strings.partition(s.command, " ")
	return filepath.base(program)
}

@(private)
_launch :: proc(s: ^Server) {
	c := s.client
	s.state = .Starting
	s.process = process.start(&c.e.jobs, strings.fields(s.command, context.temp_allocator), s.root, {
		data = s,
		started = _started,
		drained = _drained,
		ended = _ended,
		reader = rpc.reader(.Length, _received, {run = _hear_report, drop = _free_heard}),
	})
	// Files that were open before may belong to it too.
	for d in c.e.documents do _attach(c, d, .No)
}

@(private)
_started :: proc(_: ^process.Process, data: rawptr) {
	s := (^Server)(data)
	_ask(s, {kind = .Initialize}, _initialize_params(s.root, SNIPPET_COMMAND in s.client.e.commands))
	editor.say(s.client.e, "LSP started: %s", _name(s))
}

@(private)
_ended :: proc(_: ^process.Process, data: rawptr, end: process.End) {
	s := (^Server)(data)
	_lose(s)
	switch end.how {
	case .Not_Started:
		editor.fail(s.client.e, "Failed to start LSP: %s: %s", _name(s), end.problem)
	case .Exited:
		editor.fail(s.client.e, "LSP server %s ended with exit code %d (:lsp starts it again)", _name(s), end.code)
	case .Killed:
		editor.fail(s.client.e, "LSP server %s was ended by signal %d (:lsp starts it again)", _name(s), end.code)
	}
}

// _give_up ends a server that is of no use.
@(private)
_give_up :: proc(s: ^Server, why: string) {
	_stop(s)
	editor.fail(s.client.e, "LSP server %s stopped: %s", _name(s), why)
}

@(private)
_stop :: proc(s: ^Server) {
	if s.process != nil do process.abandon(s.process)
	_lose(s)
}

// _lose forgets what only mattered while the server ran. Answers still on
// their way have nobody left to come to.
@(private)
_lose :: proc(s: ^Server) {
	c := s.client
	s.process = nil
	s.state = .Gone
	s.can, s.sync, s.encoding = {}, {}, .Utf16
	s.writing = false
	if s.framing != nil do s.framing.server = nil
	s.framing = nil
	for &message in s.queue do _free_outgoing(c.e, &message)
	clear(&s.queue)
	clear(&s.pending)
	_clear_strings(&s.completion_triggers)
	_clear_strings(&s.signature_triggers)
	_clear_strings(&s.token_types)
	for path, report in s.diagnostics {
		delete(path)
		_free_diagnostics(report.items)
	}
	clear(&s.diagnostics)
	for d, f in c.files {
		if f.server != s do continue
		f.open, f.tokens_asked = false, false
		_clear_diagnostics(d)
		editor.clear_spans(d, SEMANTIC_LAYER)
		if c.signature.document == d do _close_signature(c)
		if c.completion.doc == d {
			editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
			_clear_completion(c)
		}
	}
	if c.recent == s do c.recent = nil
}

@(private)
_free_server :: proc(s: ^Server) {
	delete(s.command)
	delete(s.root)
	delete(s.completion_triggers)
	delete(s.signature_triggers)
	delete(s.token_types)
	delete(s.pending)
	delete(s.diagnostics)
	delete(s.queue)
	free(s)
}

@(private)
_clear_strings :: proc(list: ^[dynamic]string) {
	for item in list do delete(item)
	clear(list)
}

@(private)
_initialize_params :: proc(root: string, snippets: bool) -> string {
	uri := _path_to_uri(root)
	capabilities, _ := strings.replace(CLIENT_CAPABILITIES, SNIPPET_SUPPORT, "true" if snippets else "false", 1, context.temp_allocator)
	return fmt.tprintf(
		`{{"processId":null,"clientInfo":{{"name":"tzt"}},"rootUri":"%s","workspaceFolders":[{{"uri":"%s","name":"%s"}}],"capabilities":%s}}`,
		uri, uri, _escape_json(filepath.base(root)), capabilities,
	)
}
