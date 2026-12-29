package config

// Mode-scoped key remappings loaded from a small config file.

import "core:os"
import "core:strconv"
import "core:strings"
import "tzt:disk"
import "tzt:editor"
import "tzt:keys"

Mapping :: struct {
	mode:              string,
	from:              [dynamic]keys.Stroke,
	to:                [dynamic]keys.Stroke,
	from_text, to_text: string, // as in the file, for the list of keys
}

Config :: struct {
	inner:    editor.Keyboard,
	mappings: [dynamic]Mapping,
	pending:  [dynamic]keys.Key,
}

add :: proc(e: ^editor.Editor) -> ^Config {
	c := new(Config)
	c.inner = e.keyboard
	e.keyboard = {press = press, settle = settle, data = c}
	editor.add_command(e, "set", {run = _cmd_set, description = "show the options, or set one: set <option> <value>"})
	_load(c, e)
	return c
}

remove :: proc(c: ^Config) {
	for &m in c.mappings {
		delete(m.mode)
		delete(m.from)
		delete(m.to)
		delete(m.from_text)
		delete(m.to_text)
	}
	delete(c.mappings)
	_clear_pending(c)
	delete(c.pending)
	free(c)
}

@(private)
press :: proc(e: ^editor.Editor, data: rawptr, key: keys.Key) {
	c := (^Config)(data)
	if len(c.mappings) == 0 || e.mapped {
		_forward_press(e, c, key)
		return
	}
	stored := key
	stored.text = strings.clone(key.text)
	append(&c.pending, stored)
	if _resolve(e, c) do return

	// diverged: flush buffered keys, then process the new key fresh
	last := c.pending[len(c.pending) - 1]
	for i in 0 ..< len(c.pending) - 1 {
		_give(e, c, c.pending[i])
		delete(c.pending[i].text)
	}
	clear(&c.pending)
	append(&c.pending, last)
	if _resolve(e, c) do return
	_give(e, c, last)
	_clear_pending(c)
}

@(private)
_resolve :: proc(e: ^editor.Editor, c: ^Config) -> bool {
	exact, prefix := _match(c, e.mode, c.pending[:])
	if exact != nil {
		to := exact.to[:]
		_clear_pending(c)
		_emit(e, c, to)
		return true
	}
	return prefix
}

@(private)
settle :: proc(e: ^editor.Editor, data: rawptr) {
	c := (^Config)(data)
	if c.inner.settle != nil do c.inner.settle(e, c.inner.data)
}

@(private)
_forward_press :: proc(e: ^editor.Editor, c: ^Config, key: keys.Key) {
	if c.inner.press != nil do c.inner.press(e, c.inner.data, key)
}

@(private)
_emit :: proc(e: ^editor.Editor, c: ^Config, tokens: []keys.Stroke) {
	refusals := e.refusals
	for t in tokens {
		_give(e, c, {name = t.name, char = t.char, mods = t.mods})
		if e.refusals != refusals do return
	}
}

// _give passes on a key that is through with the maps, to what is there after
// the keys before it: they may have made the editor wait or ask.
@(private)
_give :: proc(e: ^editor.Editor, c: ^Config, key: keys.Key) {
	switch {
	case e.hold.active:
		editor.hold_mapped(e, key)
	case e.prompt.active || e.consent.active:
		editor.press(e, key)
	case:
		_forward_press(e, c, key)
	}
}

@(private)
_clear_pending :: proc(c: ^Config) {
	for k in c.pending do delete(k.text)
	clear(&c.pending)
}

@(private)
_match :: proc(c: ^Config, mode: string, pending: []keys.Key) -> (exact: ^Mapping, prefix: bool) {
	for &m in c.mappings {
		if m.mode != mode do continue
		n := len(m.from)
		if n < len(pending) do continue
		matched := true
		for i in 0 ..< len(pending) {
			if !_token_matches_key(m.from[i], pending[i]) {
				matched = false
				break
			}
		}
		if !matched do continue
		if n == len(pending) {
			exact = &m
		} else {
			prefix = true
		}
	}
	if prefix do exact = nil
	return
}

