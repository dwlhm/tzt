package agent

// What an agent wants to know, as a form: elicitation/create of the protocol.
// It waits among the questions, see questions.odin, and is a menu whose lines
// choose and fill in. Nothing is sent before the person says so.

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:rope"
import "tzt:rpc"

@(private)
Field_Kind :: enum {
	Unknown, // it can not be filled in here
	Text,
	Number,
	Integer,
	Yes_No,
	One,
	Many,
}

@(private)
Field :: struct {
	name:           string, // as the agent wrote it
	title, about:   string,
	kind:           Field_Kind,
	required:       bool,
	beside:         bool, // it takes another answer to the question above it
	choices:       [dynamic]Choice,
	chosen:         [dynamic]bool, // for each of choices
	text:           string, // what is filled in, or ""
	least, most:    Maybe(f64), // of a number, or how many characters or choices
	format, wanted: string, // wanted is a pattern, which only the agent checks
	problem:        string, // why it can not be sent like this, or ""
}

@(private)
Form :: struct {
	message: string, // lines
	fields:  []Field,
	url:     string, // not "": it asks to open this page, and has no fields
	page:    string, // the id of that for the agent
	request: int, // of tzt, that waits for the answer; 0: none does
}

// Filling is the field that the input line is open for.
@(private)
Filling :: struct {
	question, field: int, // field counts from 0
}

// The modes of the protocol.
@(private)
FORM, PAGE :: "form", "url"

@(private)
CANCELLED_FORM :: `{"action":"cancel"}`

// What :agent-answer takes for a form, beside the number of a field and that of
// a choice behind a point.
@(private)
SEND, DECLINE :: "send", "decline"

// The values of a yes or no.
@(private)
YES :: "true"
@(private)
NO :: "false"

@(private)
FIELD_LABEL :: "answer: "

@(private)
_ask_form :: proc(t: ^Talk, id: string, params: json.Object, details: ^Details) {
	mode, _ := params["mode"].(json.String)
	if mode != FORM && mode != PAGE {
		_refuse(t, id, INVALID_PARAMS, "tzt knows no such mode")
		return
	}
	// It belongs to a session, or to a request of tzt that waits for it.
	session, in_session := params["sessionId"].(json.String)
	request, for_request := params["requestId"]
	asker := _with_session(t, session) if in_session else t
	if in_session == for_request || asker == nil || for_request && rpc.integer(request) not_in t.awaited {
		_refuse(t, id, INVALID_PARAMS, "no such session or request")
		return
	}
	schema, has_schema := params["requestedSchema"].(json.Object)
	if type, typed := schema["type"].(json.String); mode == FORM && (!has_schema || typed && type != "object") {
		_refuse(t, id, INVALID_PARAMS, "a form needs a schema of an object")
		return
	}
	url, _ := params["url"].(json.String)
	page := _text_of(params, "elicitationId").? or_else ""
	if mode == PAGE {
		problem := _read_page(url) if page != "" else "elicitationId is missing"
		if problem != "" {
			_refuse(t, id, INVALID_PARAMS, problem)
			return
		}
	}
	if turn := _turn(asker); turn != nil && turn.phase != .Preparing && turn.phase != .Running || asker.child != nil && asker.child.stopping {
		_reply(t, id, CANCELLED_FORM)
		return
	}
	form := new(Form)
	message, _ := params["message"].(json.String)
	form.message = _clone_visible(strings.trim_space(message))
	if mode == PAGE do form.url, form.page = strings.clone(url), strings.clone(page)
	else do form.fields = _read_fields(schema, details.names if details != nil else nil)
	if for_request {
		form.request = rpc.integer(request)
		if _is_opening(t) do _expect_nothing(t) // the person takes the time they need
	}
	q := new(Question)
	q.id, q.form = strings.clone(id), form
	first, _, _ := strings.partition(form.message, "\n")
	q.title = strings.clone(first if first != "" else "something it does not describe")
	_put_question(asker, q)
}

// _read_fields takes the fields in the order of names, as an object has none.
@(private)
_read_fields :: proc(schema: json.Object, names: []string) -> []Field {
	properties, _ := schema["properties"].(json.Object)
	needed, _ := schema["required"].(json.Array)
	fields := make([dynamic]Field, 0, len(properties))
	add :: proc(fields: ^[dynamic]Field, needed: json.Array, name: string, value: json.Value) {
		field := _read_field(name, value)
		for item in needed do if other, _ := item.(json.String); other == name do field.required = true
		append(fields, field)
	}
	outer: for name in names {
		value, known := properties[name]
		if !known do continue
		for field in fields do if field.name == name do continue outer
		add(&fields, needed, name, value)
	}
	// What is needed but not described can not be asked for.
	for item in needed {
		name, _ := item.(json.String)
		if name not_in properties do add(&fields, nil, name, nil)
		if name not_in properties do fields[len(fields) - 1].required = true
	}
	for &field, i in fields do if i > 0 do field.beside = _is_beside(field, fields[i - 1])
	return fields[:]
}

