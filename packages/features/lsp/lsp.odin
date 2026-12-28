package lsp

// Language servers: other programs that know what the text means, asked over
// JSON-RPC on their input and output. Opt-in, by :lsp or `set lsp-auto on`, so
// that nothing of this costs anything while it is off.
//
//   lsp.odin          commands, keys and hooks
//   home.odin         which server a file belongs to
//   server.odin       the life of one server
//   wire.odin         messages to and from it
//   capabilities.odin what it can do
//   documents.odin    telling it what is in the buffers
//   changes.odin      what it wants changed in several files
//   the rest          one file for each thing it is asked

import "core:path/filepath"
import "core:strings"
import "tzt:editor"
import "tzt:jobs"

Client :: struct {
	e:              ^editor.Editor,
	auto_start:     bool,
	format_on_save: bool,
	skip_next_save: bool,
	commands:       map[string]string, // extension -> command line, where the person chose one
	servers:        [dynamic]^Server, // all that were ever started; they stay valid
	files:          map[^editor.Document]^File,
	recent:         ^Server, // the last one asked, for questions that belong to no file
	cwd:            string, // the working directory, as last seen
	works:          [dynamic]^Work,
	landing:        Landing,
	renaming:       New_Name,
	completion:     Completion,
	snippets:       map[string][dynamic]User_Snippet, // by extension, without the dot
	signature:      Signature,
}

// Work is a job that comes back to the client, which may be gone by then.
@(private)
Work :: struct {
	client: ^Client,
}

@(private)
_start_work :: proc(c: ^Client, work: ^Work, data: rawptr, run, done: proc(data: rawptr)) {
	work.client = c
	append(&c.works, work)
	jobs.start(&c.e.jobs, data, run, done)
}

// _end_work returns nil when the client is gone.
@(private)
_end_work :: proc(work: ^Work) -> ^Client {
	c := work.client
	if c == nil do return nil
	for other, i in c.works do if other == work {
		unordered_remove(&c.works, i)
		break
	}
	return c
}

add :: proc(e: ^editor.Editor) -> ^Client {
	c := new_clone(Client{e = e})
	editor.add_commands(e, c, COMMANDS)
	editor.add_keys(e, editor.COMMAND_MODES[:], KEYS)
	editor.add_key(e, editor.NORMAL, "K", "lsp-hover", "", "what the name under the cursor is")
	editor.add_key(e, editor.INSERT, "<C-n>", "lsp-complete", "", "complete, or the next choice")
	editor.add_key(e, editor.INSERT, "<C-Space>", "lsp-complete", "", "complete, or the next choice")
	editor.add_key(e, editor.INSERT, "<C-p>", "lsp-complete-prev", "", "the choice before")
	editor.add_hook(e, {
		on_open   = _on_open,
		on_change = _on_change,
		on_save   = _on_save,
		on_close  = _on_close,
		on_settle = _on_settle,
		data      = c,
	})
	return c
}

@(private)
COMMANDS :: editor.Commands {
	{"lsp lsp-start: start the language server of this file, or the one given", _cmd_start},
	{"lsp-stop: stop the language server of this file; with ! all of them", _cmd_stop},
	{"lsp-def: go to the definition of the name under the cursor", _cmd_definition},
	{"lsp-refs: list where the name under the cursor is used", _cmd_references},
	{"symbols: list the symbols of this file, or those of the project that match a word", _cmd_symbols},
	{"lsp-hover: show what the name under the cursor is", _cmd_hover},
	{"lsp-diag: list the errors and warnings of all files", _cmd_diagnostics},
	{"lsp-diag-next: go to the next error or warning", _cmd_next_diagnostic},
	{"lsp-diag-prev: go to the error or warning before", _cmd_previous_diagnostic},
	{"fmt lsp-fmt: format this file with its language server", _cmd_format},
	{"lsp-fix: offer code actions for the cursor", _cmd_code_action},
	{"lsp-rename: rename the symbol under the cursor everywhere", _cmd_rename},
	{"lsp-complete: complete the word before the cursor, or take the next choice", _cmd_complete},
	{"lsp-complete-prev: take the completion before", _cmd_complete_prev},
	{"lsp-complete-auto: offer completions once typing pauses", _cmd_complete_auto},
	{"lsp-complete-accept: take the completion chosen", _cmd_complete_accept},
	{"lsp-complete-cancel: stop offering completions", _cmd_complete_cancel},
	{"snippet-expand: put in the snippet that the word before the cursor names", _cmd_snippet_expand},
	{"lsp-config: use a language server for an extension: .ext command", _cmd_config},
	{"lsp-auto: start language servers when files are opened: on or off", _cmd_auto},
	{"lsp-format-on-save: format files when they are saved: on or off", _cmd_format_on_save},
}

