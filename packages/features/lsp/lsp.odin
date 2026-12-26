package lsp

// Asynchronous Language Server Protocol (LSP) client over JSON-RPC 2.0 stdio.
// Opt-in via :lsp / :lsp-start or `set lsp-auto on` in config so startup and
// idle budgets stay untouched when disabled.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "tzt:buffer"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

@(private)
Pending_Kind :: enum {
	Initialize,
	Definition,
	Hover,
	Format,
	Code_Action,
	Completion,
	Rename,
}

@(private)
Pending_Req :: struct {
	kind:      Pending_Kind,
	doc:       ^editor.Document,
	version:   u64,
	cursor:    int,
	then_save: bool,
}

// The span and note layers diagnostics are shown in.
@(private)
DIAGNOSTICS_LAYER :: "diagnostics"

@(private)
Diagnostic :: struct {
	line:     int,
	col:      int,
	end_line: int,
	end_col:  int,
	severity: int, // 1=Error, 2=Warning, 3=Info, 4=Hint
	message:  string,
}

@(private)
Text_Edit :: struct {
	start_line, start_col: int,
	end_line, end_col:     int,
	new_text:              string,
}

@(private)
File_Edits :: struct {
	path:  string,
	edits: [dynamic]Text_Edit,
}

@(private)
Diag_Entry :: struct {
	path: string,
	line: int,
}

@(private)
Diag_State :: struct {
	entries: [dynamic]Diag_Entry,
}

@(private)
Action_Item :: struct {
	title: string,
	files: [dynamic]File_Edits,
}

@(private)
Action_State :: struct {
	client: ^Client,
	target: ^editor.Document,
	items:  [dynamic]Action_Item,
}

@(private)
Rename_State :: struct {
	client: ^Client,
	files:  [dynamic]File_Edits,
}

@(private)
Completion_Cache :: struct {
	doc:      ^editor.Document,
	version:  u64,
	start:    int,
	end:      int,
	index:    int,
	items:    [dynamic]string,
}

@(private)
Read_Job :: struct {
	client:  ^Client,
	stdout:  ^os.File,
	payload: []u8,
	eof:     bool,
}

Client :: struct {
	e:              ^editor.Editor,
	running:        bool,
	initialized:    bool,
	stopping:       bool,
	reader_active:  bool,
	auto_start:     bool,
	format_on_save: bool,
	skip_next_save: bool,
	process:        os.Process,
	stdin_w:        ^os.File,
	stdout_r:       ^os.File,
	next_id:        int,
	pending:        map[int]Pending_Req,
	servers:        map[string]string, // ext -> cmdline
	opened:         map[string]int, // path -> lsp doc version
	diagnostics:    map[string][dynamic]Diagnostic,
	completion:     Completion_Cache,
	root:           string,
}

add :: proc(e: ^editor.Editor) -> ^Client {
	c := new(Client)
	c.e = e
	bind :: proc(e: ^editor.Editor, c: ^Client, name: string, run: proc(^editor.Editor, rawptr, string, bool)) {
		editor.add_command(e, name, {run = run, data = c})
	}
	bind(e, c, "lsp", _cmd_start)
	bind(e, c, "lsp-start", _cmd_start)
	bind(e, c, "lsp-stop", _cmd_stop)
	bind(e, c, "lsp-def", _cmd_def)
	bind(e, c, "lsp-hover", _cmd_hover)
	bind(e, c, "lsp-diag", _cmd_diag)
	bind(e, c, "fmt", _cmd_format)
	bind(e, c, "lsp-fmt", _cmd_format)
	bind(e, c, "lsp-fix", _cmd_code_action)
	bind(e, c, "lsp-complete", _cmd_complete)
	bind(e, c, "lsp-rename", _cmd_rename)
	bind(e, c, "lsp-config", _cmd_config)
	bind(e, c, "lsp-auto", _cmd_auto)
	bind(e, c, "lsp-format-on-save", _cmd_format_on_save)
	editor.add_hook(e, {
		on_open   = _on_open,
		on_change = _on_change,
		on_save   = _on_save,
		on_close  = _on_close,
		data      = c,
	})
	return c
}

remove :: proc(c: ^Client) {
	if c == nil do return
	stop(c)
	_clear_diagnostics(c)
	delete(c.diagnostics)
	delete(c.pending)
	for k, v in c.servers {
		delete(k)
		delete(v)
	}
	delete(c.servers)
	for k in c.opened do delete(k)
	delete(c.opened)
	_clear_completion(c)
	delete(c.completion.items)
	delete(c.root)
	free(c)
}

start :: proc(c: ^Client, cmd_line: string) -> bool {
	if c.running {
		editor.fail(c.e, "LSP is already running (:lsp-stop first)")
		return false
	}
	cmdline := strings.trim_space(cmd_line)
	if cmdline == "" {
		cmdline = _server_for(c, c.e.current.path)
		if cmdline == "" {
			editor.fail(c.e, "No default LSP server for this file (:lsp <command>)")
			return false
		}
	}
	argv := _split_args(cmdline, context.temp_allocator)
	if len(argv) == 0 {
		editor.fail(c.e, "Empty LSP command")
		return false
	}

	in_r, in_w, err1 := os.pipe()
	if err1 != nil {
		editor.fail(c.e, "LSP pipe failed")
		return false
	}
	out_r, out_w, err2 := os.pipe()
	if err2 != nil {
		os.close(in_r)
		os.close(in_w)
		editor.fail(c.e, "LSP pipe failed")
		return false
	}

	cwd, cwd_err := os.get_working_directory(context.allocator)
	if cwd_err != nil do cwd = strings.clone(".")
	proc_handle, start_err := os.process_start({
		working_dir = cwd,
		command     = argv,
		stdin       = in_r,
		stdout      = out_w,
		stderr      = nil,
	})
	os.close(in_r)
	os.close(out_w)
	if start_err != nil {
		os.close(in_w)
		os.close(out_r)
		delete(cwd)
		editor.fail(c.e, "Failed to start LSP: %s", argv[0])
		return false
	}

	delete(c.root)
	c.root = cwd
	c.process = proc_handle
	c.stdin_w = in_w
	c.stdout_r = out_r
	c.running = true
	c.initialized = false
	sync.atomic_store(&c.stopping, false)
	c.next_id = 1
	clear(&c.pending)
	for k in c.opened do delete(k)
	clear(&c.opened)

	_schedule_read(c)
	_send_initialize(c)
	editor.say(c.e, "LSP started: %s", argv[0])
	return true
}