// _is_beside tells whether field is there for an answer that is not among the
// choices of above. The protocol has no sign for that, but agents name the
// question in what they say about the field.
@(private)
_is_beside :: proc(field, above: Field) -> bool {
	if field.kind != .Text || field.required || above.title == "" do return false
	return (above.kind == .One || above.kind == .Many) && strings.has_suffix(field.about, above.title)
}

@(private)
_read_field :: proc(name: string, value: json.Value) -> (field: Field) {
	object, _ := value.(json.Object)
	field.name = strings.clone(name)
	field.title, field.about = _read_line(object, "title"), _read_line(object, "description")
	if field.title == "" {
		delete(field.title)
		field.title = _clone_visible(rpc.one_line(name))
	}
	switch type, _ := object["type"].(json.String); type {
	case "string":
		list, _ := object["oneOf"].(json.Array)
		if len(list) == 0 do list, _ = object["enum"].(json.Array)
		if len(list) > 0 {
			field.kind = .One
			_read_options(&field, list)
			_choose_named(&field, object["default"])
			return
		}
		field.kind = .Text
		field.least, field.most = _limit(object, "minLength"), _limit(object, "maxLength")
		field.format, field.wanted = _read_line(object, "format"), _read_line(object, "pattern")
		text, _ := object["default"].(json.String)
		field.text = strings.clone(text)
	case "number", "integer":
		field.kind = .Number if type == "number" else .Integer
		field.least, field.most = _limit(object, "minimum"), _limit(object, "maximum")
		if number, given := _limit(object, "default").?; given do field.text = strings.clone(_number_text(number))
	case "boolean":
		field.kind = .Yes_No
		append(&field.choices, Choice{strings.clone(YES), strings.clone("Yes"), ""}, Choice{strings.clone(NO), strings.clone("No"), ""})
		on, given := object["default"].(json.Boolean)
		append(&field.chosen, given && bool(on), given && !bool(on))
	case "array":
		items, _ := object["items"].(json.Object)
		list, _ := items["anyOf"].(json.Array)
		if len(list) == 0 do list, _ = items["enum"].(json.Array)
		if len(list) == 0 do return // of something else
		field.kind = .Many
		field.least, field.most = _limit(object, "minItems"), _limit(object, "maxItems")
		_read_options(&field, list)
		defaults, _ := object["default"].(json.Array)
		for item in defaults do _choose_named(&field, item)
	}
	return
}

// _read_options takes both forms: texts, and objects with a title.
@(private)
_read_options :: proc(field: ^Field, list: json.Array) {
	for item in list {
		choice: Choice
		#partial switch v in item {
		case json.String:
			choice = {strings.clone(v), _clone_visible(rpc.one_line(v)), ""}
		case json.Object:
			id, named := v["const"].(json.String)
			if !named do continue
			choice = {strings.clone(id), _read_line(v, "title"), _read_line(v, "description")}
			if choice.name == "" {
				delete(choice.name)
				choice.name = _clone_visible(rpc.one_line(id))
			}
		case:
			continue
		}
		append(&field.choices, choice)
		append(&field.chosen, false)
	}
	if len(field.choices) == 0 do field.kind = .Unknown
}

@(private)
_choose_named :: proc(field: ^Field, value: json.Value) {
	id, named := value.(json.String)
	if named do for choice, i in field.choices do if choice.id == id do field.chosen[i] = true
}

@(private)
_limit :: proc(object: json.Object, name: string) -> Maybe(f64) {
	#partial switch v in object[name] {
	case json.Integer: return f64(v)
	case json.Float: return f64(v)
	}
	return nil
}

@(private)
_number_text :: proc(number: f64) -> string {
	EXACT :: 1 << 53
	return fmt.tprintf("%d", i64(number)) if number == math.trunc(number) && abs(number) < EXACT else fmt.tprintf("%v", number)
}

@(private)
_free_form :: proc(form: ^Form) {
	for field in form.fields {
		for text in ([?]string{field.name, field.title, field.about, field.text, field.format, field.wanted, field.problem}) do delete(text)
		for choice in field.choices {
			delete(choice.id)
			delete(choice.name)
			delete(choice.about)
		}
		delete(field.choices)
		delete(field.chosen)
	}
	delete(form.fields)
	delete(form.url)
	delete(form.page)
	delete(form.message)
	free(form)
}

