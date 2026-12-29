package agent_tests

import "core:strings"
import "core:testing"

@(test)
an_agent_tells_more_than_its_answer :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-tells", `
def text(words): return {"type": "text", "text": words}
def turn(what):
    if what == "usage":
        update("usage_update", used=50, size=200, cost={"amount": 0.128, "currency": "USD"})
    if what == "empty":
        update("usage_update", used=5, size=0)
    if what == "notice":
        update("notice", severity="info", title="Slow\u202e", description="many\nask")
        update("notice", severity="error", title="Broken")
    if what == "plan":
        for _ in range(2): update("plan_update", plan={"type": "items", "planId": "a", "entries": [{"content": "look", "status": "completed", "priority": "low"}, {"content": "do", "status": "pending", "priority": "low"}]})
        update("plan_update", plan={"type": "markdown", "planId": "a", "content": "first\nthen"})
        update("plan_update", plan={"type": "_new", "planId": "a"})
        update("plan_removed", planId="a"); update("plan_removed", planId="a")
    if what == "shorten":
        update("compaction_update", compactionId="1", status="in_progress", summary=[text("lost")])
        update("compaction_update", compactionId="1", status="in_progress", summary=None)
        update("compaction_summary_chunk", compactionId="1", content=text("it was "))
        update("compaction_summary_chunk", compactionId="1", content=text("about a"))
        for _ in range(2): update("compaction_update", compactionId="1", status="completed")
        update("compaction_update", compactionId="2", status="failed", error="no room")
        update("compaction_update", compactionId="3", status="cancelled")
    if what == "late":
        send({"id": m["id"], "result": {"stopReason": "end_turn"}})
        until("go"); update("notice", severity="warning", title="Later")
        m["id"] = 999
    say("done\n")
    return "end_turn"
`)
	defer end(&s)
	d :: proc(s: ^Stage) -> string {return words(talk(s))}
	say(&s, "usage")
	over(&s)
	testing.expect_value(t, talk(&s).traits[0], "25% full · 0.13 USD")
	say(&s, "empty")
	over(&s)
	testing.expect_value(t, talk(&s).traits[0], "")
	say(&s, "notice")
	over(&s)
	has(&s, d(&s), "[Slow<U+202E>: many ask]\n[Broken]\n")
	say(&s, "plan")
	over(&s)
	has(&s, d(&s), "plan:\n  [x] look\n  [ ] do\nplan:\n  first\n  then\n[the plan was dropped]\n")
	testing.expect_value(t, strings.count(d(&s), "dropped"), 1)
	say(&s, "shorten")
	over(&s)
	has(&s, d(&s), "[demo shortens what it knows of the conversation]\n[it goes on with a summary]\n  it was about a\n[demo shortens")
	has(&s, d(&s), "[that failed: no room]\n")
	has(&s, d(&s), "[that was stopped]\n")
	has_not(&s, d(&s), "lost")
	// Between turns there is only the message line: below is the prompt.
	say(&s, "late")
	over(&s)
	tell(&s, "go")
	till_says(&s, "demo: Later")
	has_not(&s, d(&s), "Later")
}