stop :: proc(c: ^Client) {
	if !c.running do return
	sync.atomic_store(&c.stopping, true)
	if c.stdin_w != nil {
		_send_request(c, "shutdown", "{}", {})
		_send_notification(c, "exit", "{}")
		os.close(c.stdin_w)
		c.stdin_w = nil
	}
	_ = os.process_kill(c.process)
	_, _ = os.process_wait(c.process)
	if c.stdout_r != nil {
		os.close(c.stdout_r)
		c.stdout_r = nil
	}
	for c.reader_active do editor.collect(c.e, wait = true)
	c.running = false
	c.initialized = false
	clear(&c.pending)
	for k in c.opened do delete(k)
	clear(&c.opened)
	_clear_completion(c)
	for d in c.e.documents do _clear_doc_diagnostics(d)
	_clear_diagnostics(c)
}

@(private)
_cmd_start :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	start((^Client)(data), arguments)
}

@(private)
_cmd_stop :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	if !c.running {
		editor.say(e, "LSP is not running")
		return
	}
	stop(c)
	editor.say(e, "LSP stopped")
}

@(private)
_cmd_config :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	c := (^Client)(data)
	ext, _, cmd := strings.partition(strings.trim_space(arguments), " ")
	cmd = strings.trim_space(cmd)
	if ext == "" || cmd == "" do return
	if ext in c.servers {
		k, v := delete_key(&c.servers, ext)
		delete(k)
		delete(v)
	}
	c.servers[strings.clone(ext)] = strings.clone(cmd)
}

@(private)
_cmd_auto :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	(^Client)(data).auto_start = strings.trim_space(arguments) == "on"
}

@(private)
_cmd_format_on_save :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	(^Client)(data).format_on_save = strings.trim_space(arguments) == "on"
}

@(private)
_cmd_def :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_request_at_cursor((^Client)(data), "textDocument/definition", .Definition)
}

@(private)
_cmd_hover :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_request_at_cursor((^Client)(data), "textDocument/hover", .Hover)
}

@(private)
_cmd_format :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_request_format((^Client)(data), false)
}

@(private)
_prepare_cursor_req :: proc(c: ^Client) -> (d: ^editor.Document, uri_esc: string, line, col: int, ok: bool) {
	if !_ready_doc(c) do return
	d = c.e.current
	_ensure_open(c, d)
	line, col = _cursor_pos(d)
	uri := _path_to_uri(d.path, context.temp_allocator)
	uri_esc = _escape_json(uri, context.temp_allocator)
	return d, uri_esc, line, col, true
}

@(private)
Byte_Edit :: struct {
	start, end: int,
	text:       string,
}

@(private)
_send_doc_req :: proc(c: ^Client, d: ^editor.Document, method, params: string, kind: Pending_Kind, then_save := false) {
	_send_request(c, method, params, Pending_Req{
		kind = kind, doc = d, version = d.version, cursor = d.view.cursor, then_save = then_save,
	})
}

@(private)
_request_format :: proc(c: ^Client, then_save: bool) {
	d, uri_esc, _, _, ok := _prepare_cursor_req(c)
	if !ok do return
	params := fmt.tprintf(`{{"textDocument":{{"uri":"%s"}},"options":{{"tabSize":4,"insertSpaces":false}}}}`, uri_esc)
	_send_doc_req(c, d, "textDocument/formatting", params, .Format, then_save)
}

@(private)
_cmd_code_action :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	d, uri_esc, line, col, ok := _prepare_cursor_req(c)
	if !ok do return
	diags_json := _line_diags_json(c, d.path, line, context.temp_allocator)
	params := fmt.tprintf(
		`{{"textDocument":{{"uri":"%s"}},"range":{{"start":{{"line":%d,"character":%d}},"end":{{"line":%d,"character":%d}}}},"context":{{"diagnostics":[%s]}}}}`,
		uri_esc, line, col, line, col, diags_json,
	)
	_send_doc_req(c, d, "textDocument/codeAction", params, .Code_Action)
}

@(private)
_cmd_complete :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	if !_ready_doc(c) do return
	d := c.e.current
	if c.completion.doc == d && c.completion.version == d.version &&
	   d.view.cursor == c.completion.end && len(c.completion.items) > 1 {
		c.completion.index = (c.completion.index + 1) % len(c.completion.items)
		item := c.completion.items[c.completion.index]
		editor.insert(c.e, c.completion.start, c.completion.end, item)
		c.completion.end = c.completion.start + len(item)
		c.completion.version = d.version
		editor.say(c.e, "Completion %d/%d: %s", c.completion.index + 1, len(c.completion.items), item)
		return
	}
	_request_at_cursor(c, "textDocument/completion", .Completion)
}

@(private)
_cmd_rename :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	c := (^Client)(data)
	new_name := strings.trim_space(arguments)
	if new_name == "" {
		editor.fail(c.e, "Usage: :lsp-rename <new-name>")
		return
	}
	d, uri_esc, line, col, ok := _prepare_cursor_req(c)
	if !ok do return
	params := fmt.tprintf(
		`{{"textDocument":{{"uri":"%s"}},"position":{{"line":%d,"character":%d}},"newName":"%s"}}`,
		uri_esc, line, col, _escape_json(new_name, context.temp_allocator),
	)
	_send_doc_req(c, d, "textDocument/rename", params, .Rename)
}