// _form_menu returns the form as a menu, and the line where the field at is
// answered.
@(private)
_form_menu :: proc(q: ^Question, at: int) -> (menu: ^Menu, line: int) {
	if q.form.url != "" do return _page_menu(q)
	theme := q.talk.a.e.theme
	menu = _begin_form(q, "asks. Enter chooses or fills in, Esc leaves. Nothing is sent before you send it.")
	count := 0
	for field, i in q.form.fields {
		if !field.beside {
			count += 1
			_add_line(menu, "")
			_add_line(menu, fmt.tprintf("%d. %s%s", count, field.title, "" if field.required else " (optional)"), theme.heading)
			if field.about != "" do _add_line(menu, fmt.tprintf("   %s", field.about), theme.faint)
		}
		if hint := _hint(field); hint != "" do _add_line(menu, fmt.tprintf("   %s", hint), theme.faint)
		if field.problem != "" do _add_line(menu, fmt.tprintf("   ! %s", field.problem), theme.bad)
		if i == at do line = len(menu.lines)
		switch field.kind {
		case .Unknown:
		case .Text, .Number, .Integer:
			shown := _clone_visible(rpc.one_line(field.text), context.temp_allocator)
			label := fmt.tprintf("%s: ", field.title) if field.beside else ""
			_add_line(menu, fmt.tprintf("   > %s%s", label, shown if shown != "" else "..."),theme.good if shown != "" else editor.Style{}, "agent-answer", fmt.tprintf("%d %d", q.number, i + 1))
		case .Yes_No, .One, .Many:
			widest := 0
			for choice in field.choices do widest = max(widest, len(choice.name))
			for choice, j in field.choices {
				on := field.chosen[j]
				mark := ("[x]" if on else "[ ]") if field.kind == .Many else ("●" if on else "○")
				text := fmt.tprintf("   %s %-*s  %s", mark, widest, choice.name, choice.about)
				_add_line(menu, strings.trim_right_space(text), theme.good if on else editor.Style{}, "agent-answer", fmt.tprintf("%d %d.%d", q.number, i + 1, j + 1))
			}
		}
	}
	send := _finish_form(menu, q, "Send the answers", "Decline to answer")
	return menu, send if at >= len(q.form.fields) else line
}

@(private)
_begin_form :: proc(q: ^Question, what: string) -> ^Menu {
	menu := new(Menu)
	_add_line(menu, fmt.tprintf("%s %s", q.talk.name, what), q.talk.a.e.theme.faint)
	_add_line(menu, "")
	rest := q.form.message
	for text in strings.split_lines_iterator(&rest) do _add_line(menu, text)
	return menu
}

// _finish_form returns the line that says yes.
@(private)
_finish_form :: proc(menu: ^Menu, q: ^Question, yes, no: string) -> (line: int) {
	heading := q.talk.a.e.theme.heading
	_add_line(menu, "")
	line = len(menu.lines)
	_add_line(menu, yes, heading, "agent-answer", fmt.tprintf("%d %s", q.number, SEND))
	_add_line(menu, no, heading, "agent-answer", fmt.tprintf("%d %s", q.number, DECLINE))
	return
}

// _hint says what counts as an answer.
@(private)
_hint :: proc(field: Field) -> string {
	b := strings.builder_make(context.temp_allocator)
	least, has_least := field.least.?
	most, has_most := field.most.?
	what := ""
	switch field.kind {
	case .Unknown: return "tzt does not know this kind of question."
	case .Yes_No, .One: return ""
	case .Text: what = " characters"
	case .Many:
		strings.write_string(&b, "Any number of these")
		what = " of these"
	case .Integer: strings.write_string(&b, "A whole number")
	case .Number: strings.write_string(&b, "A number")
	}
	if has_least || has_most {
		strings.builder_reset(&b)
		switch {
		case !has_most: fmt.sbprintf(&b, "At least %s%s", _number_text(least), what)
		case !has_least: fmt.sbprintf(&b, "At most %s%s", _number_text(most), what)
		case: fmt.sbprintf(&b, "%s to %s%s", _number_text(least), _number_text(most), what)
		}
		if field.kind == .Integer do strings.write_string(&b, ", a whole number")
	}
	for part in ([?][2]string{{"format: ", field.format}, {"pattern: ", field.wanted}}) do if part[1] != "" {
		fmt.sbprintf(&b, "%s%s%s", ", " if strings.builder_len(b) > 0 else "", part[0], part[1])
	}
	return strings.to_string(b)
}

