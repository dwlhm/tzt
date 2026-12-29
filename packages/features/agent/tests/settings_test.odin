package agent_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// The options depend on each other, as those of real agents do.
@(private = "file")
OPTIONS :: `
now = {"model": "big", "deep": "high", "how": "ask", "beep": True}
def options():
    deep = ["low", "high"] if now["model"] == "big" else ["low"]
    if now["deep"] not in deep: now["deep"] = "low"
    return {"configOptions": [
        {"id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": now["model"], "options": [{"group": "g", "name": "G", "options": [{"value": "big", "name": "Big One"}, {"value": "small", "name": "Sm\u202eall"}]}]},
        {"id": "deep", "name": "Thinking", "category": "thought_level", "type": "select", "currentValue": now["deep"], "options": [{"value": v, "name": v.title()} for v in deep]},
        {"id": "how", "name": "Mode", "category": "mode", "type": "select", "currentValue": now["how"], "options": [{"value": "ask", "name": "Ask", "description": "asks first"}, {"value": "auto", "name": "Auto"}, {"value": "broken", "name": "Broken"}]},
        {"id": "beep", "name": "Beep", "type": "boolean", "currentValue": now["beep"]},
        {"id": "odd", "name": "Odd", "type": "_new", "currentValue": 1}]}
offer = options()
def other(method, params):
    if params.get("value") == "broken": return Exception("not today")
    now[params["configId"]] = params["value"]
    return options()
def turn(text):
    if text == "die": sys.exit(1)
    if text == "switch": now["how"] = "auto"; update("current_mode_update", currentModeId="auto")
    return "end_turn"
`

@(private = "file")
status :: proc(s: ^Stage) -> string {
	return testkit.row(&s.k, s.e.display.rows - 2)
}

@(private = "file")
till_status :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {return strings.contains(status(s), text)}, text, loc)
}

@(test)
what_an_agent_offers_can_be_set :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-set", OPTIONS)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	d := talk(&s)
	testkit.send(&s, ":agent-set\r")
	has(&s, s.e.message.text, "not ready yet")
	till_ready(&s)
	has(&s, status(&s), "Big One · High · Ask")
	testing.expect_value(t, d.traits[1], "")

	// The menu: the cursor is on what is chosen, and Enter on a title does nothing.
	testkit.send(&s, "\x07m")
	testing.expect_value(t, s.e.current.path, "agent://demo/settings")
	text := testkit.text(&s)
	has(&s, text, "\nModel\n  ● Big One\n  ○ Sm<U+202E>all\n\nThinking\n  ○ Low\n  ● High\n\nMode\n  ● Ask     asks first\n  ○ Auto\n")
	has(&s, text, "\nBeep\n  ● On\n  ○ Off\n")
	has_not(&s, text, "Odd") // of a type that nobody knows
	testkit.send(&s, "k\r")
	testing.expect_value(t, strings.count(logged(&s), "session/set_config_option"), 0)
	testkit.send(&s, "gg/all\r\r")
	testing.expect_value(t, s.e.current.path, "agent://demo")
	till_status(&s, "Sm<U+202E>all · Low · Ask") // the other setting went with it
	has(&s, logged(&s), `session/set_config_option {"sessionId": "s1", "configId": "model", "value": "small"}`)

	// By name, by category, and what is not there.
	testkit.send(&s, ":agent-set thought_level high\r")
	has(&s, s.e.message.text, "Thinking has no high")
	testkit.send(&s, ":agent-set model big one\r")
	till_status(&s, "Big One · Low · Ask")
	testkit.send(&s, ":agent-set nothing x\r")
	has(&s, s.e.message.text, "It has model deep how")
	testkit.send(&s, ":agent-set how broken\r")
	till_says(&s, "not today")
	has(&s, status(&s), "Big One · Low · Ask") // it is what it was

	// A mode it did not start in stands out, whoever changed it.
	testkit.send(&s, ":agent-set mode auto\r")
	till_status(&s, "Big One · Low · Auto")
	testing.expect_value(t, d.traits[1], "· Auto")
	testkit.send(&s, ":agent-set mode ask\r")
	till_status(&s, "Low · Ask")
	testing.expect_value(t, d.traits[1], "")
	say(&s, "switch")
	over(&s)
	testing.expect_value(t, d.traits[1], "· Auto")
	has(&s, words(d), "[mode: auto]")

	testkit.send(&s, ":agent-set beep off\r")
	till_says(&s, "Beep is Off")
	has(&s, logged(&s), `{"sessionId": "s1", "configId": "beep", "type": "boolean", "value": false}`)
}