@(private)
_cmd_diag :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	if len(c.diagnostics) == 0 {
		editor.say(e, "No diagnostics")
		return
	}
	state := new(Diag_State)
	b := strings.builder_make(context.temp_allocator)
	paths := make([dynamic]string, context.temp_allocator)
	for p in c.diagnostics do append(&paths, p)
	slice.sort(paths[:])
	count := 0
	for p in paths {
		for dg in c.diagnostics[p] {
			if count > 0 do strings.write_byte(&b, '\n')
			sev := "INFO"
			if dg.severity == 1 do sev = "ERROR"
			else if dg.severity == 2 do sev = "WARN"
			fmt.sbprintf(&b, "%s:%d: [%s] %s", p, dg.line + 1, sev, dg.message)
			append(&state.entries, Diag_Entry{path = strings.clone(p), line = dg.line})
			count += 1
		}
	}
	if count == 0 {
		_forget_diag(state)
		editor.say(e, "No diagnostics")
		return
	}
	editor.new_scratch(e, "[diagnostics]", {forget = _forget_diag, follow = _follow_diag}, state, b.buf[:])
}

@(private)
_forget_diag :: proc(state: rawptr) {
	if state == nil do return
	s := (^Diag_State)(state)
	for e in s.entries do delete(e.path)
	delete(s.entries)
	free(s)
}

@(private)
_follow_diag :: proc(state: rawptr, _: string, line: string) -> editor.Follow_Target {
	s := (^Diag_State)(state)
	if s == nil || len(line) == 0 do return {}
	head, sep, _ := strings.partition(line, ": [")
	if sep == "" do return {}
	colon := strings.last_index_byte(head, ':')
	if colon <= 0 do return {}
	n, ok := strconv.parse_int(head[colon + 1:], 10)
	if !ok || n < 1 do return {}
	path := head[:colon]
	for e in s.entries do if e.path == path && e.line == n - 1 {
		return {path = e.path, line = e.line}
	}
	return {path = path, line = n - 1}
}

@(private)
_ready_doc :: proc(c: ^Client) -> bool {
	if !c.running || !c.initialized {
		editor.fail(c.e, "LSP is not ready (run :lsp)")
		return false
	}
	if c.e.current.path == "" {
		editor.fail(c.e, "Buffer has no file path")
		return false
	}
	return true
}

@(private)
_request_at_cursor :: proc(c: ^Client, method: string, kind: Pending_Kind) {
	d, uri_esc, line, col, ok := _prepare_cursor_req(c)
	if !ok do return
	params := fmt.tprintf(`{{"textDocument":{{"uri":"%s"}},"position":{{"line":%d,"character":%d}}}}`, uri_esc, line, col)
	_send_request(c, method, params, Pending_Req{kind = kind, doc = d, version = d.version, cursor = d.view.cursor})
}

@(private)
_doc_ready :: proc(c: ^Client, d: ^editor.Document) -> bool {
	return c.running && c.initialized && d != nil && d.path != ""
}

@(private)
_send_doc_event :: proc(c: ^Client, path, method: string) {
	uri := _path_to_uri(path, context.temp_allocator)
	params := fmt.tprintf(`{{"textDocument":{{"uri":"%s"}}}}`, _escape_json(uri, context.temp_allocator))
	_send_notification(c, method, params)
}

@(private)
_on_open :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	if d == nil || d.path == "" do return
	if !c.running && c.auto_start && filepath.is_abs(d.path) {
		if cmd := _server_for(c, d.path); cmd != "" do start(c, cmd)
	}
	if !_doc_ready(c, d) do return
	_ensure_open(c, d)
	_apply_doc_diagnostics(c, d)
}

@(private)
_on_change :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	if !_doc_ready(c, d) do return
	ver, exists := c.opened[d.path]
	if !exists {
		_ensure_open(c, d)
		return
	}
	ver += 1
	c.opened[d.path] = ver
	text := _doc_text(d, context.temp_allocator)
	uri := _path_to_uri(d.path, context.temp_allocator)
	params := fmt.tprintf(
		`{{"textDocument":{{"uri":"%s","version":%d}},"contentChanges":[{{"text":"%s"}}]}}`,
		_escape_json(uri, context.temp_allocator), ver, _escape_json(text, context.temp_allocator),
	)
	_send_notification(c, "textDocument/didChange", params)
}

@(private)
_on_save :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	if !_doc_ready(c, d) || d.path not_in c.opened do return
	_send_doc_event(c, d.path, "textDocument/didSave")
	if c.format_on_save && !c.skip_next_save && d == c.e.current {
		_request_format(c, true)
	}
	c.skip_next_save = false
}

@(private)
_on_close :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	if c.completion.doc == d do _clear_completion(c)
	if !_doc_ready(c, d) do return
	if d.path in c.opened {
		key, _ := delete_key(&c.opened, d.path)
		delete(key)
		_send_doc_event(c, d.path, "textDocument/didClose")
	}
}

@(private)
_ensure_open :: proc(c: ^Client, d: ^editor.Document) {
	if d.path == "" || d.path in c.opened || !filepath.is_abs(d.path) do return
	c.opened[strings.clone(d.path)] = 1
	text := _doc_text(d, context.temp_allocator)
	uri := _path_to_uri(d.path, context.temp_allocator)
	lang := _language_id(d.path)
	params := fmt.tprintf(
		`{{"textDocument":{{"uri":"%s","languageId":"%s","version":1,"text":"%s"}}}}`,
		_escape_json(uri, context.temp_allocator), lang, _escape_json(text, context.temp_allocator),
	)
	_send_notification(c, "textDocument/didOpen", params)
}

@(private)
_send_initialize :: proc(c: ^Client) {
	uri := _path_to_uri(c.root, context.temp_allocator)
	params := fmt.tprintf(
		`{{"processId":null,"rootUri":"%s","capabilities":{{"textDocument":{{"synchronization":{{"didSave":true}},"publishDiagnostics":{{}},"formatting":{{}},"codeAction":{{}},"completion":{{}},"rename":{{}}}}}}}}`,
		_escape_json(uri, context.temp_allocator),
	)
	_send_request(c, "initialize", params, Pending_Req{kind = .Initialize})
}

