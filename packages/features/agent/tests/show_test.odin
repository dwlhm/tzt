package agent_tests

import "core:math/rand"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
SCRIPT :: `
def tool(id, title, kind, status, *lines):
    update("tool_call", toolCallId=id, title=title, kind=kind, status="pending", locations=[{"path": "/w/" + id}])
    return lambda: update("tool_call_update", toolCallId=id, status=status, content=[{"type": "content", "content": {"type": "text", "text": "\n".join(lines)}}])
def turn(text):
    say("look first\nthen more\n", "agent_thought_chunk")
    tool("1", "Read a", "read", "completed", "one", "two", "three")()
    tool("2", "Run tests", "execute", "failed", "boom", "bad")()
    b, c = tool("3", "Find b", "search", "completed", "hit"), tool("4", "Get c", "other", "completed")
    b(); c()
    update("plan", entries=[{"content": "look", "status": "completed"}, {"content": "do", "status": "pending"}])
    say("## Head\n\nA **word** and [a link](x.md).\n\n=== you ===\n\n(thinking) no\n\n| a | b |\n|---|---|\n| 1 | 2 |\n")
    return "max_tokens"
`

@(private = "file")
screen :: proc(s: ^Stage) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< s.e.display.rows - 2 {
		strings.write_string(&b, testkit.row(&s.k, i))
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private = "file")
answered :: proc(t: ^testing.T, s: ^Stage, name: string) {
	begin(t, s, name, SCRIPT)
	editor.set_size(&s.e, 70, 60)
	say(s, "**hello**")
	over(s)
	testkit.send(&s.k, "gg")
}

@(test)
a_conversation_has_a_form :: proc(t: ^testing.T) {
	s: Stage
	answered(t, &s, "agent-form")
	defer end(&s)
	text := words(talk(&s))
	got := screen(&s)
	has(&s, got, "\n━━ 🧑 you ━━━━")
	has(&s, got, "\n  hello\n")
	has(&s, got, "\n━━ 🤖 demo ━━━━")
	has(&s, got, " s ━━\n")
	has(&s, got, "\n  💭 look first  ··· 1 line\n")
	has(&s, got, "\n  📖 Read a ✓  ··· 5 lines\n")
	has(&s, got, "\n  🔧 Run tests ✗ failed\n    /w/2:1\n  ✗ Run tests\n  │ boom\n  │ bad\n")
	has(&s, got, "\n  🔍 Find b ✓  ··· 1 line\n  🔹 other: Get c ✓  ··· 1 line\n  ✓ Find b  ··· 1 line\n  ✓ Get c\n")
	has(&s, got, "\n  📋 Plan\n    ☑ look\n    ☐ do\n")
	has(&s, got, "\n  Head\n  ─────")
	has(&s, got, "\n  A word and a link.\n")
	has(&s, got, "\n  ┌───┬───┐\n  │ a │ b │\n  ├───┼───┤\n  │ 1 │ 2 │\n  └───┴───┘\n")
	has(&s, got, "\n  🛑 stopped: max_tokens\n")
	// What the agent says cannot pass for somebody else.
	has(&s, got, "\n  === you ===\n\n  (thinking) no\n")
	testing.expect_value(t, strings.count(got, "🧑 you"), 2)
	testing.expect_value(t, words(talk(&s)), text)

	testkit.send(&s, ":set emoji off\r")
	got = screen(&s)
	has(&s, got, "\n━━ ● you ━━━━")
	has(&s, got, "\n━━ ◆ demo ━━━━")
	has(&s, got, "\n  ▤ Read a ✓")
	has_not(&s, got, "📖")
}

@(test)
pictures_of_the_agent_get_an_address :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-pictures", `
def image(data): return {"type": "image", "mimeType": "image/png", "data": data}
def turn(text):
    say("look:")
    update("agent_message_chunk", content=image("aGVsbG8="))
    update("agent_message_chunk", content=image("not base64!"))
    say("\nand ![a file](x.png)")
    update("tool_call", toolCallId="1", title="Read x.png", kind="read", status="pending")
    update("tool_call_update", toolCallId="1", status="completed", content=[
        {"type": "content", "content": {"type": "text", "text": "words"}},
        {"type": "content", "content": image("d29ybGQ=")}, {"type": "content", "content": image("aGVsbG8=")}])
    return "end_turn"