@(private)
_show_form :: proc(q: ^Question) {
	e := q.talk.a.e
	menu, line := _form_menu(q, 0)
	_open_menu(e, _question_path(q), menu, line)
	if _menu_of(e.current) == menu do q.document = e.current.id
}

// _renew_form shows what has changed. at is the field to go to, or -1.
@(private)
_renew_form :: proc(q: ^Question, at := -1) {
	d := editor.document_of_id(q.talk.a.e, q.document)
	if d == nil || _menu_of(d) == nil do return
	menu, line := _form_menu(q, at)
	_renew_menu(q.talk.a.e, d, menu)
	if at >= 0 do editor.move(d, rope.line_start(d.text, line))
}

// _answer_form does what a line of the form says.
@(private)
_answer_form :: proc(a: ^Agent, index: int, what: string) {
	e, q := a.e, a.questions[index]
	switch what {
	case SEND:
		if url := q.form.url; url != "" {
			append(&_root(q.talk).pages, strings.clone(q.form.page))
			_open_page(a, url)
			_close_form(a, index, "opened in the browser", `{"action":"accept"}`, fmt.tprintf("%s\n", _clone_visible(url, context.temp_allocator)))
			return
		}
		content, first := _form_content(q.form)
		if first >= 0 {
			_renew_form(q, first)
			field := q.form.fields[first]
			editor.fail(e, "Not sent: %s: %s", field.title, field.problem)
			return
		}
		_close_form(a, index, "answered", fmt.tprintf(`{{"action":"accept","content":%s}}`, content), _form_words(q.form))
		return
	case DECLINE:
		_close_form(a, index, "declined", `{"action":"decline"}`, "")
		return
	}
	number, _, choice_number := strings.partition(what, ".")
	at, is_field := strconv.parse_int(number, 10)
	if !is_field || at < 1 || at > len(q.form.fields) || q.form.fields[at - 1].kind == .Unknown {
		editor.fail(e, "Question %d has nothing to fill in at %s", q.number, what)
		return
	}
	field := &q.form.fields[at - 1]
	switch field.kind {
	case .Unknown:
	case .Text, .Number, .Integer:
		a.filling = {q.number, at - 1}
		editor.ask(e, FIELD_LABEL, a, _fill_in, text = field.text)
	case .Yes_No, .One, .Many:
		choice, is_choice := strconv.parse_int(choice_number, 10)
		if !is_choice || choice < 1 || choice > len(field.choices) {
			editor.fail(e, "%s has no choice %s", field.title, choice_number)
			return
		}
		on := !field.chosen[choice - 1]
		if field.kind != .Many do slice.fill(field.chosen[:], false)
		field.chosen[choice - 1] = on
		_set_problem(field, "")
		_renew_form(q)
	}
}

@(private)
_fill_in :: proc(e: ^editor.Editor, data: rawptr, text: string) {
	a := (^Agent)(data)
	for q in a.questions do if q.number == a.filling.question {
		field := &q.form.fields[a.filling.field]
		delete(field.text)
		field.text = strings.clone(text)
		_, problem := _field_value(field^)
		_set_problem(field, problem if text != "" else "")
		_renew_form(q)
		return
	}
	editor.fail(e, "Question %d is over", a.filling.question)
}

@(private)
_set_problem :: proc(field: ^Field, problem: string) {
	delete(field.problem)
	field.problem = strings.clone(problem)
}

@(private)
_close_form :: proc(a: ^Agent, index: int, how, answer, words: string) {
	q := a.questions[index]
	t := q.talk
	ordered_remove(&a.questions, index)
	_put_line(t, "? question %d: %s", q.number, how)
	_put_indented(t, words)
	_reply(t, q.id, answer)
	_go_on_after(q)
	if a.e.current.id == q.document do a.closing = q.document
	editor.say(a.e, "Question %d: %s", q.number, how)
	_free_question(q)
	_tell(t)
}

// _go_on_after lets time run again for the request that q belonged to, if that
// has no answer yet and no other form holds it up.
@(private)
_go_on_after :: proc(q: ^Question) {
	t := _root(q.talk)
	if q.form.request not_in t.awaited || t.link == nil || !_is_opening(t) || _held_up(t) do return
	_expect_within(t, PAGE_MS if q.form.url != "" else t.a.start_ms)
}

// _is_opening tells whether the agent has a deadline to be ready.
@(private)
_is_opening :: proc(t: ^Talk) -> bool {
	return t.state == .Starting || t.state == .Opening
}