@(private)
KEYS :: editor.Keys {
	{"gd", "lsp-def", "", "go to the definition", true},
	{"ga", "lsp-fix", "", "code actions", false},
	{"gr", "lsp-refs", "", "list the references", true},
	{"]d", "lsp-diag-next", editor.COUNT, "next error or warning", true},
	{"[d", "lsp-diag-prev", editor.COUNT, "error or warning before", true},
}

remove :: proc(c: ^Client) {
	if c == nil do return
	for work in c.works do work.client = nil
	delete(c.works)
	for s in c.servers {
		_stop(s)
		_free_server(s)
	}
	delete(c.servers)
	for _, f in c.files do _free_file(f)
	delete(c.files)
	for extension, command in c.commands {
		delete(extension)
		delete(command)
	}
	delete(c.commands)
	editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
	_close_signature(c)
	_clear_completion(c)
	delete(c.completion.items)
	_forget_snippets(c)
	delete(c.landing.path)
	_free_name(&c.renaming)
	delete(c.cwd)
	free(c)
}

@(private)
_cmd_start :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	c := (^Client)(data)
	d := e.current
	if !_is_file(d) {
		editor.fail(e, "Open a file first: its name tells which LSP server and where")
		return
	}
	if f := c.files[d]; f != nil && _alive(f.server) {
		editor.fail(e, "LSP is already running (:lsp-stop first)")
		return
	}
	if command := strings.trim_space(arguments); command != "" do _set_command(c, filepath.ext(d.path), command)
	if _command_for(c, d.path) == "" {
		editor.fail(e, "No default LSP server for this file (:lsp <command>)")
		return
	}
	_attach(c, d, .Always)
}

@(private)
_cmd_stop :: proc(e: ^editor.Editor, data: rawptr, _: string, force: bool) {
	c := (^Client)(data)
	f := c.files[e.current]
	all := force || f == nil || f.server == nil
	stopped := 0
	for s in c.servers {
		if !_alive(s) || !all && s != f.server do continue
		_stop(s)
		stopped += 1
	}
	switch stopped {
	case 0: editor.say(e, "LSP is not running")
	case 1: editor.say(e, "LSP stopped")
	case: editor.say(e, "LSP stopped (%d servers)", stopped)
	}
}

@(private)
_cmd_config :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	extension, _, command := strings.partition(strings.trim_space(arguments), " ")
	command = strings.trim_space(command)
	if extension != "" && command != "" do _set_command((^Client)(data), extension, command)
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
_on_open :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	_land(c, d)
	_want_snippets(c, d)
	_look_at(c, d)
}

// _look_at takes notice of d: it is new, has new text or another name.
@(private)
_look_at :: proc(c: ^Client, d: ^editor.Document) {
	f := c.files[d]
	if f != nil && (f.path != d.path || !_is_file(d)) {
		_forget_file(c, f)
		f = nil
	}
	if f != nil && _alive(f.server) {
		_send_text(f)
		return
	}
	if c.auto_start {
		_attach(c, d, .Unless_Tried)
	} else if len(c.servers) > 0 {
		_attach(c, d, .No)
	}
}

@(private)
_on_change :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	_completion_changed(c, d)
	if f := c.files[d]; f != nil do _send_text(f)
}

@(private)
_on_save :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	_snippets_saved(c, d)
	_want_snippets(c, d) // it may have a new name
	f := c.files[d]
	if d.source.save == _save_plan do _reload_changed(c.e, (^Plan)(d.source_state))
	if f == nil || f.path != d.path {
		_look_at(c, d)
	} else if f.open {
		if f.server.sync.save do _notify_about(f, "textDocument/didSave")
		if c.format_on_save && !c.skip_next_save && d == c.e.current do _request_format(c, true)
	}
	c.skip_next_save = false
}

@(private)
_on_close :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	c := (^Client)(data)
	if c.completion.doc == d do _clear_completion(c)
	if c.signature.document == d do _close_signature(c)
	for s in c.servers do _withdraw(s, d) // a list can ask too
	if f := c.files[d]; f != nil do _forget_file(c, f)
}
