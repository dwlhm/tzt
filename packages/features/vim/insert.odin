package vim

// Insert mode: what a key does to the text at the cursor.

import "core:strings"
import "core:unicode/utf8"
import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

// Typing replaces the bytes [start, end) with text, and leaves the cursor
// where cursor says, counted from start.
@(private)
Typing :: struct {
	start, end: int,
	text:       string,
	cursor:     int,
}

@(private)
INDENT_MAX :: 256

@(private)
_indent :: proc(t: ^Text, line, text_from: int) -> string {
	start := layout.text_start(t.flow, line)
	bytes := make([]u8, clamp(text_from - start, 0, INDENT_MAX), context.temp_allocator)
	return string(rope.read(t.flow.text, start, bytes))
}

// _line_break is a new line at at with the same indentation, and one unit
// more after a block opener ({, (, [, :).
@(private)
_line_break :: proc(e: ^editor.Editor, t: ^Text, at, indent_to: int) -> string {
	line := line_of(t, at)
	indent := _indent(t, line, min(indent_to, at))
	extra := ""
	line_start := layout.text_start(t.flow, line)
	if at > line_start {
		b := Bytes{text = t.flow.text}
		p := at - 1
		for p > line_start && (byte_at(&b, p) == ' ' || byte_at(&b, p) == '\t') do p -= 1
		last_ch := byte_at(&b, p)
		if last_ch == '{' || last_ch == '(' || last_ch == '[' || last_ch == ':' {
			extra = _indent_unit(e, t, line)
		}
	}
	return strings.concatenate({"\n", indent, extra}, context.temp_allocator)
}

// _typed puts text in place of [start, end) with the cursor after it. At the
// very end of the document a line break is added behind it: an empty last line
// only exists with its break.
@(private)
_typed :: proc(t: ^Text, start, end: int, text: string) -> Typing {
	typing := Typing{start, end, text, len(text)}
	if end == rope.length(t.flow.text) && strings.contains_rune(text, '\n') {
		typing.text = strings.concatenate({text, "\n"}, context.temp_allocator)
	}
	return typing
}

// _apply_typing makes one change of typings, which are in order. main is the
// one of the cursor. It returns false when the change was refused.
@(private)
_apply_typing :: proc(e: ^editor.Editor, typings: []Typing, main := 0) -> (ok: bool) {
	edits := make([dynamic]buffer.Edit, 0, len(typings), context.temp_allocator)
	cursor, grown := 0, 0
	for typing, i in typings {
		if i == main do cursor = typing.start + grown + typing.cursor
		if typing.text == "" && typing.start == typing.end do continue // only the cursor moves
		node := rope.from_bytes(&e.pool, transmute([]u8)typing.text) if typing.text != "" else nil
		append(&edits, buffer.Edit{typing.start, typing.end, node})
		grown += len(typing.text) - (typing.end - typing.start)
	}
	if len(edits) == 0 {
		editor.move(e.current, cursor)
		return true
	}
	ok = editor.change_all(e, edits[:], cursor)
	for edit in edits do rope.release(&e.pool, edit.text)
	return
}

// _typing works out what act or key does at at. It is not ok when that is
// nothing. act None: key is a character or a paste.
@(private)
_typing :: proc(e: ^editor.Editor, t: ^Text, at: int, act: Act, key: keys.Key, pair := Pair.None) -> (typing: Typing, ok: bool) {
	if typing, ok = _pair_typing(e, t, at, pair, key); ok do return
	text := t.flow.text
	line := line_of(t, at)
	first := layout.text_start(t.flow, line)
	erased := at
	#partial switch act {
	case .New_Line:
		return _typed(t, at, at, _line_break(e, t, at, first_nonblank(t, line))), true
	case .Indent:
		return _typed(t, at, at, _indent_unit(e, t, line)), true
	case .Erase_After:
		end := at
		if at < line_end(t, line) do end = after(t, at)
		else if line < layout.last_line(text) do end = layout.text_start(t.flow, line + 1)
		return {start = at, end = end}, end > at
	case .Erase:
		erased = glyph.prev(text, at)
	case .Erase_Word:
		back, _ := word_back(t, at, false)
		erased = max(back, first)
	case .Erase_Line:
		erased = first
	case:
		return _character(e, t, at, first, key)
	}
	if at <= first {
		if line == 0 do return
		erased = rope.line_end(text, line - 1) // join with the line above
	}
	return {start = erased, end = at}, true
}

