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
	Switch, // an option that is on or off
	Mode,
	Model,
}

// The categories of the protocol that are shown in the status line.
@(private)
MODEL :: "model"
@(private)
MODEL_PART :: "model_config"
@(private)
SPEED :: "speed"
@(private)
THOUGHT :: "thought_level"
@(private)
MODE :: "mode"

// Chosen is a value the person chose, for the next session of the same
// conversation as well.
@(private)
Chosen :: struct {
	id, value: string,
	method:    Set_Method,
	place:     int, // of the setting among those of the agent
	tries:     int, // in this session, see _choose_again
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

// _forget_asked forgets the changes that are not answered yet.
@(private)
_forget_asked :: proc(t: ^Talk) {
	for _, chosen in t.asked_for do _free_chosen(chosen)
	clear(&t.asked_for)
	for &chosen in t.chosen do chosen.tries = 0
	t.choosing = 0
}

@(private)
_forget_settings :: proc(t: ^Talk) {
	_free_settings(&t.settings)
	delete(t.first_mode)
	t.first_mode = ""
	_forget_asked(t)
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
			choices := make([dynamic]Choice)
			switch type, typed := option["type"].(json.String); {
			case !typed || type == "select":
				_read_choices(&choices, option["options"], "value")
				_add_setting(t, .Option, option, "id", "currentValue", choices[:])
			case type == "boolean":
				append(&choices, Choice{strings.clone(YES), strings.clone("On"), ""}, Choice{strings.clone(NO), strings.clone("Off"), ""})
				_add_setting(t, .Switch, option, "id", "currentValue", choices[:])
			}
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
	case .Option, .Switch:
		setting.id = strings.clone(_text_of(from, id).? or_else "")
		setting.name, setting.category = _read_line(from, "name"), _read_line(from, "category")
	case .Mode:
		setting.id, setting.name, setting.category = strings.clone(MODE), strings.clone("Mode"), strings.clone(MODE)
	case .Model:
		setting.id, setting.name, setting.category = strings.clone(MODEL), strings.clone("Model"), strings.clone(MODEL)
	}
	if method == .Switch {
		on, _ := from[current].(json.Boolean)
		setting.value = strings.clone(YES if on else NO)
	} else {
		setting.value = strings.clone(_text_of(from, current).? or_else "")
	}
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
	if what == "" do return nil // many have no category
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
	say :: proc(b: ^strings.Builder, text: string) {
		if text != "" do fmt.sbprintf(b, "%s%s", " · " if strings.builder_len(b^) > 0 else "", text)
	}
	if model := _setting(t, MODEL); model != nil do say(&calm, _name_of(model))
	for &setting in t.settings do if setting.category == MODEL_PART || setting.category == SPEED {
		// On and off say nothing without the name of what is.
		if setting.method != .Switch do say(&calm, _name_of(&setting))
		else if setting.value == YES do say(&calm, setting.name)
	}
	if thought := _setting(t, THOUGHT); thought != nil do say(&calm, _name_of(thought))
	attention := ""
	if mode := _setting(t, MODE); mode != nil {
		if mode.value != t.first_mode do attention = fmt.tprintf("· %s", _name_of(mode))
		else do say(&calm, _name_of(mode))
	}
	say(&calm, t.usage)
	editor.set_traits(d, strings.to_string(calm), attention)
}

// _set asks the agent to change a setting.
@(private)
_set :: proc(t: ^Talk, setting: ^Setting, value: string) {
	session, id, to := rpc.escape(t.session), rpc.escape(setting.id), rpc.escape(value)
	place := 0
	for &other, i in t.settings do if &other == setting do place = i
	t.asked_for[t.next_id + 1] = {id = strings.clone(setting.id), value = strings.clone(value), method = setting.method, place = place}
	switch setting.method {
	case .Option: _ask(t, .Set, "session/set_config_option", fmt.tprintf(`{{"sessionId":"%s","configId":"%s","value":"%s"}}`, session, id, to))
	case .Switch: _ask(t, .Set, "session/set_config_option", fmt.tprintf(`{{"sessionId":"%s","configId":"%s","type":"boolean","value":%s}}`, session, id, YES if value == YES else NO))
	case .Mode: _ask(t, .Set, "session/set_mode", fmt.tprintf(`{{"sessionId":"%s","modeId":"%s"}}`, session, to))
	case .Model: _ask(t, .Set, "session/set_model", fmt.tprintf(`{{"sessionId":"%s","modelId":"%s"}}`, session, to))
	}
}

