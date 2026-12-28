package agent

// What an agent asks permission for. The only way to a yes is an answer of the
// person to a question that they have on their screen: Enter on the line of an
// option, or :agent-answer with its number. A question never opens by itself
// and never takes the focus, so no key that was meant for something else can
// answer it. Whatever else ends it is a no.

import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "tzt:editor"
import "tzt:rpc"

@(private)
Option :: struct {
	id, line: string, // line is how it is shown, without its indent
}

// Question waits for an answer. It is in Agent.questions, and nowhere else
// once it has one.
@(private)
Question :: struct {
	number:   int,
	talk:     ^Talk,
	id:       string, // JSON, of the request; "" when tzt itself asks
	file:     ^File_Request, // a write that tzt asks about; owned
	title:    string,
	text:     string, // all that is asked, in lines
	options:  []Option,
	document: u64, // 0: it was never shown
}

// Sheet is what the document of a question needs, which may outlive it.
@(private)
Sheet :: struct {
	number: int,
	cwd:    string,
	lines:  []string, // of the options
}

@(private)
_forget_sheet :: proc(state: rawptr) {
	sheet := (^Sheet)(state)
	_delete_all(sheet.lines)
	delete(sheet.cwd)
	free(sheet)
}

// The options of a question that tzt asks.
@(private)
WRITE :: "write"
@(private)
REFUSE :: "refuse"

@(private)
CANCELLED_OUTCOME :: `{"outcome":{"outcome":"cancelled"}}`

@(private)
_ask_permission :: proc(t: ^Talk, id: string, params: json.Object, details: ^Details) {
	list, _ := params["options"].(json.Array)
	if len(list) == 0 {
		_refuse(t, id, INVALID_PARAMS, "a question needs options")
		return
	}
	turn := _turn(t)
	if turn == nil || turn.phase != .Running {
		_reply(t, id, CANCELLED_OUTCOME)
		return
	}
	q := new(Question)
	q.id = strings.clone(id)
	b := strings.builder_make(context.temp_allocator)
	if details != nil {
		tool := _learn(t, details)
		q.title = fmt.aprintf("%s%s%s", tool.kind, ": " if tool.kind != "" else "", tool.title)
		_write_quoted(&b, "", tool.places)
		_write_quoted(&b, "With:", tool.input)
		_write_quoted(&b, "It shows:", tool.content)
	}
	if q.title == "" {
		delete(q.title)
		q.title = strings.clone("something it does not describe")
	}
	q.text = strings.clone(strings.to_string(b))
	q.options = make([]Option, len(list))
	for item, i in list {
		option, _ := item.(json.Object)
		option_id, _ := option["optionId"].(json.String)
		name, _ := option["name"].(json.String)
		kind, _ := option["kind"].(json.String)
		q.options[i] = _option(i, option_id, rpc.one_line(name), rpc.one_line(kind))
	}
	_put_question(t, q)
}

@(private)
_option :: proc(index: int, id, name, kind: string) -> Option {
	b := strings.builder_make()
	fmt.sbprintf(&b, "%d. ", index + 1)
	_write_visible(&b, name)
	if kind != "" do fmt.sbprintf(&b, " (%s)", _clone_visible(kind, context.temp_allocator))
	return {strings.clone(id), strings.to_string(b)}
}

// _write_quoted puts a bar before every line, so that nothing in it can look
// like an option.
@(private)
_write_quoted :: proc(b: ^strings.Builder, head, text: string) {
	if text == "" do return
	if head != "" do fmt.sbprintf(b, "%s\n", head)
	rest := text
	for line in strings.split_lines_iterator(&rest) do fmt.sbprintf(b, "  | %s\n", line)
	strings.write_string(b, "\n")
}

@(private)
_put_question :: proc(t: ^Talk, q: ^Question) {
	a := t.a
	a.asked += 1
	q.number, q.talk = a.asked, t
	append(&a.questions, q)
	_speak(t, .Work)
	_put_line(t, "? question %d: %s (Ctrl-g p shows it)", q.number, q.title)
	_tell(t)
}

