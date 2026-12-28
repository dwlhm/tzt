package lsp

// What a server can do, and what it is told tzt can.

import "core:encoding/json"
import "core:strings"
import "tzt:editor"

// Kind is what a server can be asked.
@(private)
Kind :: enum {
	Initialize,
	Definition,
	References,
	Document_Symbols,
	Workspace_Symbols,
	Hover,
	Format,
	Code_Action,
	Completion,
	Rename,
	Signature,
	Semantic_Tokens,
}

@(private)
KINDS := [Kind]struct {
	method, provider: string,
	what:             string, // for messages
} {
	.Initialize        = {"initialize", "", "starting"},
	.Definition        = {"textDocument/definition", "definitionProvider", "definitions"},
	.References        = {"textDocument/references", "referencesProvider", "references"},
	.Document_Symbols  = {"textDocument/documentSymbol", "documentSymbolProvider", "symbols of a file"},
	.Workspace_Symbols = {"workspace/symbol", "workspaceSymbolProvider", "symbols of a project"},
	.Hover             = {"textDocument/hover", "hoverProvider", "hover"},
	.Format            = {"textDocument/formatting", "documentFormattingProvider", "formatting"},
	.Code_Action       = {"textDocument/codeAction", "codeActionProvider", "code actions"},
	.Completion        = {"textDocument/completion", "completionProvider", "completion"},
	.Rename            = {"textDocument/rename", "renameProvider", "rename"},
	.Signature         = {"textDocument/signatureHelp", "signatureHelpProvider", "signature help"},
	.Semantic_Tokens   = {"textDocument/semanticTokens/full", "semanticTokensProvider", "semantic tokens"},
}

// Sync is what a server wants to hear about documents.
@(private)
Sync :: struct {
	open, change, save: bool,
}

// SNIPPET_SUPPORT stands for true where something can type snippets, and else
// for false: see _initialize_params.
@(private)
SNIPPET_SUPPORT :: "<snippets>"

@(private)
CLIENT_CAPABILITIES :: `{"general":{"positionEncodings":["utf-16","utf-8"]},` +
	`"workspace":{"workspaceFolders":true,"configuration":true,"symbol":{},"workspaceEdit":{"documentChanges":true}},` +
	`"textDocument":{"synchronization":{"didSave":true},"publishDiagnostics":{"versionSupport":true},` +
	`"definition":{"linkSupport":true},"references":{},"documentSymbol":{"hierarchicalDocumentSymbolSupport":true},` +
	`"hover":{},"formatting":{},"completion":{"completionItem":{"snippetSupport":` + SNIPPET_SUPPORT + `}},"rename":{},` +
	`"codeAction":{"codeActionLiteralSupport":{"codeActionKind":{"valueSet":["quickfix","refactor","source"]}}},` +
	`"signatureHelp":{"signatureInformation":{"parameterInformation":{"labelOffsetSupport":true},"activeParameterSupport":true},"contextSupport":true},` +
	`"semanticTokens":{"requests":{"full":true},"tokenTypes":["keyword","type","function","method","string","number","comment","struct","enum","interface","class","typeParameter","namespace","macro"],"tokenModifiers":[],"formats":["relative"]}}}`

// _initialized takes the answer to initialize and opens the files that waited.
@(private)
_initialized :: proc(s: ^Server, result: json.Value) {
	answer, _ := result.(json.Object)
	capabilities, _ := answer["capabilities"].(json.Object)
	name, _ := capabilities["positionEncoding"].(json.String)
	known: bool
	if s.encoding, known = _encoding_named(name); !known {
		_give_up(s, "it counts columns in a way tzt did not offer")
		return
	}
	s.sync = _read_sync(capabilities["textDocumentSync"])
	for entry, kind in KINDS do if entry.provider != "" do _read_provider(s, kind, capabilities[entry.provider])
	s.state = .Ready
	_notify(s, "initialized", "{}")
	for _, f in s.client.files do if f.server == s do _open_file(f)
}

@(private)
_read_sync :: proc(v: json.Value) -> Sync {
	switch x in v {
	case json.Object:
		save, _ := _offers(x["save"])
		open, _ := x["openClose"].(json.Boolean)
		return {open, _json_int(x["change"]) > 0, save}
	case json.Integer, json.Float:
		wanted := _json_int(v) > 0
		return {wanted, wanted, wanted}
	case json.Null, json.Boolean, json.String, json.Array:
	}
	return {true, true, true} // it did not say, and most that forget to do want it
}

// _offers tells whether a provider is there, and returns its options if any.
@(private)
_offers :: proc(v: json.Value) -> (offered: bool, options: json.Object) {
	#partial switch x in v {
	case json.Boolean: return bool(x), nil
	case json.Object: return true, x
	}
	return
}

@(private)
_read_provider :: proc(s: ^Server, kind: Kind, provider: json.Value) {
	offered, options := _offers(provider)
	if !offered do return
	#partial switch kind {
	case .Completion:
		_read_strings(&s.completion_triggers, options["triggerCharacters"])
	case .Signature:
		_read_strings(&s.signature_triggers, options["triggerCharacters"])
	case .Semantic_Tokens:
		legend, _ := options["legend"].(json.Object)
		_read_strings(&s.token_types, legend["tokenTypes"])
		if whole, _ := _offers(options["full"]); !whole || len(s.token_types) == 0 do return
	}
	s.can += {kind}
}

@(private)
_read_strings :: proc(list: ^[dynamic]string, v: json.Value) {
	_clear_strings(list)
	items, _ := v.(json.Array)
	for item in items {
		text, _ := item.(json.String)
		append(list, strings.clone(text)) // also when it is none: places count
	}
}

// _register honours what a server says only after it has started: that it can
// do something, or cannot any more.
@(private)
_register :: proc(s: ^Server, v: json.Value, can: bool) {
	registrations, _ := v.(json.Array)
	for item in registrations {
		registration, _ := item.(json.Object)
		method, _ := registration["method"].(json.String)
		for entry, kind in KINDS {
			if entry.provider == "" || entry.method != method do continue
			s.can -= {kind}
			if !can do continue
			options := registration["registerOptions"]
			if _, given := options.(json.Object); !given do options = json.Boolean(true)
			_read_provider(s, kind, options)
		}
	}
}

// _asked_about returns the file in focus and the server that can be asked for
// kind about it. When there is none it says why, unless quiet.
@(private)
_asked_about :: proc(c: ^Client, kind: Kind, quiet := false) -> (s: ^Server, f: ^File) {
	f = c.files[c.e.current]
	if f != nil do s = f.server
	why := ""
	switch {
	case c.e.current.path == "":
		why = "Buffer has no file path"
	case f != nil && f.root == "":
		why = "LSP is still looking for the server of this file"
	case !_can_answer(c, s, kind, quiet):
		return nil, nil
	case !_known(f):
		why = "This file is too big for the LSP server"
	case:
		c.recent = s
		return s, f
	}
	if !quiet do editor.fail(c.e, "%s", why)
	return nil, nil
}

@(private)
_can_answer :: proc(c: ^Client, s: ^Server, kind: Kind, quiet: bool) -> bool {
	switch {
	case s != nil && s.state == .Ready && kind in s.can:
		return true
	case quiet:
	case !_alive(s):
		editor.fail(c.e, "LSP is not ready (run :lsp)")
	case s.state == .Starting:
		editor.fail(c.e, "LSP server %s is still starting", _name(s))
	case:
		editor.fail(c.e, "LSP server %s does not support %s", _name(s), KINDS[kind].what)
	}
	return false
}
