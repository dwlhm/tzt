package agent

// What an agent tells beside its answer: how full its memory is, notices, plans
// with a name, and that it shortens what it knows of the conversation.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "tzt:editor"
import "tzt:rpc"

// Compaction is the one that was told of last.
@(private)
Compaction :: struct {
	id:      string,
	summary: strings.Builder,
	over:    bool,
}

@(private)
_free_compaction :: proc(c: ^Compaction) {
	delete(c.id)
	strings.builder_destroy(&c.summary)
	c^ = {}
}

// _learn_usage keeps what the status line shows: how much of what the agent can
// remember is used, and what the session has cost.
@(private)
_learn_usage :: proc(t: ^Talk, update: json.Object) {
	used, size := rpc.integer(update["used"]), rpc.integer(update["size"])
	b := strings.builder_make(context.temp_allocator)
	if size > 0 && used >= 0 do fmt.sbprintf(&b, "%d%% full", used * 100 / size)
	cost, _ := update["cost"].(json.Object)
	if amount, given := _limit(cost, "amount").?; given {
		currency := _clone_visible(rpc.one_line(_text_of(cost, "currency").? or_else ""), context.temp_allocator)
		fmt.sbprintf(&b, "%s%.2f %s", " · " if strings.builder_len(b) > 0 else "", amount, currency)
	}
	delete(t.usage)
	t.usage = strings.clone(strings.trim_space(strings.to_string(b)))
	_show_settings(t)
}

@(private)
_tell_notice :: proc(t: ^Talk, update: json.Object) {
	title, about := _read_line(update, "title"), _read_line(update, "description")
	defer {
		delete(title)
		delete(about)
	}
	text := fmt.tprintf("%s%s%s", title, ": " if about != "" else "", about)
	bad := (_text_of(update, "severity").? or_else "") == "error"
	if t.child != nil || _occupied(t) do _put_note(t, .Trouble if bad else .Note, "[%s]", text)
	else if bad do editor.fail(t.a.e, "%s: %s", t.name, text)
	else do editor.say(t.a.e, "%s: %s", t.name, text)
}

// Plan is one that the agent has now. Agents with only one give it no id.
@(private)
Plan :: struct {
	id, text: string,
	told:     bool, // in this turn
}

@(private)
_free_plans :: proc(t: ^Talk) {
	for plan in t.plans {
		delete(plan.id)
		delete(plan.text)
	}
	clear(&t.plans)
}

// _tell_named_plan is for a plan with an id. Only the content differs from the
// older one.
@(private)
_tell_named_plan :: proc(t: ^Talk, update: json.Object) {
	plan, _ := update["plan"].(json.Object)
	id := _text_of(plan, "planId").? or_else ""
	switch type, _ := plan["type"].(json.String); type {
	case "items":
		_put_plan(t, id, _plan_items(plan))
	case "markdown":
		content, _ := plan["content"].(json.String)
		text := _clone_visible(content, context.temp_allocator)
		if path, ok := _text_of(plan, "path").?; ok && path != "" {
			text = fmt.tprintf("%s:1\n%s", _clone_visible(rpc.one_line(path), context.temp_allocator), text)
		}
		_put_plan(t, id, text)
	}
}

// _plan_items returns the steps of a plan, one on each line.
@(private)
_plan_items :: proc(plan: json.Object) -> string {
	b := strings.builder_make(context.temp_allocator)
	entries, _ := plan["entries"].(json.Array)
	for item in entries {
		entry, _ := item.(json.Object)
		content, _ := entry["content"].(json.String)
		box := " "
		switch status, _ := entry["status"].(json.String); status {
		case "completed": box = "x"
		case "in_progress": box = ">"
		}
		fmt.sbprintf(&b, "[%s] %s\n", box, _clone_visible(rpc.one_line(content), context.temp_allocator))
	}
	return strings.to_string(b)
}

// _put_plan shows a plan as it is now, unless it is there already.
@(private)
_put_plan :: proc(t: ^Talk, id, text: string) {
	at := -1
	for plan, i in t.plans do if plan.id == id do at = i
	if text == "" {
		if at >= 0 do _drop_plan(t, id)
		return
	}
	if at < 0 {
		at = len(t.plans)
		append(&t.plans, Plan{id = strings.clone(id)})
	}
	plan := &t.plans[at]
	if plan.told && plan.text == text do return
	delete(plan.text)
	plan.text, plan.told = strings.clone(text), true
	_speak(t, .Work)
	_put_line(t, PLAN)
	_put_indented(t, text)
}

@(private)
_drop_plan :: proc(t: ^Talk, id: string) {
	for plan, i in t.plans do if plan.id == id {
		delete(plan.id)
		delete(plan.text)
		ordered_remove(&t.plans, i)
		_speak(t, .Work)
		_put_note(t, .Note, "[the plan was dropped]")
		return
	}
}

@(private)
_compaction_of :: proc(t: ^Talk, update: json.Object) -> ^Compaction {
	id := _text_of(update, "compactionId").? or_else ""
	c := &t.shortened
	if c.id != id || id == "" {
		_free_compaction(c)
		c.id = strings.clone(id)
		_put_note(t, .Note, "[%s shortens what it knows of the conversation]", t.name)
	}
	return c
}

@(private)
_tell_compaction :: proc(t: ^Talk, update: json.Object) {
	c := _compaction_of(t, update)
	if c.over do return
	if summary, told := update["summary"]; told { // null and [] clear it
		strings.builder_reset(&c.summary)
		blocks, _ := summary.(json.Array)
		for block in blocks do strings.write_string(&c.summary, _block_text(block))
	}
	c.over = true
	switch status := _text_of(update, "status").? or_else ""; status {
	case "completed":
		_put_note(t, .Note, "[it goes on with a summary]")
		_put_indented(t, _clone_visible(strings.to_string(c.summary), context.temp_allocator))
	case "failed":
		why := _read_line(update, "error")
		defer delete(why)
		_put_note(t, .Trouble, "[that failed%s%s]", ": " if why != "" else "", why)
	case "cancelled":
		_put_note(t, .Stop, "[that was stopped]")
	case:
		c.over = false
	}
}

@(private)
_add_summary :: proc(t: ^Talk, update: json.Object) {
	c := _compaction_of(t, update)
	if !c.over do strings.write_string(&c.summary, _block_text(update["content"]))
}
