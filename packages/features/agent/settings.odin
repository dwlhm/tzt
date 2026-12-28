package agent

// How an agent is set up (its model, how long it thinks, its mode) and the
// commands it takes after a slash. All of it is the agent's: tzt shows what it
// was told last, passes on what the person chooses, and chooses nothing.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sync"
import "tzt:editor"
import "tzt:rope"
import "tzt:rpc"

// Setting is one thing that has a value out of several.
@(private)
Setting :: struct {
	id, name, category: string,
	value:              string, // the id of one of choices
	choices:            []Choice,
	method:             Set_Method,
}

@(private)
Choice :: struct {
	id, name, about: string,
}

// Set_Method is how a setting is changed. Older agents have a method for each
// of the two they know.
@(private)
Set_Method :: enum {
	Option,
	Mode,
	Model,
}

// The categories of the protocol that are shown in the status line.
@(private)
MODEL :: "model"
@(private)
THOUGHT :: "thought_level"
@(private)
MODE :: "mode"

// Chosen is a value the person chose, for the next session of the same
// conversation as well.
@(private)
Chosen :: struct {
	id, value: string,
}

// Order is a command that the agent takes at the start of a prompt.
@(private)
Order :: struct {
	name, about: string,
}

@(private)
_free_settings :: proc(settings: ^[dynamic]Setting) {
	for setting in settings {
		delete(setting.id)
		delete(setting.name)
		delete(setting.category)
		delete(setting.value)
		for choice in setting.choices {
			delete(choice.id)
			delete(choice.name)
			delete(choice.about)
		}
		delete(setting.choices)
	}
	clear(settings)
}

@(private)
_free_orders :: proc(orders: ^[dynamic]Order) {
	for order in orders {
		delete(order.name)
		delete(order.about)
	}
	clear(orders)
}

@(private)
_forget_settings :: proc(t: ^Talk) {
	_free_settings(&t.settings)
	delete(t.first_mode)
	t.first_mode = ""
	for _, chosen in t.asked_for do _free_chosen(chosen)
	clear(&t.asked_for)
	if t.area != nil do _free_orders(&t.area.orders)
	_show_settings(t)
}

// _read_line returns a text of the agent as one line in which all is visible.
@(private)
_read_line :: proc(object: json.Object, name: string) -> string {
	return _clone_visible(rpc.one_line(_text_of(object, name).? or_else ""))
}

// _learn_settings takes the settings from the answer that opened a session, or
// that a change got, or from what the agent says by itself. An agent that has
// options tells all of them every time.
@(private)
_learn_settings :: proc(t: ^Talk, from: json.Object) {
	if options, ok := from["configOptions"].(json.Array); ok {
		_free_settings(&t.settings)
		for entry in options {
			option, _ := entry.(json.Object)
			if type, typed := option["type"].(json.String); typed && type != "select" do continue
			choices := make([dynamic]Choice)
			_read_choices(&choices, option["options"], "value")
			_add_setting(t, .Option, option, "id", "currentValue", choices[:])
		}
	} else {
		if modes, has := from["modes"].(json.Object); has do _learn_older(t, .Mode, modes, "availableModes", "id", "currentModeId")
		if models, has := from["models"].(json.Object); has do _learn_older(t, .Model, models, "availableModels", "modelId", "currentModelId")
	}
	if t.first_mode == "" do if mode := _setting(t, MODE); mode != nil do t.first_mode = strings.clone(mode.value)
	_show_settings(t)
}

@(private)
_learn_older :: proc(t: ^Talk, method: Set_Method, from: json.Object, list, id, current: string) {
	choices := make([dynamic]Choice)
	_read_choices(&choices, from[list], id)
	_add_setting(t, method, from, "", current, choices[:])
}

// _add_setting owns choices from then on.
@(private)
_add_setting :: proc(t: ^Talk, method: Set_Method, from: json.Object, id, current: string, choices: []Choice) {
	setting := Setting{method = method, choices = choices}
	switch method {
	case .Option:
		setting.id = strings.clone(_text_of(from, id).? or_else "")
		setting.name, setting.category = _read_line(from, "name"), _read_line(from, "category")
	case .Mode:
		setting.id, setting.name, setting.category = strings.clone(MODE), strings.clone("Mode"), strings.clone(MODE)
	case .Model:
		setting.id, setting.name, setting.category = strings.clone(MODEL), strings.clone("Model"), strings.clone(MODEL)
	}
	setting.value = strings.clone(_text_of(from, current).? or_else "")
	append(&t.settings, setting)
}