@(private)
_cmd_question :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	a := (^Agent)(data)
	q: ^Question
	for other in a.questions do if other.document != e.current.id {
		q = other
		break
	}
	if q == nil {
		editor.fail(e, "Nothing is asked" if len(a.questions) == 0 else "No other question is open")
		return
	}
	sheet := new(Sheet)
	sheet.number, sheet.cwd = q.number, strings.clone(q.talk.cwd)
	sheet.lines = make([]string, len(q.options))
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s asks: %s\n\n%s", q.talk.name, q.title, q.text)
	strings.write_string(&b, "Enter on one of these lines answers. Until then nothing is allowed.\n\n")
	for option, i in q.options {
		sheet.lines[i] = strings.clone(option.line)
		fmt.sbprintf(&b, "  %s\n", option.line)
	}
	d := editor.new_scratch(e, fmt.tprintf("%s%s/question/%d", SCHEME, q.talk.name, q.number), {
		follow = _follow_sheet, forget = _forget_sheet, dismissable = true,
		parent = proc(state: rawptr, _: string) -> string {return (^Sheet)(state).cwd},
	}, sheet, b.buf[:])
	if d != nil do q.document = d.id
}

@(private)
_follow_sheet :: proc(state: rawptr, _, line: string, _: int) -> editor.Follow_Target {
	sheet := (^Sheet)(state)
	for option, i in sheet.lines {
		// follow gets only the start of a very long line.
		shown := fmt.tprintf("  %s", option)
		if line == shown[:min(len(shown), len(line))] && len(line) >= min(len(shown), OPTION_SURE) {
			return {line = -1, command = "agent-answer", arguments = fmt.tprintf("%d %d", sheet.number, i + 1)}
		}
	}
	return _follow_places(sheet.cwd, line)
}

// OPTION_SURE is how much of a longer option must be there to be it.
@(private)
OPTION_SURE :: 1024

@(private)
_cmd_answer :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	fields := strings.fields(arguments, context.temp_allocator)
	number, choice := 0, 0
	if len(fields) == 2 {
		number, _ = strconv.parse_int(fields[0], 10)
		choice, _ = strconv.parse_int(fields[1], 10)
	}
	if number <= 0 || choice <= 0 {
		editor.fail(e, "Usage: agent-answer <question> <option>")
		return
	}
	for q, i in a.questions do if q.number == number {
		if q.document == 0 {
			editor.fail(e, "Look at question %d first: Ctrl-g p", number)
			return
		}
		if choice > len(q.options) {
			editor.fail(e, "Question %d has no option %d", number, choice)
			return
		}
		ordered_remove(&a.questions, i)
		option := q.options[choice - 1]
		t := q.talk
		_put_line(t, "? question %d: %s", number, option.line)
		if q.file != nil {
			_file_answered(t, q.file, option.id == WRITE)
			q.file = nil
		} else {
			_reply(t, q.id, fmt.tprintf(`{{"outcome":{{"outcome":"selected","optionId":"%s"}}}}`, rpc.escape(option.id)))
		}
		if e.current.id == q.document do a.closing = q.document
		editor.say(e, "Answered: %s", option.line)
		_free_question(q)
		_tell(t)
		return
	}
	editor.fail(e, "Question %d is over", number)
}

@(private)
_free_question :: proc(q: ^Question) {
	if q.file != nil do _free_file(q.file)
	delete(q.id)
	delete(q.title)
	delete(q.text)
	for option in q.options {
		delete(option.id)
		delete(option.line)
	}
	delete(q.options)
	free(q)
}

// _end_questions says no to all that t asks.
@(private)
_end_questions :: proc(t: ^Talk, why: string) {
	for i := 0; i < len(t.a.questions); {
		if t.a.questions[i].talk == t do _end_question(t.a, i, why)
		else do i += 1
	}
}

@(private)
_end_question :: proc(a: ^Agent, index: int, why: string) {
	q := a.questions[index]
	ordered_remove(&a.questions, index)
	_put_line(q.talk, "? question %d: not allowed, %s", q.number, why)
	if q.file != nil do _refuse(q.talk, q.file.id, CANCELLED, "not allowed")
	else do _reply(q.talk, q.id, CANCELLED_OUTCOME)
	if d := editor.document_of_id(a.e, q.document); d != nil {
		editor.append_text(a.e, d, fmt.tprintf("\nThis question is over: %s. Nothing was allowed.\n", why))
	}
	_free_question(q)
}

// _withdraw is for a request that the agent takes back.
@(private)
_withdraw :: proc(t: ^Talk, id: string) {
	for q, i in t.a.questions do if q.talk == t && (q.id == id || q.file != nil && q.file.id == id) {
		_end_question(t.a, i, "the agent took it back")
		_tell(t)
		return
	}
}

// _remind keeps an open question in the message line while nothing else is
// said there.
@(private)
_remind :: proc(a: ^Agent) {
	e := a.e
	if len(a.questions) == 0 || e.message.text != "" || e.prompt.active || e.consent.active do return
	for q in a.questions do if q.document != 0 && q.document == e.current.id do return
	q := a.questions[0]
	editor.say(e, "%s asks: %s (Ctrl-g p)", q.talk.name, q.title)
}
