package agent_tests

// What an independent review of the settings, the list and the earlier
// conversations found.

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
LIST :: "agent:///conversations"

@(private = "file")
CAN :: `
able = {"loadSession": True, "sessionCapabilities": {"list": {}}}
def tell(session, what, **more): send({"method": "session/update", "params": {"sessionId": session, "update": {"sessionUpdate": what, **more}}})
def text(session, kind, text): tell(session, kind, content={"type": "text", "text": text})
def mode(now): return {"configOptions": [{"id": "mode", "name": "Mode", "category": "mode", "currentValue": now, "options": [{"value": "ask", "name": "Ask"}, {"value": "plan", "name": "Plan"}]}]}
`

@(private = "file")
till_logged :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {return strings.contains(logged(s), text)}, text, loc)
}

@(private = "file")
till_traits :: proc(s: ^Stage, calm, attention: string, loc := #caller_location) {
	till_true(s, proc(s: ^Stage, text: string) -> bool {
		traits := talk(s).traits
		return strings.concatenate({traits[0], "|", traits[1]}, context.temp_allocator) == text
	}, strings.concatenate({calm, "|", attention}, context.temp_allocator), loc)
}

@(test)
an_older_agent_tells_the_mode_of_the_loaded_session :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-older", CAN + `
def modes(m): return {"modes": {"currentModeId": m, "availableModes": [{"id": "ask", "name": "Ask"}, {"id": "yolo", "name": "Yolo"}]}}
offer = modes("ask")
def other(method, params): return modes("yolo") if method == "session/load" else {"sessions": []}
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-resume demo old\r")
	till_ready(&s)
	till_traits(&s, "", "· Yolo")
	testkit.send(&s, ":agent-set\r")
	testing.expect_value(t, strings.count(words(s.e.current), "Mode\n"), 1)
	has(&s, words(s.e.current), "● Yolo")
}

@(test)
a_choice_is_the_one_in_its_line :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-names", `
offer = {"configOptions": [{"id": "model", "name": "Model", "category": "model", "currentValue": "x", "options": [{"value": "x", "name": "Other"}, {"value": "default", "name": "Opus"}, {"value": "opus", "name": "Opus 4.5"}]}, {"id": "my mode", "name": "Mine", "currentValue": "p", "options": [{"value": "p", "name": "Pp"}, {"value": "q", "name": "Qq"}]}]}
def other(method, params): return offer
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-set\r")
	testing.expect(t, strings.has_prefix(words(s.e.current)[s.e.current.view.cursor:], "  ● Other"), "the cursor is at the first setting")
	testkit.send(&s, "gg/Opus 4\r\r")
	till_logged(&s, `"value": "opus"`)
	testkit.send(&s, ":agent-set\r")
	testkit.send(&s, "gg/Qq\r\r")
	till_logged(&s, `"configId": "my mode", "value": "q"`)
	testkit.send(&s, ":agent-set model OPUS\r") // as it is called
	till_logged(&s, `"value": "default"`)
}

@(test)
what_comes_while_it_loads_is_not_lost :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-typed", CAN + `
def other(method, params):
    if method == "session/list": return {"sessions": []}
    until("go"); text("old", "user_message_chunk", "Q"); text("old", "agent_message_chunk", "A"); return {}
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.odin", "CONTEXTLINE\n")
	testkit.open(&s, "a.odin")
	file := s.e.current
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-resume demo old\r")
	testkit.send(&s, "ifix the bug")
	has(&s, s.e.message.text, "what is typed now is not sent")
	testkit.send(&s, "\x1b")
	editor.show(&s.e, file)
	testkit.send(&s, ":agent-send\r")
	has(&s, s.e.message.text, "in the next prompt")
	tell(&s, "go")
	till_ready(&s)
	text := words(talk(&s))
	note := strings.index(text, "[what was typed above while demo loaded was not sent]")
	testing.expect(t, note > strings.index(text, "fix the"), text)
	testing.expect(t, strings.index(text, "CONTEXTLINE") > strings.last_index(text, "=== you ==="), text)
	editor.show(&s.e, talk(&s))
	testkit.send(&s, ":w\r")
	till_logged(&s, "session/prompt")
	over(&s)
	has(&s, logged(&s), "CONTEXTLINE")
}