// _read_choices also reads the choices in groups.
@(private)
_read_choices :: proc(choices: ^[dynamic]Choice, list: json.Value, id: string) {
	entries, _ := list.(json.Array)
	for entry in entries {
		object, _ := entry.(json.Object)
		if inner, grouped := object["options"]; grouped {
			_read_choices(choices, inner, id)
			continue
		}
		value := _text_of(object, id).? or_else ""
		if value == "" do continue
		choice := Choice{strings.clone(value), _read_line(object, "name"), _read_line(object, "description")}
		if choice.name == "" {
			delete(choice.name)
			choice.name = _clone_visible(rpc.one_line(value))
		}
		append(choices, choice)
	}
}

// _setting returns the first setting with this id or category, or nil.
@(private)
_setting :: proc(t: ^Talk, what: string) -> ^Setting {
	for &setting in t.settings do if setting.id == what do return &setting
	for &setting in t.settings do if setting.category == what do return &setting
	return nil
}

// _name_of returns how the value of a setting is shown.
@(private)
_name_of :: proc(setting: ^Setting) -> string {
	for choice in setting.choices do if choice.id == setting.value do return choice.name
	return _clone_visible(rpc.one_line(setting.value), context.temp_allocator)
}

// _now_is takes over a value that the agent has now.
@(private)
_now_is :: proc(t: ^Talk, what, value: string) {
	if setting := _setting(t, what); setting != nil {
		delete(setting.value)
		setting.value = strings.clone(value)
	}
	_show_settings(t)
}

// _show_settings puts the values in the status line. A mode that the session
// did not start in stands out: tzt cannot know which of them asks less.
@(private)
_show_settings :: proc(t: ^Talk) {
	d := _document(t)
	if d == nil do return
	calm := strings.builder_make(context.temp_allocator)
	for category in ([?]string{MODEL, THOUGHT}) do if setting := _setting(t, category); setting != nil {
		fmt.sbprintf(&calm, "%s%s", " · " if strings.builder_len(calm) > 0 else "", _name_of(setting))
	}
	attention := ""
	if mode := _setting(t, MODE); mode != nil {
		if mode.value != t.first_mode do attention = fmt.tprintf("· %s", _name_of(mode))
		else do fmt.sbprintf(&calm, "%s%s", " · " if strings.builder_len(calm) > 0 else "", _name_of(mode))
	}
	editor.set_traits(d, strings.to_string(calm), attention)
}

// _set asks the agent to change a setting.
@(private)
_set :: proc(t: ^Talk, setting: ^Setting, value: string) {
	session, id, to := rpc.escape(t.session), rpc.escape(setting.id), rpc.escape(value)
	t.asked_for[t.next_id + 1] = {strings.clone(setting.id), strings.clone(value)}
	switch setting.method {
	case .Option: _ask(t, .Set, "session/set_config_option", fmt.tprintf(`{{"sessionId":"%s","configId":"%s","value":"%s"}}`, session, id, to))
	case .Mode: _ask(t, .Set, "session/set_mode", fmt.tprintf(`{{"sessionId":"%s","modeId":"%s"}}`, session, to))
	case .Model: _ask(t, .Set, "session/set_model", fmt.tprintf(`{{"sessionId":"%s","modelId":"%s"}}`, session, to))
	}
}

// _was_set deals with the answer to _set.
@(private)
_was_set :: proc(t: ^Talk, number: int, result: json.Object, why: string, failed: bool) {
	_, asked_for := delete_key(&t.asked_for, number)
	if failed {
		_free_chosen(asked_for)
		editor.fail(t.a.e, "%s: %s", t.name, rpc.one_line(why))
		return
	}
	// The older methods answer with nothing.
	if "configOptions" in result do _learn_settings(t, result)
	else do _now_is(t, asked_for.id, asked_for.value)
	_remember_choice(t, asked_for)
	if setting := _setting(t, asked_for.id); setting != nil do editor.say(t.a.e, "%s: %s is %s", t.name, setting.name, _name_of(setting))
}