@(private)
_send_request :: proc(c: ^Client, method, params_json: string, req: Maybe(Pending_Req)) {
	if c.stdin_w == nil do return
	id := c.next_id
	c.next_id += 1
	if r, ok := req.?; ok do c.pending[id] = r
	body := fmt.tprintf(`{{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}}`, id, method, params_json)
	_write_frame(c, body)
}

@(private)
_send_notification :: proc(c: ^Client, method, params_json: string) {
	if c.stdin_w == nil do return
	body := fmt.tprintf(`{{"jsonrpc":"2.0","method":"%s","params":%s}}`, method, params_json)
	_write_frame(c, body)
}

@(private)
_write_frame :: proc(c: ^Client, body: string) {
	if c.stdin_w == nil do return
	frame := fmt.tprintf("Content-Length: %d\r\n\r\n%s", len(body), body)
	rest := transmute([]u8)frame
	for len(rest) > 0 {
		n, err := os.write(c.stdin_w, rest)
		if err != nil || n <= 0 do return
		rest = rest[n:]
	}
}

@(private)
_schedule_read :: proc(c: ^Client) {
	if !c.running || sync.atomic_load(&c.stopping) || c.stdout_r == nil do return
	job := new(Read_Job)
	job.client = c
	job.stdout = c.stdout_r
	c.reader_active = true
	jobs.start(&c.e.jobs, job, _read_work, _read_done)
}

@(private)
_read_work :: proc(data: rawptr) {
	job := (^Read_Job)(data)
	content_len := -1
	header := make([dynamic]u8, context.temp_allocator)
	one: [1]u8
	for {
		n, err := os.read(job.stdout, one[:])
		if err != nil || n <= 0 {
			job.eof = true
			return
		}
		append(&header, one[0])
		if len(header) >= 4 &&
		   header[len(header) - 4] == '\r' && header[len(header) - 3] == '\n' &&
		   header[len(header) - 2] == '\r' && header[len(header) - 1] == '\n' {
			content_len = _parse_content_length(string(header[:]))
			break
		}
		if len(header) > 8192 {
			job.eof = true
			return
		}
	}
	if content_len <= 0 || content_len > 16 * 1024 * 1024 {
		job.eof = true
		return
	}
	buf := make([]u8, content_len)
	pos := 0
	for pos < content_len {
		n, err := os.read(job.stdout, buf[pos:])
		if err != nil || n <= 0 {
			delete(buf)
			job.eof = true
			return
		}
		pos += n
	}
	job.payload = buf
}

@(private)
_read_done :: proc(data: rawptr) {
	job := (^Read_Job)(data)
	c := job.client
	defer {
		delete(job.payload)
		free(job)
	}
	c.reader_active = false
	if sync.atomic_load(&c.stopping) || !c.running do return
	if job.eof {
		c.running = false
		c.initialized = false
		if c.stdin_w != nil {
			os.close(c.stdin_w)
			c.stdin_w = nil
		}
		if c.stdout_r != nil {
			os.close(c.stdout_r)
			c.stdout_r = nil
		}
		_, _ = os.process_wait(c.process)
		return
	}
	_handle_message(c, job.payload)
	_schedule_read(c)
}

@(private)
_handle_message :: proc(c: ^Client, payload: []u8) {
	val, err := json.parse(payload, allocator = context.temp_allocator)
	if err != nil do return
	obj, is_obj := val.(json.Object)
	if !is_obj do return

	if id_val, has_id := obj["id"]; has_id {
		id := _json_int(id_val)
		if req, ok := c.pending[id]; ok {
			delete_key(&c.pending, id)
			_handle_response(c, req, obj)
		}
		return
	}
	if method_val, has_method := obj["method"]; has_method {
		method, ok := method_val.(json.String)
		if ok && method == "textDocument/publishDiagnostics" {
			if params_val, has_p := obj["params"]; has_p {
				_handle_diagnostics(c, params_val)
			}
		}
	}
}

@(private)
_handle_response :: proc(c: ^Client, req: Pending_Req, obj: json.Object) {
	if _, has_err := obj["error"]; has_err {
		editor.fail(c.e, "LSP request failed")
		return
	}
	result, has_res := obj["result"]
	switch req.kind {
	case .Initialize:
		c.initialized = true
		_send_notification(c, "initialized", "{}")
		for d in c.e.documents do _ensure_open(c, d)
	case .Definition:
		if !has_res {
			editor.say(c.e, "No definition found")
			return
		}
		path, line, ok := _extract_location(result)
		if !ok {
			editor.say(c.e, "No definition found")
			return
		}
		editor.open_at(c.e, path, line)
	case .Hover:
		if !has_res {
			editor.say(c.e, "No hover info")
			return
		}
		text := _extract_hover(result)
		if text == "" {
			editor.say(c.e, "No hover info")
			return
		}
		if strings.contains_rune(text, '\n') {
			editor.new_scratch(c.e, "[hover]", {}, nil, transmute([]u8)text)
		} else {
			editor.say(c.e, "%s", text)
		}
	case .Format:
		_handle_format(c, req, result, has_res)
	case .Code_Action:
		_handle_code_actions(c, req, result, has_res)
	case .Completion:
		_handle_completion(c, req, result, has_res)
	case .Rename:
		_handle_rename(c, req, result, has_res)
	}
}

@(private)
_doc_alive :: proc(e: ^editor.Editor, d: ^editor.Document) -> bool {
	for x in e.documents do if x == d do return true
	return false
}

@(private)
_handle_format :: proc(c: ^Client, req: Pending_Req, result: json.Value, has_res: bool) {
	if !has_res || !_doc_alive(c.e, req.doc) || req.doc.version != req.version do return
	arr, ok := result.(json.Array)
	if !ok || len(arr) == 0 {
		if !req.then_save do editor.say(c.e, "Already formatted")
		return
	}
	edits := _parse_text_edits(arr, context.temp_allocator)
	if len(edits) == 0 do return
	changed := _apply_doc_edits(c.e, req.doc, edits[:])
	if changed {
		editor.say(c.e, "Formatted (%d edits)", len(edits))
		if req.then_save && req.doc == c.e.current {
			c.skip_next_save = true
			editor.save(c.e)
		}
	}
}