@(private)
_character :: proc(e: ^editor.Editor, t: ^Text, at, first: int, key: keys.Key) -> (typing: Typing, ok: bool) {
	if key.name == .Paste {
		// Terminals send line breaks inside a paste as carriage returns.
		text, _ := strings.replace_all(key.text, "\r\n", "\n", context.temp_allocator)
		text, _ = strings.replace_all(text, "\r", "\n", context.temp_allocator)
		return _typed(t, at, at, text), text != ""
	}
	start := at
	if key.char == '}' && at > first && first_nonblank(t, line_of(t, at)) >= at {
		// It closes a block: one step less.
		unit := _indent_unit(e, t, line_of(t, at))
		b := Bytes{text = t.flow.text}
		if byte_at(&b, at - 1) == '\t' {
			start -= 1
		} else {
			for at - start < len(unit) && start > first && byte_at(&b, start - 1) == ' ' do start -= 1
		}
	}
	bytes, size := utf8.encode_rune(key.char)
	return _typed(t, start, at, strings.clone(string(bytes[:size]), context.temp_allocator)), true
}

// The commands of the feature that completes.
@(private)
COMPLETE :: "lsp-complete"
@(private)
COMPLETE_BACK :: "lsp-complete-prev"

// _offer_completion asks for completions if that happens while typing.
@(private)
_offer_completion :: proc(e: ^editor.Editor) {
	if e.options.auto_complete == .Auto && "lsp-complete-auto" in e.commands do editor.run(e, "lsp-complete-auto")
}

@(private)
_insert_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	d := e.current
	defer if d.view.cursor < v.block_insert.at do v.block_insert = {} // text before it was erased
	t := text_of(e)
	typed := v.typed == 0 && key.name == .Char && key.mods == {}
	binding: ^editor.Key_Binding
	if !typed && key.name != .Paste {
		more: bool
		if binding, more = _resolve(e, v, key); more do return
	}
	bound := binding != nil && binding.kind == .Command
	if len(v.many.others) > 0 {
		if binding == nil && !typed && key.name != .Paste do return
		_many_insert_key(e, v, &t, Act(binding.id) if binding != nil else .None, key, bound)
		return
	}
	act := Act(binding.id) if binding != nil && !bound else .None
	if v.done.what != .None { // only a key pressed again has done anything yet
		_do_again(e, v)
		return
	}
	defer _snippet_follow(e, v)
	if v.snippet.active {
		if _snippet_key(e, v, key, act, typed) do return
		t = text_of(e)
	}
	if e.popup.active {
		#partial switch key.name {
		case .Down:
			v.done.what = .Nothing // unless type-over says more
			editor.run(e, COMPLETE)
			return
		case .Up:
			v.done.what = .Nothing
			editor.run(e, COMPLETE_BACK)
			return
		case .Tab:
			v.done.what = .Nothing
			if "lsp-complete-accept" in e.commands do editor.run(e, "lsp-complete-accept")
			else do editor.popup_close(e)
			return
		case .Enter:
			if !e.popup.preview || e.popup.navigated {
				v.done.what = .Nothing
				if "lsp-complete-accept" in e.commands do editor.run(e, "lsp-complete-accept")
				else do editor.popup_close(e)
				return
			}
			editor.popup_close(e)
		}
		if !bound do editor.popup_close(e) // a command may be about it
	}
	if bound {
		if binding.command == COMPLETE || binding.command == COMPLETE_BACK do v.done.what = .Nothing
		_run_bound(e, v, binding^)
		return
	}
	#partial switch act {
	case .None, .New_Line, .Indent, .Erase, .Erase_After, .Erase_Word, .Erase_Line:
		if act == .None && !typed && key.name != .Paste do return
		if act == .Indent && _expand_word(e) do return
		offers := act == .Erase || typed && key.char != '}'
		if !offers do _cancel_completion(e)
		if act == .New_Line do if line := line_of(&t, d.view.cursor); _fold_end(e, &t, line) > line {
			editor.reveal_line(e, line + 1) // the new line would come in between
		}
		// The lines of a block get what the first one gets: no pairs there.
		if !_is_replaying(v) && !v.block_insert.active do v.pair = _pair(e, &t, d.view.cursor, act, key)
		if typing, ok := _typing(e, &t, d.view.cursor, act, key, v.pair); ok do _snippet_type(e, v, typing)
		if offers do _offer_completion(e)
	case:
		_cancel_completion(e)
		// A move ends the undo step, like leaving insert mode does.
		buffer.group_end(&d.buffer)
		buffer.group_begin(&d.buffer)
		v.block_insert = {}
		if m, ok, _ := _motion(e, v, &t, act); ok {
			editor.move(d, m.at)
			if m.keeps_column do d.view.wanted_column, d.view.column_known = m.wanted_column, true
		}
	}
}