// _choose_again gives a new session what the person chose for the one before.
@(private)
_choose_again :: proc(t: ^Talk) {
	for chosen in t.chosen {
		setting := _setting(t, chosen.id)
		if setting != nil && setting.value != chosen.value do _set(t, setting, chosen.value)
	}
}

// _remember_choice owns choice from then on.
@(private)
_remember_choice :: proc(t: ^Talk, choice: Chosen) {
	for chosen, i in t.chosen do if chosen.id == choice.id {
		_free_chosen(chosen)
		ordered_remove(&t.chosen, i)
		break
	}
	append(&t.chosen, choice)
}

@(private)
_free_chosen :: proc(chosen: Chosen) {
	delete(chosen.id)
	delete(chosen.value)
}

// Menu is the document that shows the settings, and what its lines choose.
@(private)
Menu :: struct {
	talk:  u64, // the document of the conversation
	lines: [dynamic]Menu_Line,
}

@(private)
Menu_Line :: struct {
	text:           string,
	setting, value: string, // "": it is no choice
	style:          editor.Style,
}

@(private)
_forget_menu :: proc(state: rawptr) {
	menu := (^Menu)(state)
	for line in menu.lines {
		delete(line.text)
		delete(line.setting)
		delete(line.value)
	}
	delete(menu.lines)
	free(menu)
}

// _menu_of returns the menu that d shows, or nil.
@(private)
_menu_of :: proc(d: ^editor.Document) -> ^Menu {
	return (^Menu)(d.source_state) if d.source.forget == _forget_menu else nil
}

@(private)
_cmd_set :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	t := _want_talk((^Agent)(data), "")
	if t == nil do return
	if t.state != .Ready {
		_wake(t)
		if t.state != .Ready do editor.fail(e, "%s is not ready yet", t.name)
		return
	}
	if len(t.settings) == 0 {
		editor.fail(e, "%s offers nothing to set", t.name)
		return
	}
	wanted := strings.trim_space(arguments)
	id, _, value := strings.partition(wanted, " ")
	value = strings.trim_space(value)
	setting := _setting(t, id)
	if id != "" && setting == nil {
		b := strings.builder_make(context.temp_allocator)
		for other in t.settings do fmt.sbprintf(&b, " %s", _clone_visible(other.id, context.temp_allocator))
		editor.fail(e, "%s has no setting %s. It has%s", t.name, id, strings.to_string(b))
		return
	}
	if value == "" {
		_show_menu(t, setting)
		return
	}
	for choice in setting.choices do if choice.id == value || strings.equal_fold(choice.name, value) {
		if _menu_of(e.current) != nil do t.a.closing = e.current.id
		_set(t, setting, choice.id)
		return
	}
	editor.fail(e, "%s has no %s; :agent-set %s shows what there is", setting.name, value, setting.id)
}

// _show_menu shows all settings, with the cursor at the value of at, or at the
// first.
@(private)
_show_menu :: proc(t: ^Talk, at: ^Setting) {
	CHOSEN, OTHER :: "● ", "○ "
	menu := new(Menu)
	menu.talk = t.document
	theme := t.a.e.theme
	b := strings.builder_make(context.temp_allocator)
	add :: proc(menu: ^Menu, b: ^strings.Builder, text: string, style: editor.Style, setting := "", value := "") {
		append(&menu.lines, Menu_Line{strings.clone(text), strings.clone(setting), strings.clone(value), style})
		fmt.sbprintf(b, "%s\n", text)
	}
	add(menu, &b, fmt.tprintf("%s: Enter on a line chooses it, Esc leaves.", t.name), theme.faint)
	cursor := 0
	for &setting in t.settings {
		add(menu, &b, "", {})
		add(menu, &b, setting.name, theme.heading)
		widest := 0
		for choice in setting.choices do widest = max(widest, len(choice.name))
		for choice in setting.choices {
			on := choice.id == setting.value
			if on && (cursor == 0 || &setting == at) do cursor = len(menu.lines)
			line := fmt.tprintf("  %s%-*s  %s", CHOSEN if on else OTHER, widest, choice.name, choice.about)
			add(menu, &b, strings.trim_right_space(line), theme.good if on else editor.Style{}, setting.id, choice.id)
		}
	}
	d := editor.new_scratch(t.a.e, fmt.tprintf("%s/settings", t.path), {
		follow = _follow_menu, forget = _forget_menu, dismissable = true,
	}, menu, b.buf[:])
	if d == nil do return
	d.bare = true
	editor.move(d, rope.line_start(d.text, cursor))
	spans := make([dynamic]editor.Span, context.temp_allocator)
	for line, i in menu.lines do if line.style != {} {
		append(&spans, editor.Span{rope.line_start(d.text, i), rope.line_end(d.text, i), line.style})
	}
	editor.set_spans(d, MENU_LAYER, d.version, spans[:])
}

