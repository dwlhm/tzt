package lsp

// Telling servers what is in the buffers. They work on that text, not on what
// is on disk.

import "core:fmt"
import "core:strings"
import "tzt:editor"
import "tzt:rope"

// MAX_SYNC_BYTES is the size up to which text is sent to servers: they get all
// of it after every change.
@(private)
MAX_SYNC_BYTES :: 1 * 1024 * 1024

// File is a document that has a server, or could have one.
File :: struct {
	document:     ^editor.Document,
	path:         string, // the one the server knows
	root:         string, // "" until it is found
	stray:        bool, // it belongs to no project and is outside the working directory
	server:       ^Server, // nil: none
	open:         bool, // the server has its text
	version:      int, // of the text it has; it only grows
	sent:         u64, // the same, as version of the document
	tokens_asked: bool,
}

// _known tells whether the server can say something about f.
@(private)
_known :: proc(f: ^File) -> bool {
	return f.open || !f.server.sync.open && _fits(f)
}

@(private)
_fits :: proc(f: ^File) -> bool {
	return rope.length(f.document.text) <= MAX_SYNC_BYTES
}

@(private)
_open_file :: proc(f: ^File) {
	s := f.server
	if f.open || !_fits(f) do return
	if s.sync.open {
		f.open = true
		_put_text(f, opens = true)
	}
	_apply_diagnostics(f)
	_request_semantic_tokens(f)
}

// _send_text gives the server the text of f if it has another one.
@(private)
_send_text :: proc(f: ^File) {
	s := f.server
	if s == nil || s.state != .Ready do return
	switch {
	case !f.open:
		_open_file(f) // it may have been too big before
	case !_fits(f):
		_close_file(f)
	case f.sent != f.document.version:
		if s.sync.change do _put_text(f, opens = false)
		_request_semantic_tokens(f)
	}
}

@(private)
_put_text :: proc(f: ^File, opens: bool) {
	s := f.server
	if !opens || editor.modified(f.document) do s.told += 1 // else it is what it had from the disk
	f.version += 1
	f.sent = f.document.version
	text := rope.retain(f.document.text)
	// Rapid typing replaces a text that still waits, so it stays one message.
	if !opens do #reverse for &message in s.queue {
		if message.path != f.path do continue
		if message.opens do break
		rope.release(&s.client.e.pool, message.text)
		message.text, message.version = text, f.version
		return
	}
	_enqueue(s, {opens = opens, path = strings.clone(f.path), version = f.version, text = text})
}

@(private)
_close_file :: proc(f: ^File) {
	if !f.open do return
	f.open, f.tokens_asked = false, false
	f.server.told += 1
	_withdraw(f.server, f.document)
	_notify_about(f, "textDocument/didClose")
}

@(private)
_notify_about :: proc(f: ^File, method: string) {
	_notify(f.server, method, fmt.tprintf(`{{"textDocument":{{"uri":"%s"}}}}`, _path_to_uri(f.path)))
}

// _forget_file is for a document that closes or gets another name.
@(private)
_forget_file :: proc(c: ^Client, f: ^File) {
	if f.server != nil do _withdraw(f.server, f.document)
	_close_file(f)
	_clear_diagnostics(f.document)
	editor.clear_spans(f.document, SEMANTIC_LAYER)
	delete_key(&c.files, f.document)
	_free_file(f)
}

@(private)
_free_file :: proc(f: ^File) {
	delete(f.path)
	delete(f.root)
	free(f)
}