@(private)
_handle_code_actions :: proc(c: ^Client, req: Pending_Req, result: json.Value, has_res: bool) {
	arr, ok := result.(json.Array)
	if !has_res || !_doc_alive(c.e, req.doc) || !ok || len(arr) == 0 {
		editor.say(c.e, "No code actions")
		return
	}
	items := make([dynamic]Action_Item)
	for entry in arr {
		a_obj, ok_a := entry.(json.Object)
		if !ok_a do continue
		title, ok_t := a_obj["title"].(json.String)
		if !ok_t || title == "" do continue
		edit_val, has_e := a_obj["edit"]
		if !has_e do continue
		files := _parse_workspace_edit(edit_val)
		if len(files) == 0 {
			delete(files)
			continue
		}
		append(&items, Action_Item{title = strings.clone(title), files = files})
	}
	if len(items) == 0 {
		delete(items)
		editor.say(c.e, "No applicable code actions")
		return
	}
	if len(items) == 1 {
		_apply_workspace_files(c, req.doc, items[0].files[:], items[0].title)
		_free_action_items(&items)
		return
	}
	state := new(Action_State)
	state.client = c
	state.target = req.doc
	state.items = items
	b := strings.builder_make(context.temp_allocator)
	for it, i in state.items {
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%d  %s", i + 1, it.title)
	}
	editor.new_scratch(c.e, "[actions]", {forget = _forget_actions, follow = _follow_actions}, state, b.buf[:])
}

@(private)
_forget_actions :: proc(state: rawptr) {
	if state == nil do return
	s := (^Action_State)(state)
	_free_action_items(&s.items)
	free(s)
}

@(private)
_free_action_items :: proc(items: ^[dynamic]Action_Item) {
	for &it in items {
		delete(it.title)
		_free_file_edits(&it.files)
	}
	delete(items^)
}

@(private)
_follow_actions :: proc(state: rawptr, _: string, line: string) -> editor.Follow_Target {
	s := (^Action_State)(state)
	if s == nil || line == "" do return {}
	num_s, _, _ := strings.partition(line, " ")
	idx, ok := strconv.parse_int(num_s, 10)
	if !ok || idx < 1 || idx > len(s.items) do return {}
	item := &s.items[idx - 1]
	_apply_workspace_files(s.client, s.target, item.files[:], item.title)
	return {document = s.target, line = -1}
}

@(private)
_handle_completion :: proc(c: ^Client, req: Pending_Req, result: json.Value, has_res: bool) {
	if !has_res || !_doc_alive(c.e, req.doc) || req.doc.version != req.version || req.doc != c.e.current {
		return
	}
	arr: json.Array
	switch r in result {
	case json.Array:
		arr = r
	case json.Object:
		if it, ok := r["items"].(json.Array); ok do arr = it
	case json.Null, json.Integer, json.Float, json.Boolean, json.String:
		return
	}
	if len(arr) == 0 {
		editor.say(c.e, "No completions")
		return
	}
	_clear_completion(c)
	for entry in arr {
		obj, ok := entry.(json.Object)
		if !ok do continue
		text := ""
		if it, ok_i := obj["insertText"].(json.String); ok_i && it != "" {
			text = it
		} else if lb, ok_l := obj["label"].(json.String); ok_l && lb != "" {
			text = lb
		}
		if text != "" do append(&c.completion.items, strings.clone(text))
	}
	if len(c.completion.items) == 0 {
		editor.say(c.e, "No completions")
		return
	}
	// Replace current identifier prefix before cursor.
	d := req.doc
	line_start := rope.line_start(d.text, rope.line_of(d.text, req.cursor))
	word_start := req.cursor
	buf := make([]u8, req.cursor - line_start, context.temp_allocator)
	if len(buf) > 0 {
		rope.read(d.text, line_start, buf)
		i := len(buf)
		for i > 0 && _is_word_byte(buf[i - 1]) do i -= 1
		word_start = line_start + i
	}
	first := c.completion.items[0]
	editor.insert(c.e, word_start, req.cursor, first)
	c.completion.doc = d
	c.completion.version = d.version
	c.completion.start = word_start
	c.completion.end = word_start + len(first)
	c.completion.index = 0
	if len(c.completion.items) > 1 {
		editor.say(c.e, "Completion 1/%d: %s (Ctrl-n next)", len(c.completion.items), first)
	} else {
		editor.say(c.e, "Completed: %s", first)
	}
}

@(private)
_clear_completion :: proc(c: ^Client) {
	for s in c.completion.items do delete(s)
	clear(&c.completion.items)
	c.completion.doc = nil
}

@(private)
_handle_rename :: proc(c: ^Client, req: Pending_Req, result: json.Value, has_res: bool) {
	if !has_res || !_doc_alive(c.e, req.doc) {
		editor.say(c.e, "Nothing to rename")
		return
	}
	files := _parse_workspace_edit(result)
	if len(files) == 0 {
		delete(files)
		editor.say(c.e, "Nothing to rename")
		return
	}
	if len(files) == 1 && files[0].path == req.doc.path {
		_apply_doc_edits(c.e, req.doc, files[0].edits[:])
		editor.say(c.e, "Renamed (%d edits)", len(files[0].edits))
		_free_file_edits(&files)
		return
	}
	// Multi-file rename: open [rename] buffer where :w previews & applies with consent.
	state := new(Rename_State)
	state.client = c
	state.files = files
	b := strings.builder_make(context.temp_allocator)
	for f, i in state.files {
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%s (%d edits)", f.path, len(f.edits))
	}
	editor.new_scratch(c.e, "[rename]", {save = _save_rename, forget = _forget_rename}, state, b.buf[:])
	editor.say(c.e, "Rename plan ready (%d files) — :w to preview and apply", len(state.files))
}

