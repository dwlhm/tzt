package lsp

// Colours from what the server knows about each word.

import "core:encoding/json"
import "core:fmt"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

@(private)
SEMANTIC_LAYER :: "lsp-semantic"

// _request_semantic_tokens asks for the colours of f. One question at a time:
// when the text changed meanwhile, the answer makes it ask again.
@(private)
_request_semantic_tokens :: proc(f: ^File) {
	s, d := f.server, f.document
	if .Semantic_Tokens not_in s.can || f.tokens_asked || !_known(f) do return
	f.tokens_asked = true
	params := fmt.tprintf(`{{"textDocument":{{"uri":"%s"}}}}`, _path_to_uri(f.path))
	_ask(s, {kind = .Semantic_Tokens, document = d, id = d.id, version = d.version, auto = true}, params)
}

@(private)
_semantic_style :: proc(theme: editor.Theme, kind: string) -> (editor.Style, bool) {
	switch kind {
	case "keyword", "modifier":
		return theme.keyword, true
	case "type", "struct", "enum", "interface", "class", "typeParameter", "namespace":
		return theme.type_name, true
	case "function", "method", "macro":
		return theme.function, true
	case "string":
		return theme.string_lit, true
	case "number":
		return theme.number, true
	case "comment":
		return theme.comment, true
	}
	return {}, false
}

@(private)
_handle_semantic_tokens :: proc(s: ^Server, asked: Pending, result: json.Value) {
	f := s.client.files[asked.document]
	if f == nil do return
	f.tokens_asked = false
	if f.document.version != asked.version {
		_request_semantic_tokens(f)
		return
	}
	obj, _ := result.(json.Object)
	if data, ok := obj["data"].(json.Array); ok do _show_semantic_tokens(s, f.document, data)
}

// _show_semantic_tokens reads groups of five numbers: how many lines and
// columns after the one before it a token starts, its length, its type, and
// modifiers, which are not shown.
@(private)
_show_semantic_tokens :: proc(s: ^Server, d: ^editor.Document, data: json.Array) {
	spans := make([dynamic]editor.Span, 0, len(data) / 5, context.temp_allocator)
	last_line := layout.last_line(d.text)
	line, column := 0, 0
	// Where the walk along the line has come to.
	at, at_column, line_end := 0, 0, rope.line_end(d.text, 0)
	for i := 0; i + 4 < len(data); i += 5 {
		down, right := _json_int(data[i]), _json_int(data[i + 1])
		size, type := _json_int(data[i + 2]), _json_int(data[i + 3])
		if down < 0 || right < 0 do return // it makes no sense from here on
		if down > 0 {
			line += down
			column = 0
			if line > last_line do break
			at, at_column, line_end = rope.line_start(d.text, line), 0, rope.line_end(d.text, line)
		}
		column += right
		if column < at_column || size <= 0 || type < 0 || type >= len(s.token_types) do continue
		style, styled := _semantic_style(s.client.e.theme, s.token_types[type])
		if !styled do continue
		start, used := _walk(d.text, at, line_end, column - at_column, s.encoding)
		if at_column + used < column do continue // it is past the end of the line
		end, length := _walk(d.text, start, line_end, size, s.encoding)
		if end > start do append(&spans, editor.Span{start, end, style})
		at, at_column = end, column + length
	}
	editor.set_spans(d, SEMANTIC_LAYER, d.version, spans[:])
}