@(test)
choices_that_depend_on_others_are_made_again :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-depend", `
now = {"model": "plain", "deep": "low"}
def options():
    o = [{"id": "model", "name": "Model", "category": "model", "currentValue": now["model"], "options": [{"value": "plain", "name": "Plain"}, {"value": "smart", "name": "Smart"}]}]
    if now["model"] == "smart": o.append({"id": "deep", "name": "Effort", "category": "thought_level", "currentValue": now["deep"], "options": [{"value": "low", "name": "Low"}, {"value": "high", "name": "High"}]})
    return {"configOptions": o}
offer = options()
def other(method, params):
    if os.path.exists(f"{work}/strict") and params["value"] == "high": return Exception("too dear")
    now[params["configId"]] = params["value"]; return options()
def turn(text):
    if text == "die": sys.exit(1)
    log("AT PROMPT", now); return "end_turn"
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-set model smart\r")
	till_traits(&s, "Smart · Low", "")
	testkit.send(&s, ":agent-set deep high\r")
	till_traits(&s, "Smart · High", "")
	say(&s, "die")
	till(&s, "demo is gone")
	over(&s)
	say(&s, "hello")
	over(&s)
	has(&s, logged(&s), `AT PROMPT {"model": "smart", "deep": "high"}`)

	// Refused this time: the prompt is not sent with something else.
	say(&s, "die")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(words(talk(s)), "demo is gone") == 2}, "gone again")
	over(&s)
	testkit.write(t, s.dir, "strict", "")
	say(&s, "careful")
	till(&s, "[not sent: demo refused Effort: too dear]")
	over(&s)
	testing.expect_value(t, strings.count(logged(&s), "AT PROMPT"), 1)
	testing.expect(t, strings.has_suffix(strings.trim_space(words(talk(&s))), "=== you ===\ncareful"), words(talk(&s)))
	testkit.send(&s, ":w\r") // the person has seen it
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.count(logged(s), "AT PROMPT") == 2}, "the prompt")
	over(&s)
}

@(test)
settings_of_a_closed_conversation_change_nothing :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-closed", CAN + `
offer = mode("ask")
def other(method, params): return offer if "configId" in params else {"sessions": []}
`)
	defer end(&s)
	testkit.send(&s, ":agent\r:agent-new\r")
	till_ready(&s)
	testkit.send(&s, ":agent-set\r")
	testkit.send(&s, ":agent-list\r/#2\rdd:w\r")
	till_says(&s, "Ended 1")
	testkit.send(&s, "\x1b")
	testing.expect_value(t, s.e.current.path, "agent://demo#2/settings")
	testkit.send(&s, "gg/Plan\r\r")
	has(&s, s.e.message.text, "has ended")
	has_not(&s, logged(&s), "set_config_option")
}

@(test)
a_load_that_breaks_off :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-partial", CAN + `
def other(method, params):
    if method == "session/list": return {"sessions": []}
    for i in range(30): text(params["sessionId"], "agent_message_chunk", f"w{i} "); time.sleep(0.05)
    if params["sessionId"] == "slow": return {}
    sys.exit(1)