@(private)
_forget_rename :: proc(state: rawptr) {
	if state == nil do return
	s := (^Rename_State)(state)
	_free_file_edits(&s.files)
	free(s)
}

@(private)
_save_rename :: proc(s: ^editor.Save) -> editor.Save_Status {
	st := (^Rename_State)(s.state)
	if st == nil || len(st.files) == 0 {
		s.message = strings.clone("Nothing to apply")
		return .Failed
	}
	plan_b := strings.builder_make(context.temp_allocator)
	for f, i in st.files {
		if i > 0 do strings.write_byte(&plan_b, '\n')
		fmt.sbprintf(&plan_b, "edit %s (%d edits)", f.path, len(f.edits))
	}
	plan := strings.to_string(plan_b)
	if s.agreed != plan {
		s.plan = strings.clone(plan)
		return .Needs_Consent
	}
	applied := 0
	for f in st.files {
		if err := _apply_file_on_disk(f.path, f.edits[:]); err != "" {
			s.message = err
			return .Failed
		}
		applied += 1
	}
	s.message = fmt.aprintf("Applied rename to %d files", applied)
	return .Saved
}

@(private)
_apply_workspace_files :: proc(c: ^Client, target: ^editor.Document, files: []File_Edits, title: string) {
	applied := 0
	for f in files {
		doc: ^editor.Document
		for d in c.e.documents do if d.path == f.path {
			doc = d
			break
		}
		if doc != nil {
			if _apply_doc_edits(c.e, doc, f.edits[:]) do applied += 1
		} else if target != nil && f.path == target.path {
			if _apply_doc_edits(c.e, target, f.edits[:]) do applied += 1
		}
	}
	editor.say(c.e, "Applied: %s (%d files)", title, applied)
}

@(private)
_rope_range :: proc(text: ^rope.Node, last_line, l0, c0, l1, c1: int) -> (int, int) {
	a := clamp(l0, 0, last_line)
	b := clamp(l1, a, last_line)
	st := min(rope.line_start(text, a) + max(c0, 0), rope.line_end(text, a))
	en := min(rope.line_start(text, b) + max(c1, 0), rope.line_end(text, b))
	return st, max(st, en)
}

@(private)
_sort_byte_edits :: proc(raw: []Byte_Edit) {
	slice.sort_by(raw, proc(a, b: Byte_Edit) -> bool {
		return a.start < b.start || (a.start == b.start && a.end < b.end)
	})
}

@(private)
_apply_doc_edits :: proc(e: ^editor.Editor, d: ^editor.Document, edits: []Text_Edit) -> bool {
	if len(edits) == 0 do return false
	last_line := layout.last_line(d.text)
	raw := make([dynamic]Byte_Edit, 0, len(edits), context.temp_allocator)
	for ed in edits {
		st, en := _rope_range(d.text, last_line, ed.start_line, ed.start_col, ed.end_line, ed.end_col)
		append(&raw, Byte_Edit{st, en, ed.new_text})
	}
	_sort_byte_edits(raw[:])
	buf_edits := make([dynamic]buffer.Edit, 0, len(raw), context.temp_allocator)
	nodes := make([dynamic]^rope.Node, 0, len(raw), context.temp_allocator)
	defer for n in nodes do rope.release(&e.pool, n)
	prev_end := 0
	for r in raw {
		if r.start < prev_end do continue
		node := rope.from_bytes(&e.pool, transmute([]u8)r.text)
		append(&nodes, node)
		append(&buf_edits, buffer.Edit{r.start, r.end, node})
		prev_end = r.end
	}
	if len(buf_edits) == 0 do return false
	prev_cur := e.current
	if d != prev_cur do editor.show(e, d)
	editor.change_all(e, buf_edits[:], min(d.view.cursor, rope.length(d.text)))
	if d != prev_cur do editor.show(e, prev_cur)
	return true
}

@(private)
_apply_file_on_disk :: proc(path: string, edits: []Text_Edit) -> string {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return fmt.aprintf("Failed reading %s", filepath.base(path))
	starts := make([dynamic]int, context.temp_allocator)
	append(&starts, 0)
	for b, i in data do if b == '\n' do append(&starts, i + 1)
	byte_pos :: proc(data: []u8, starts: []int, line, col: int) -> int {
		l := clamp(line, 0, len(starts) - 1)
		end := starts[l + 1] - 1 if l + 1 < len(starts) else len(data)
		return min(starts[l] + max(col, 0), end)
	}
	raw := make([dynamic]Byte_Edit, 0, len(edits), context.temp_allocator)
	for ed in edits {
		st := byte_pos(data, starts[:], ed.start_line, ed.start_col)
		en := max(st, byte_pos(data, starts[:], ed.end_line, ed.end_col))
		append(&raw, Byte_Edit{st, en, ed.new_text})
	}
	_sort_byte_edits(raw[:])
	out := strings.builder_make(context.temp_allocator)
	pos := 0
	for r in raw {
		if r.start < pos do continue
		strings.write_bytes(&out, data[pos:r.start])
		strings.write_string(&out, r.text)
		pos = r.end
	}
	strings.write_bytes(&out, data[pos:])
	return disk.atomic_write(path, out.buf[:], "lsp")
}

@(private)
_parse_range :: proc(obj: json.Object) -> (l0, c0, l1, c1: int, ok: bool) {
	rng, ok_r := obj["range"].(json.Object)
	if !ok_r do return
	st, ok_s := rng["start"].(json.Object)
	en, ok_e := rng["end"].(json.Object)
	if !ok_s || !ok_e do return
	return _json_int(st["line"]), _json_int(st["character"]), _json_int(en["line"]), _json_int(en["character"]), true
}

@(private)
_parse_text_edits :: proc(arr: json.Array, allocator := context.allocator) -> [dynamic]Text_Edit {
	out := make([dynamic]Text_Edit, 0, len(arr), allocator)
	for item in arr {
		obj, ok := item.(json.Object)
		if !ok do continue
		l0, c0, l1, c1, ok_r := _parse_range(obj)
		new_text, ok_t := obj["newText"].(json.String)
		if !ok_r || !ok_t do continue
		append(&out, Text_Edit{l0, c0, l1, c1, strings.clone(new_text, allocator)})
	}
	return out
}