@(test)
what_was_chosen_outlives_the_agent :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-again", OPTIONS)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	testkit.send(&s, ":agent-set model small\r")
	till_status(&s, "Low · Ask")
	testkit.send(&s, ":agent-set how broken\r")
	till_says(&s, "not today") // so it is not asked for again
	say(&s, "die")
	till(&s, "demo is gone")
	over(&s)
	testing.expect_value(t, talk(&s).traits[0], "")
	say(&s, "hello")
	over(&s)
	log := logged(&s)
	again := strings.last_index(log, "session/new")
	set, sent := strings.last_index(log, "session/set_config_option"), strings.last_index(log, "session/prompt")
	testing.expect(t, again < set && set < sent, log)
	testing.expect_value(t, strings.count(log, `"broken"`), 1)
	till_status(&s, "Low · Ask")
}

@(test)
older_agents_have_modes_and_models :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-older", `
offer = {"modes": {"currentModeId": "a", "availableModes": [{"id": "a", "name": "First"}, {"id": "b", "name": "Second"}]}, "models": {"currentModelId": "m", "availableModels": [{"modelId": "m", "name": "Em"}, {"modelId": "n"}]}}
def turn(text): sys.exit(1)
`)
	defer end(&s)
	testkit.send(&s, ":agent\r")
	till_ready(&s)
	has(&s, status(&s), "Em · First")
	testkit.send(&s, ":agent-set mode second\r")
	till_status(&s, "Em · Second")
	testkit.send(&s, ":agent-set model n\r")
	till_status(&s, " n · Second")
	has(&s, logged(&s), `session/set_mode {"sessionId": "s1", "modeId": "b"}`)
	has(&s, logged(&s), `session/set_model {"sessionId": "s1", "modelId": "n"}`)

	// Both are chosen again at once, and each answer is for its own.
	say(&s, "die")
	till(&s, "demo is gone")
	over(&s)
	testkit.send(&s, ":agent\r")
	till_status(&s, " n · Second")
	testing.expect_value(t, strings.count(logged(&s), "session/set_"), 4)
}

@(test)
a_slash_offers_the_commands :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-slash", `
def orders(*names): update("available_commands_update", availableCommands=[{"name": n, "description": f"does {n}"} for n in names])
def opened(): until("go"); orders("compact", "plan", "explain", "two words", "")
def turn(text): orders("later"); return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.odin", "one\n")
	testkit.open(&s, "a.odin")
	testkit.send(&s, ":agent\r")
	d := talk(&s)
	offered :: proc(s: ^Stage) -> string {
		return strings.join(s.e.popup.items[:], "|", context.temp_allocator) if s.e.popup.active else ""
	}
	// Who was faster than the agent gets them once they are there.
	testkit.send(&s, "i/")
	testing.expect_value(t, offered(&s), "")
	tell(&s, "go")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return s.e.popup.active}, "the commands")
	testing.expect_value(t, offered(&s), "/compact   does compact|/plan      does plan|/explain   does explain")
	testkit.send(&s, "pla")
	testing.expect_value(t, offered(&s), "/plan      does plan|/explain   does explain")
	testkit.send(&s, "\x7f\x7f")
	testing.expect_value(t, offered(&s), "/plan      does plan|/compact   does compact|/explain   does explain")
	testkit.send(&s, "\x0e\r") // Ctrl-n, Enter
	testing.expect(t, strings.has_suffix(words(d), "a.odin:1\n\n/compact \n"), words(d))
	testing.expect_value(t, offered(&s), "")
	testkit.send(&s, "a/b /pl")
	testing.expect_value(t, offered(&s), "") // only the first word is a command

	// What is sent is what is shown: the command first.
	testkit.send(&s, "\x1b:w\r")
	over(&s)
	SENT :: "/compact a/b /pl"
	has(&s, logged(&s), fmt.tprintf(`"text": "%s\n\nOpen in the editor: a.odin:1"`, SENT))
	has(&s, words(d), fmt.tprintf("=== you ===\n%s\n\nOpen in the editor: a.odin:1\n\n=== demo ===", SENT))

	// A command without arguments goes alone, and new commands replace the old.
	editor.show(&s.e, editor.find_document(&s.e, fmt.tprintf("%s/a.odin", s.dir)))
	testkit.send(&s, ":agent\ri/")
	testing.expect_value(t, offered(&s), "/later   does later")
	testkit.send(&s, "\t\x1b:w\r")
	over(&s)
	has(&s, logged(&s), `"text": "/later"`)
}