@(private)
_token_matches_key :: proc(t: keys.Stroke, k: keys.Key) -> bool {
	if t.name != k.name do return false
	if t.name == .Char {
		return t.char == k.char && t.mods == k.mods
	}
	return true
}

@(private)
_load :: proc(c: ^Config, e: ^editor.Editor) {
	path, ok := disk.config_path("TZT_CONFIG", "config")
	if !ok do return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	s := string(data)
	for len(s) > 0 {
		i := strings.index_byte(s, '\n')
		line := s if i < 0 else s[:i]
		if len(line) > 0 && line[len(line) - 1] == '\r' do line = line[:len(line) - 1]
		_parse_line(c, e, line)
		if i < 0 do break
		s = s[i + 1:]
	}
}

@(private)
_parse_line :: proc(c: ^Config, e: ^editor.Editor, raw: string) {
	line := strings.trim_space(raw)
	if line == "" || strings.has_prefix(line, "#") do return
	cmd, rest := _next_field(line)
	switch cmd {
	case "map":
		_parse_map(c, e, raw, rest)
	case "color":
		_parse_color(e, raw, rest)
	case "lsp":
		_forward_config(e, raw, rest, "lsp-config", require_dot = true)
	case "source":
		_forward_config(e, raw, rest, "source-config", require_dot = false)
	case "agent":
		_forward_config(e, raw, rest, "agent-config", require_dot = false)
	case "agent-directory", "agent-instructions":
		_forward_config(e, raw, rest, cmd, require_dot = false)
	case "mcp":
		editor.run(e, "agent-server", rest) // it says what is wrong, without the keys in it
	case "set":
		_parse_set(e, raw, rest)
	case:
		editor.fail(e, "Bad config line: %s", raw)
	}
}

@(private)
_forward_config :: proc(e: ^editor.Editor, raw, rest, target_cmd: string, require_dot: bool) {
	first, cmd_rest := _next_field(rest)
	cmdline := strings.trim_space(cmd_rest)
	bad_first := (len(first) < 2 || !strings.has_prefix(first, ".")) if require_dot else first == ""
	if bad_first || cmdline == "" {
		editor.fail(e, "Bad config line: %s", raw)
		return
	}
	editor.run(e, target_cmd, strings.trim_space(rest))
}

@(private)
_cmd_set :: proc(e: ^editor.Editor, _: rawptr, args: string, _: bool) {
	rest := strings.trim_space(args)
	if rest == "" {
		o := e.options
		ac := "auto"
		switch o.auto_complete {
		case .Auto:   ac = "auto"
		case .Manual: ac = "manual"
		case .Off:    ac = "off"
		}
		editor.say(
			e,
			"tab-width=%d expandtab=%s relative-number=%s wrap=%s auto-complete=%s auto-pair=%s emoji=%s decor=%s",
			o.tab_width,
			"on" if o.expand_tab else "off",
			"on" if o.relative_number else "off",
			"on" if o.wrap else "off",
			ac,
			"on" if o.auto_pair else "off",
			"on" if o.emoji else "off",
			"on" if o.decor else "off",
		)
		return
	}
	if !_apply_set_line(e, rest) do editor.fail(e, "Bad option: %s", rest)
}

@(private)
_parse_set :: proc(e: ^editor.Editor, raw, rest: string) {
	if !_apply_set_line(e, rest) do editor.fail(e, "Bad config line: %s", raw)
}

@(private)
_apply_set_line :: proc(e: ^editor.Editor, rest: string) -> bool {
	key, val_rest := _next_field(rest)
	val, extra := _next_field(val_rest)
	if strings.trim_space(extra) != "" do return false
	if key == "tab-width" {
		n, ok := strconv.parse_int(val, 10)
		if !ok || n < 1 || n > 16 do return false
		e.options.tab_width = n
		return true
	}
	if key == "auto-complete" {
		switch val {
		case "auto":
			e.options.auto_complete = .Auto
		case "manual":
			e.options.auto_complete = .Manual
			_cancel_completion(e)
		case "off":
			e.options.auto_complete = .Off
			_cancel_completion(e)
			if e.popup.active && e.popup.anchor == .Cursor do editor.popup_close(e)
		case:
			return false
		}
		return true
	}
	if val != "on" && val != "off" do return false
	on := val == "on"
	switch key {
	case "expandtab":
		e.options.expand_tab = on
	case "relative-number":
		e.options.relative_number = on
	case "wrap":
		e.options.wrap = on
	case "auto-pair":
		e.options.auto_pair = on
	case "emoji":
		e.options.emoji = on
	case "decor":
		e.options.decor = on
	case "lsp-auto":
		editor.run(e, "lsp-auto", val)
	case "format-on-save":
		editor.run(e, "lsp-format-on-save", val)
	case "session":
		editor.run(e, "session-auto", val)
	case:
		return false
	}
	return true
}