@(private)
_parse_workspace_edit :: proc(v: json.Value) -> [dynamic]File_Edits {
	out := make([dynamic]File_Edits)
	obj, ok := v.(json.Object)
	if !ok do return out
	if changes, ok_c := obj["changes"].(json.Object); ok_c {
		for uri, val in changes {
			arr, ok_a := val.(json.Array)
			if !ok_a do continue
			path := _uri_to_path(uri, context.allocator)
			if path == "" do continue
			append(&out, File_Edits{path = path, edits = _parse_text_edits(arr, context.allocator)})
		}
	}
	if doc_changes, ok_d := obj["documentChanges"].(json.Array); ok_d {
		for entry in doc_changes {
			d_obj, ok_o := entry.(json.Object)
			if !ok_o do continue
			td, ok_td := d_obj["textDocument"].(json.Object)
			arr, ok_a := d_obj["edits"].(json.Array)
			if !ok_td || !ok_a do continue
			uri, ok_u := td["uri"].(json.String)
			if !ok_u do continue
			path := _uri_to_path(uri, context.allocator)
			if path == "" do continue
			append(&out, File_Edits{path = path, edits = _parse_text_edits(arr, context.allocator)})
		}
	}
	return out
}

@(private)
_free_file_edits :: proc(files: ^[dynamic]File_Edits) {
	for &f in files {
		delete(f.path)
		for ed in f.edits do delete(ed.new_text)
		delete(f.edits)
	}
	delete(files^)
}

@(private)
_line_diags_json :: proc(c: ^Client, path: string, line: int, allocator := context.temp_allocator) -> string {
	diags, ok := c.diagnostics[path]
	if !ok || len(diags) == 0 do return ""
	b := strings.builder_make(allocator)
	n := 0
	for dg in diags {
		if dg.line != line do continue
		if n > 0 do strings.write_byte(&b, ',')
		fmt.sbprintf(
			&b,
			`{{"range":{{"start":{{"line":%d,"character":%d}},"end":{{"line":%d,"character":%d}}}},"severity":%d,"message":"%s"}}`,
			dg.line, dg.col, dg.end_line, dg.end_col, dg.severity, _escape_json(dg.message, context.temp_allocator),
		)
		n += 1
	}
	return strings.to_string(b)
}

@(private)
_handle_diagnostics :: proc(c: ^Client, params_val: json.Value) {
	params, ok := params_val.(json.Object)
	if !ok do return
	uri_s, ok_u := params["uri"].(json.String)
	if !ok_u do return
	path := _uri_to_path(uri_s, context.temp_allocator)
	if path == "" do return

	list, ok_l := params["diagnostics"].(json.Array)
	if !ok_l do return

	if path in c.diagnostics {
		old_key, old_val := delete_key(&c.diagnostics, path)
		delete(old_key)
		for d in old_val do delete(d.message)
		delete(old_val)
	}
	if len(list) > 0 {
		out := make([dynamic]Diagnostic, 0, len(list))
		for item in list {
			d_obj, ok_d := item.(json.Object)
			if !ok_d do continue
			l0, c0, l1, c1, ok_r := _parse_range(d_obj)
			if !ok_r do continue
			msg, _ := d_obj["message"].(json.String)
			sev := _json_int(d_obj["severity"])
			if sev == 0 do sev = 1
			append(&out, Diagnostic{l0, c0, l1, c1, sev, strings.clone(msg)})
		}
		c.diagnostics[strings.clone(path)] = out
	}

	for d in c.e.documents {
		if d.path == path do _apply_doc_diagnostics(c, d)
	}
}

@(private)
_apply_doc_diagnostics :: proc(c: ^Client, d: ^editor.Document) {
	diags, ok := c.diagnostics[d.path]
	if !ok || len(diags) == 0 {
		_clear_doc_diagnostics(d)
		return
	}
	last_line := layout.last_line(d.text)
	spans := make([dynamic]editor.Span, 0, len(diags), context.temp_allocator)
	notes := make([dynamic]editor.Line_Note, 0, len(diags), context.temp_allocator)
	for dg in diags {
		style := c.e.theme.diag_error if dg.severity == 1 else c.e.theme.diag_warn
		if message := _first_line(dg.message); message != "" {
			note_style := style
			note_style.attrs += {.Italic}
			append(&notes, editor.Line_Note{clamp(dg.line, 0, last_line), message, note_style})
		}
		start, end := _rope_range(d.text, last_line, dg.line, dg.col, dg.end_line, dg.end_col)
		if end <= start do end = min(start + 1, rope.length(d.text))
		if start >= end do continue
		append(&spans, editor.Span{start, end, style})
	}
	_publish_notes(d, notes[:])
	slice.sort_by(spans[:], proc(a, b: editor.Span) -> bool { return a.start < b.start })
	clean := make([dynamic]editor.Span, 0, len(spans), context.temp_allocator)
	prev_end := 0
	for s in spans {
		st := max(s.start, prev_end)
		if st >= s.end do continue
		append(&clean, editor.Span{st, s.end, s.style})
		prev_end = s.end
	}
	editor.set_spans(d, DIAGNOSTICS_LAYER, d.version, clean[:])
}

// _publish_notes shows the first of notes on each line.
@(private)
_publish_notes :: proc(d: ^editor.Document, notes: []editor.Line_Note) {
	slice.stable_sort_by(notes, proc(a, b: editor.Line_Note) -> bool { return a.line < b.line })
	count := 0
	for note in notes {
		if count > 0 && notes[count - 1].line == note.line do continue
		notes[count] = {note.line, fmt.tprintf("● %s", note.text), note.style}
		count += 1
	}
	editor.set_notes(d, DIAGNOSTICS_LAYER, d.version, notes[:count])
}