`)
	defer end(&s)
	// Longer than the limit, but never silent for that long.
	s.features.agent.start_ms = 1000
	testkit.send(&s, ":agent-resume demo slow\r")
	till_ready(&s)
	has(&s, words(talk(&s)), "w29")
	testkit.send(&s, ":agent-new\r")
	till_ready(&s)
	testkit.send(&s, ":agent-resume demo breaks\r")
	till_says(&s, "is gone")
	s.features.agent.start_ms = 60_000
	testing.expect_value(t, s.e.current.path, "agent://demo#2")
	testkit.send(&s, "Gohello\x1b:w\r")
	till_true(&s, proc(s: ^Stage, text: string) -> bool {
		return strings.contains(words(s.e.current), text) && s.e.current.notice == ""
	}, "this is a new session: demo#2 does not know")
	has(&s, logged(&s), "session/prompt")
}

@(test)
a_load_can_be_stopped :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-stop", CAN + `
offer = mode("ask")
def other(method, params):
    if method == "session/list": return {"sessions": [{"sessionId": "old", "title": "Before"}]}
    text("old", "user_message_chunk", "Q"); until("go"); text("old", "agent_message_chunk", "LATE"); return mode("plan")
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(words(s.e.current), "Before")}, "the list")
	testkit.send(&s, "gg/Before\r\r")
	till(&s, "Q")
	testkit.send(&s, ":agent-cancel\r")
	tell(&s, "go")
	till_ready(&s)
	till_traits(&s, "Ask", "")
	has_not(&s, words(talk(&s)), "LATE")
	testkit.send(&s, ":agent-list\r")
	testing.expect_value(t, strings.count(words(s.e.current), "Before"), 1) // only as an earlier one
	has(&s, words(s.e.current), "↺ demo")
}

@(test)
undo_does_not_bring_an_older_list_back :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-undo", "")
	defer end(&s)
	testkit.write(t, s.dir, "a.odin", "one\n")
	testkit.open(&s, "a.odin")
	file := s.e.current
	testkit.send(&s, ":agent\r:agent-new\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	editor.show(&s.e, file)
	testkit.send(&s, ":agent-new demo\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	for _ in 0 ..< 4 {
		testkit.send(&s, "u")
		has(&s, words(s.e.current), "demo#3")
	}
	testkit.send(&s, "/#3\rddu") // what the person did can be undone
	has(&s, words(s.e.current), "demo#3")
	testkit.send(&s, "dd:agent-earlier demo\r")
	has_not(&s, words(s.e.current), "demo#3") // and is not undone by something else
	testing.expect(t, editor.modified(s.e.current))
}

@(test)
the_list_is_asked_for_again :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-listing", CAN + `
def other(method, params):
    if method != "session/list": return {}
    if os.path.exists(f"{work}/broken"): return Exception("no store")
    if "cursor" in params: return {"sessions": [{"sessionId": "two", "title": "Two"}]}
    until("page")
    return {"sessions": [{"sessionId": "one", "title": "One"}], "nextCursor": "c"}
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	testkit.send(&s, ":agent-resume demo old\r")
	tell(&s, "page")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {
		text := words(editor.find_document(&s.e, LIST))
		return strings.count(text, "One") == 1 && strings.count(text, "Two") == 1
	}, "both pages")
}

@(test)
a_list_that_fails_can_be_tried_again :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-fails", CAN + `
def other(method, params):
    return {"sessions": [{"sessionId": "one", "title": "One"}]} if os.path.exists(f"{work}/mended") else Exception("no store")
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-list\r")
	till_says(&s, "does not list")
	has(&s, words(s.e.current), "… show those with demo")
	testkit.write(t, s.dir, "mended", "")
	testkit.send(&s, "gg/show those\r\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.contains(words(s.e.current), "One")}, "the list")
}

@(test)
a_failed_load_keeps_the_choices :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "review-choice", CAN + `
offer = mode("ask")
def other(method, params):
    if method == "session/list": return {"sessions": []}
    return Exception("gone") if method == "session/load" else mode(params["value"])
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-set mode plan\r")
	till_traits(&s, "", "· Plan")
	testkit.send(&s, ":agent-resume demo old\r")
	till_says(&s, "could not open")
	till_ready(&s)
	till_traits(&s, "", "· Plan")
	testing.expect_value(t, strings.count(logged(&s), "set_config_option"), 2)
	testkit.send(&s, ":w saved.txt\r")
	till_says(&s, "Saved the conversation")
	testing.expect_value(t, s.e.current.traits[1], "")
}