// MENU_LAYER is where the menu has its colours.
@(private)
MENU_LAYER :: "agent-menu"

@(private)
_follow_menu :: proc(state: rawptr, _, line: string, number: int) -> editor.Follow_Target {
	menu := (^Menu)(state)
	if number < 0 || number >= len(menu.lines) do return {line = -1}
	chosen := menu.lines[number]
	// follow gets only the start of a very long line.
	if chosen.setting == "" || line == "" || !strings.has_prefix(chosen.text, line) do return {line = -1}
	return {line = -1, command = "agent-set", arguments = fmt.tprintf("%s %s", chosen.setting, chosen.value)}
}

// _find_offers offers the commands of the agent for a prompt that starts with
// a slash, while its first word is typed.
@(private)
_find_offers :: proc(state: rawptr, text: ^rope.Node, cursor: int) -> (start: int, offers: []editor.Offer) {
	area := (^Area)(state)
	sync.lock(&area.mutex)
	prompt := _prompt_start(area, text)
	sync.unlock(&area.mutex)
	if prompt < 0 || cursor <= prompt || cursor - prompt > ORDER_MAX do return
	before := string(rope.read(text, prompt, make([]u8, cursor - prompt, context.temp_allocator)))
	word := strings.trim_left_space(before)
	if area.here != "" && strings.has_prefix(word, area.here) do word = strings.trim_left_space(word[len(area.here):])
	if !strings.has_prefix(word, "/") || strings.contains_any(word, " \t\n") do return
	found := make([dynamic]editor.Offer, context.temp_allocator)
	typed := strings.to_lower(word[1:], context.temp_allocator)
	// Those that begin with it stand before those that have it elsewhere.
	for first in ([?]bool{true, false}) do for order in area.orders {
		name := strings.to_lower(order.name, context.temp_allocator)
		if strings.has_prefix(name, typed) != first || !strings.contains(name, typed) do continue
		append(&found, editor.Offer{fmt.tprintf("/%s ", order.name), order.about})
	}
	return cursor - len(word), found[:]
}

// ORDER_MAX is how far into a prompt a command can be, with the line above it.
@(private)
ORDER_MAX :: 8 * 1024

@(private)
_learn_orders :: proc(t: ^Talk, update: json.Object) {
	list, ok := update["availableCommands"].(json.Array)
	if !ok || t.area == nil do return
	_free_orders(&t.area.orders)
	for entry in list {
		object, _ := entry.(json.Object)
		order := Order{_read_line(object, "name"), _read_line(object, "description")}
		if order.name == "" || strings.contains(order.name, " ") {
			delete(order.name)
			delete(order.about)
			continue
		}
		append(&t.area.orders, order)
	}
	// Who typed the slash before this came waits for it.
	e := t.a.e
	if e.current.id != t.document || e.mode != editor.INSERT || OFFER not_in e.commands do return
	if _, offers := _find_offers(t.area, e.current.text, e.current.view.cursor); len(offers) > 0 do editor.run(e, OFFER)
}

// OFFER is the command of the feature that completes.
@(private)
OFFER :: "lsp-complete-auto"

// _in_order puts a command before the line of _mention, as agents look for it
// only at the start of a prompt. One without arguments must not get that line
// as one.
@(private)
_in_order :: proc(prompt, here: string) -> string {
	if here == "" || !strings.has_prefix(prompt, here) do return prompt
	rest := strings.trim_space(prompt[len(here):])
	if !strings.has_prefix(rest, "/") do return prompt
	if !strings.contains_any(rest, " \t\n") do return rest
	return fmt.tprintf("%s\n\n%s", rest, here)
}