@(private)
_clear_doc_diagnostics :: proc(d: ^editor.Document) {
	editor.clear_spans(d, DIAGNOSTICS_LAYER)
	editor.clear_notes(d, DIAGNOSTICS_LAYER)
}

// _first_line returns the first line of s that is not blank, trimmed.
@(private)
_first_line :: proc(s: string) -> string {
	line, _, _ := strings.partition(strings.trim_space(s), "\n")
	return strings.trim_space(line)
}

@(private)
_clear_diagnostics :: proc(c: ^Client) {
	for k, v in c.diagnostics {
		delete(k)
		for dg in v do delete(dg.message)
		delete(v)
	}
	clear(&c.diagnostics)
}

@(private)
_extract_location :: proc(v: json.Value) -> (path: string, line: int, ok: bool) {
	loc: json.Object
	switch x in v {
	case json.Object:
		loc = x
	case json.Array:
		if len(x) == 0 do return
		obj, is_o := x[0].(json.Object)
		if !is_o do return
		loc = obj
	case json.Null, json.Integer, json.Float, json.Boolean, json.String:
		return
	}
	uri_val, has_uri := loc["uri"]
	if !has_uri do uri_val, has_uri = loc["targetUri"]
	if !has_uri do return
	uri, is_s := uri_val.(json.String)
	if !is_s do return
	rng_val, has_rng := loc["range"]
	if !has_rng do rng_val, has_rng = loc["targetSelectionRange"]
	if !has_rng do return
	rng, is_r := rng_val.(json.Object)
	if !is_r do return
	st, is_st := rng["start"].(json.Object)
	if !is_st do return
	p := _uri_to_path(uri, context.temp_allocator)
	if p == "" do return
	return p, _json_int(st["line"]), true
}

@(private)
_extract_hover :: proc(v: json.Value) -> string {
	obj, ok := v.(json.Object)
	if !ok do return ""
	contents, has_c := obj["contents"]
	if !has_c do return ""
	switch c in contents {
	case json.String:
		return strings.trim_space(c)
	case json.Object:
		if val, ok_v := c["value"].(json.String); ok_v do return strings.trim_space(val)
	case json.Array:
		if len(c) > 0 {
			if s, ok_s := c[0].(json.String); ok_s do return strings.trim_space(s)
			if o, ok_o := c[0].(json.Object); ok_o {
				if val, ok_v := o["value"].(json.String); ok_v do return strings.trim_space(val)
			}
		}
	case json.Null, json.Integer, json.Float, json.Boolean:
	}
	return ""
}

@(private)
_json_int :: proc(v: json.Value) -> int {
	switch x in v {
	case json.Integer: return int(x)
	case json.Float:   return int(x)
	case json.Null, json.Boolean, json.String, json.Array, json.Object:
	}
	return 0
}

@(private)
_parse_content_length :: proc(header: string) -> int {
	for line in strings.split_lines(header, context.temp_allocator) {
		low := strings.to_lower(line, context.temp_allocator)
		if strings.has_prefix(low, "content-length:") {
			rest := strings.trim_space(line[len("content-length:"):])
			if n, ok := strconv.parse_int(rest, 10); ok do return n
		}
	}
	return -1
}

@(private)
_cursor_pos :: proc(d: ^editor.Document) -> (line, col: int) {
	line = rope.line_of(d.text, d.view.cursor)
	col = d.view.cursor - rope.line_start(d.text, line)
	return
}

@(private)
_doc_text :: proc(d: ^editor.Document, allocator := context.temp_allocator) -> string {
	n := rope.length(d.text)
	if n == 0 do return ""
	buf := make([]u8, n, allocator)
	return string(rope.read(d.text, 0, buf))
}

@(private)
_path_to_uri :: proc(path: string, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("file://%s", path, allocator = allocator)
}

@(private)
_uri_to_path :: proc(uri: string, allocator := context.temp_allocator) -> string {
	if !strings.has_prefix(uri, "file://") do return ""
	return strings.clone(uri[len("file://"):], allocator)
}

@(private)
_escape_json :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '"':  strings.write_string(&b, `\"`)
		case '\\': strings.write_string(&b, `\\`)
		case '\n': strings.write_string(&b, `\n`)
		case '\r': strings.write_string(&b, `\r`)
		case '\t': strings.write_string(&b, `\t`)
		case:
			if s[i] < 0x20 {
				fmt.sbprintf(&b, "\\u%04x", s[i])
			} else {
				strings.write_byte(&b, s[i])
			}
		}
	}
	return strings.to_string(b)
}

@(private)
_split_args :: proc(s: string, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	rest := strings.trim_space(s)
	for len(rest) > 0 {
		i := 0
		for i < len(rest) && rest[i] != ' ' && rest[i] != '\t' do i += 1
		append(&out, rest[:i])
		rest = strings.trim_space(rest[i:])
	}
	return out[:]
}

@(private)
_is_word_byte :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_'
}

@(private)
LANG_INFO := [?]struct{ext, lang, server: string}{
	{".odin", "odin", "ols"},
	{".rs", "rust", "rust-analyzer"},
	{".go", "go", "gopls"},
	{".py", "python", "pyright-langserver --stdio"},
	{".c", "c", "clangd"},
	{".h", "c", "clangd"},
	{".cpp", "cpp", "clangd"},
	{".hpp", "cpp", "clangd"},
	{".ts", "typescript", "typescript-language-server --stdio"},
	{".tsx", "typescript", "typescript-language-server --stdio"},
	{".js", "javascript", "typescript-language-server --stdio"},
	{".jsx", "javascript", "typescript-language-server --stdio"},
}

@(private)
_server_for :: proc(c: ^Client, path: string) -> string {
	ext := filepath.ext(path)
	if cmd, ok := c.servers[ext]; ok do return cmd
	for entry in LANG_INFO do if entry.ext == ext do return entry.server
	return ""
}

@(private)
_language_id :: proc(path: string) -> string {
	ext := filepath.ext(path)
	for entry in LANG_INFO do if entry.ext == ext do return entry.lang
	return "plaintext"
}