// _was_set deals with the answer to _set.
@(private)
_was_set :: proc(t: ^Talk, number: int, result: json.Object, why: string, failed: bool) {
	_, asked_for := delete_key(&t.asked_for, number)
	again := number == t.choosing
	if again {
		t.choosing = 0
		_expect_nothing(t)
	}
	if failed {
		if again do _refused_again(t, asked_for, why)
		_free_chosen(asked_for)
		editor.fail(t.a.e, "%s: %s", t.name, rpc.one_line(why))
		if again do _choose_again(t)
		return
	}
	// The older methods answer with nothing.
	if "configOptions" in result do _learn_settings(t, result)
	else do _now_is(t, asked_for.id, asked_for.value)
	if again {
		_free_chosen(asked_for)
		_choose_again(t)
		return
	}
	_remember_choice(t, asked_for)
	if setting := _setting(t, asked_for.id); setting != nil do editor.say(t.a.e, "%s: %s is %s", t.name, setting.name, _name_of(setting))
}

// _choose_again gives a new session what the person chose for the one before,
// and goes on with the prompt after that. One choice can change what else there
// is to choose, so each waits for the answer to the one before, and all are
// looked at again then.
@(private)
_choose_again :: proc(t: ^Talk) {
	TRIES_MAX :: 2 // choices may undo each other
	for &chosen in t.chosen {
		setting := _setting(t, chosen.id)
		if setting == nil || setting.value == chosen.value || chosen.tries == TRIES_MAX do continue
		chosen.tries += 1
		_set(t, setting, chosen.value)
		t.choosing = t.next_id
		_expect_within(t, t.a.start_ms)
		return
	}
	_advance(t) // it tells, too
}

// _refused_again is for a choice that the agent does not take any more. What was
// to be sent with it goes back to the person, who sees what is chosen now.
@(private)
_refused_again :: proc(t: ^Talk, refused: Chosen, why: string) {
	for chosen, i in t.chosen do if chosen.id == refused.id && chosen.value == refused.value {
		_free_chosen(chosen)
		ordered_remove(&t.chosen, i)
		break
	}
	if turn := _turn(t); turn == nil || turn.phase != .Preparing do return
	setting := _setting(t, refused.id)
	_put_note(t, .Trouble, "[not sent: %s refused %s: %s]", t.name, setting.name if setting != nil else "a choice", why)
	if t.taking != nil do sync.atomic_store(&t.taking.cancelled, true)
	_end_turn(t)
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

@(private)
_cmd_set :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	if menu := _menu_of(e.current); menu != nil && menu.talk != 0 && _talk_of(a, menu.talk) == nil {
		editor.fail(e, "The conversation of these settings has ended")
		return
	}
	t := _want_talk(a, "")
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
	for known in t.settings do if len(known.id) > len(id) && strings.has_prefix(wanted, known.id) { // it has a blank
		rest := wanted[len(known.id):]
		if rest == "" || rest[0] == ' ' do id, value = known.id, rest
	}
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
	// The name of one may be the id of another; the menu uses ids.
	for by_id in ([?]bool{true, false}) do for choice in setting.choices {
		if by_id ? choice.id != value : !strings.equal_fold(choice.name, value) do continue
		if menu := _menu_of(e.current); menu != nil && menu.talk != 0 do t.a.closing = e.current.id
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
	_add_line(menu, fmt.tprintf("%s: Enter on a line chooses it, Esc leaves.", t.name), theme.faint)
	cursor := 0
	for &setting in t.settings {
		_add_line(menu, "")
		_add_line(menu, setting.name, theme.heading)
		widest := 0
		for choice in setting.choices do widest = max(widest, len(choice.name))
		for choice in setting.choices {
			on := choice.id == setting.value
			if on && (cursor == 0 || &setting == at) do cursor = len(menu.lines)
			line := fmt.tprintf("  %s%-*s  %s", CHOSEN if on else OTHER, widest, choice.name, choice.about)
			_add_line(menu, strings.trim_right_space(line), theme.good if on else editor.Style{}, "agent-set", fmt.tprintf("%s %s", setting.id, choice.id))
		}
	}
	_open_menu(t.a.e, fmt.tprintf("%s/settings", t.path), menu, cursor)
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