@(private)
_cancel_completion :: proc(e: ^editor.Editor) {
	if "lsp-complete-cancel" in e.commands do editor.run(e, "lsp-complete-cancel")
}

@(private)
_parse_map :: proc(c: ^Config, e: ^editor.Editor, raw, rest: string) {
	mode, rest1 := _next_field(rest)
	from_s, rest2 := _next_field(rest1)
	to_s, rest3 := _next_field(rest2)
	if mode == "" || from_s == "" || to_s == "" || strings.trim_space(rest3) != "" {
		editor.fail(e, "Bad config line: %s", raw)
		return
	}
	from, ok_from := _parse_tokens(from_s)
	to, ok_to := _parse_tokens(to_s)
	if !ok_from || !ok_to || len(from) == 0 || len(to) == 0 {
		delete(from)
		delete(to)
		editor.fail(e, "Bad config line: %s", raw)
		return
	}
	m := Mapping{strings.clone(mode), from, to, strings.clone(from_s), strings.clone(to_s)}
	append(&c.mappings, m)
	editor.add_user_key(e, m.mode, m.from_text, m.to_text)
}

@(private)
_parse_color :: proc(e: ^editor.Editor, raw, rest: string) {
	role, rest1 := _next_field(rest)
	fg_s, rest2 := _next_field(rest1)
	slot, ok_role := editor.theme_role(&e.theme, role)
	fg, ok_fg := _parse_color_index(fg_s)
	if !ok_role || !ok_fg {
		editor.fail(e, "Bad config line: %s", raw)
		return
	}
	style := editor.Style{fg = fg}
	cur := rest2
	tok, next := _next_field(cur)
	if tok != "" {
		if bg, ok_bg := _parse_color_index(tok); ok_bg {
			style.bg = bg
			cur = next
		} else if attr, ok_attr := _parse_attr(tok); ok_attr {
			style.attrs += {attr}
			cur = next
		} else {
			editor.fail(e, "Bad config line: %s", raw)
			return
		}
		for {
			t, after := _next_field(cur)
			if t == "" do break
			attr, ok_attr := _parse_attr(t)
			if !ok_attr {
				editor.fail(e, "Bad config line: %s", raw)
				return
			}
			style.attrs += {attr}
			cur = after
		}
	}
	slot^ = style
}

@(private)
_parse_color_index :: proc(s: string) -> (editor.Color, bool) {
	if s == "" do return 0, false
	if s == "-" do return 0, true
	n, ok := strconv.parse_int(s, 10)
	if !ok || n < 0 || n > 255 do return 0, false
	return editor.Color(n + 1), true
}

@(private)
_parse_attr :: proc(s: string) -> (editor.Attribute, bool) {
	switch s {
	case "bold":      return .Bold, true
	case "dim":       return .Dim, true
	case "italic":    return .Italic, true
	case "underline": return .Underline, true
	case "reverse":   return .Reverse, true
	}
	return .Bold, false
}

@(private)
_next_field :: proc(s: string) -> (field, rest: string) {
	t := strings.trim_left_space(s)
	if t == "" do return "", ""
	i := 0
	for i < len(t) && t[i] != ' ' && t[i] != '\t' do i += 1
	return t[:i], t[i:]
}

@(private)
_parse_tokens :: proc(s: string) -> (out: [dynamic]keys.Stroke, ok: bool) {
	for rest := s; rest != ""; {
		stroke, size, known := keys.read_stroke(rest)
		if !known {
			delete(out)
			return {}, false
		}
		append(&out, stroke)
		rest = rest[size:]
	}
	return out, true
}