`)
	defer end(&s)
	editor.set_size(&s.e, 70, 80)
	say(&s, "go")
	over(&s)
	text := words(talk(&s))
	has(&s, text, "look:\n\n![image](picture:1)\n\n[image]\nand ![a file](x.png)")
	has(&s, text, "* completed: Read x.png\n  words\n  ![image](picture:2)\n  ![image](picture:1)\n")
	testkit.send(&s.k, "gg")
	// The result stays open, and a program that is not tzt reads no pictures.
	till_true(&s, proc(s: ^Stage, text: string) -> bool {return strings.contains(screen(s), text)},
		"\n    words\n    ▣ image · pictures are not read here\n    ▣ image · pictures are not read here\n")
	testing.expect_value(t, len(s.k.features.images.kept), 2)
}

@(test)
output_folds_and_opens :: proc(t: ^testing.T) {
	s: Stage
	answered(t, &s, "agent-fold")
	defer end(&s)
	has_not(&s, screen(&s), "three")
	testkit.send(&s, "/Read a\rza")
	got := screen(&s)
	has(&s, got, "\n  📖 Read a ✓\n    /w/1:1\n  ✓ Read a\n    one\n    two\n    three\n")
	testkit.send(&s, "za")
	has_not(&s, screen(&s), "three")
	// A search opens what it finds, and an open one stays so.
	testkit.send(&s, "/three\r")
	has(&s, screen(&s), "    three\n")
	testkit.send(&s, "za")
	has_not(&s, screen(&s), "three")
	testkit.send(&s, "/boom\rza")
	has_not(&s, screen(&s), "boom")
	// What was said is no block.
	testkit.send(&s, "/Head\rza")
	has(&s, s.e.message.text, "No block")
}

// Whatever is done, the history stays as it is, also what looks like a marker
// in it, and the prompt below it still goes out.
@(test)
history_cannot_be_edited :: proc(t: ^testing.T) {
	s: Stage
	answered(t, &s, "agent-history")
	defer end(&s)
	d := talk(&s)
	history := words(d)[:d.draft]
	testing.expect(t, strings.has_suffix(history, "\n=== you ===\n"), history)

	KEYS := []string{"dd", "dj", "d2k", "x", "J", "p", "P", "yyp", "Onew\x1b", "o# x\x1b", "u", "u", "\x12", "dG", "gg", "G", "jjj", "kkk", "5j", "za", "zR", "i|\x1b", "~", "ggdG"}
	for _ in 0 ..< 400 {
		testkit.send(&s, rand.choice(KEYS))
		editor.draw(&s.e)
	}
	testing.expect_value(t, words(d)[:d.draft], history)
	testkit.send(&s, "\x1b")
	editor.move(d, d.draft)
	testkit.send(&s, "dGiagain\x1b:w\r")
	till_true(&s, proc(s: ^Stage, text: string) -> bool {return strings.contains(logged(s), text)}, `"text": "again"`)
	over(&s)
	testkit.send(&s, "gg")
	has(&s, screen(&s), "\n  📖 Read a ✓  ··· 5 lines\n")
}

// A line that grows is shown as it will be, not first with its marks.
@(test)
an_answer_does_not_flicker :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-grow", `
def turn(text):
    say("some **bold** and"); until("go"); say(" more"); until("end")
    return "end_turn"
`)
	defer end(&s)
	say(&s, "go")
	till(&s, "bold** and")
	has(&s, screen(&s), "\n  some bold and\n")
	tell(&s, "go")
	till(&s, "more")
	has(&s, screen(&s), "\n  some bold and more\n")
	tell(&s, "end")
	over(&s)
}