// _held_up tells whether a request of tzt waits for a form that is open.
@(private)
_held_up :: proc(t: ^Talk) -> bool {
	for q in t.a.questions do if q.form != nil && q.form.request in t.awaited && _root(q.talk) == t do return true
	return false
}

// _form_content returns the answers as JSON, or the first field that has none
// that counts.
@(private)
_form_content :: proc(form: ^Form) -> (content: string, first: int) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '{')
	first = -1
	for &field, i in form.fields {
		value, problem := _field_value(field)
		_set_problem(&field, problem)
		if problem != "" && first < 0 do first = i
		if value == "" do continue
		if strings.builder_len(b) > 1 do strings.write_byte(&b, ',')
		fmt.sbprintf(&b, `"%s":%s`, rpc.escape(field.name), value)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b), first
}

// _field_value returns the answer as JSON, or "" when there is none.
@(private)
_field_value :: proc(field: Field) -> (value, problem: string) {
	least, has_least := field.least.?
	most, has_most := field.most.?
	switch field.kind {
	case .Unknown:
		return "", "tzt cannot answer this; the form can only be declined" if field.required else ""
	case .Yes_No, .One:
		for choice, i in field.choices do if field.chosen[i] {
			return choice.id if field.kind == .Yes_No else fmt.tprintf(`"%s"`, rpc.escape(choice.id)), ""
		}
	case .Many:
		b := strings.builder_make(context.temp_allocator)
		count := 0
		for choice, i in field.choices do if field.chosen[i] {
			fmt.sbprintf(&b, `%s"%s"`, "," if count > 0 else "", rpc.escape(choice.id))
			count += 1
		}
		if count == 0 && !field.required do return "", ""
		if has_least && f64(count) < least do return "", fmt.tprintf("choose at least %s", _number_text(least))
		if has_most && f64(count) > most do return "", fmt.tprintf("choose at most %s", _number_text(most))
		return fmt.tprintf("[%s]", strings.to_string(b)), ""
	case .Text:
		if field.text == "" do break
		count := f64(utf8.rune_count(field.text))
		if has_least && count < least do return "", fmt.tprintf("it needs at least %s characters", _number_text(least))
		if has_most && count > most do return "", fmt.tprintf("it may have at most %s characters", _number_text(most))
		if !_has_format(field.text, field.format) do return "", fmt.tprintf("it is no %s", field.format)
		return fmt.tprintf(`"%s"`, rpc.escape(field.text)), ""
	case .Number, .Integer:
		text := strings.trim_space(field.text)
		if text == "" do break
		number: f64
		ok: bool
		if field.kind == .Integer {
			whole: i64
			whole, ok = strconv.parse_i64(text, 10)
			number, value = f64(whole), fmt.tprintf("%d", whole)
		} else {
			number, ok = strconv.parse_f64(text)
			ok &&= !math.is_nan(number) && !math.is_inf(number)
			value = _number_text(number)
		}
		if !ok do return "", "it is no whole number" if field.kind == .Integer else "it is no number"
		if has_least && number < least do return "", fmt.tprintf("it must be at least %s", _number_text(least))
		if has_most && number > most do return "", fmt.tprintf("it may be at most %s", _number_text(most))
		return value, ""
	}
	return "", "it needs an answer" if field.required else ""
}

// _has_format knows the formats of the protocol. Any other is for the agent.
@(private)
_has_format :: proc(text, format: string) -> bool {
	switch format {
	case "email":
		at := strings.last_index_byte(text, '@')
		return at > 0 && at < len(text) - 1 && !strings.contains_any(text, " \t")
	case "uri":
		colon := strings.index_byte(text, ':')
		return colon > 0 && colon < len(text) - 1 && !strings.contains_any(text, " \t")
	case "date":
		return _is_moment(fmt.tprintf("%sT00:00:00Z", text))
	case "date-time":
		return _is_moment(text)
	}
	return true
}

@(private)
_is_moment :: proc(text: string) -> bool {
	_, consumed := time.rfc3339_to_time_utc(text)
	return consumed > 0 && consumed == len(text)
}

// _form_words is what the conversation keeps of the answers.
@(private)
_form_words :: proc(form: ^Form) -> string {
	b := strings.builder_make(context.temp_allocator)
	for field in form.fields {
		answer := strings.builder_make(context.temp_allocator)
		_write_visible(&answer, field.text)
		for choice, i in field.choices do if field.chosen[i] {
			if strings.builder_len(answer) > 0 do strings.write_string(&answer, ", ")
			strings.write_string(&answer, choice.name)
		}
		if strings.builder_len(answer) > 0 do fmt.sbprintf(&b, "%s: %s\n", field.title, strings.to_string(answer))
	}
	return strings.to_string(b)
}
