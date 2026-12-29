package agent_tests

// An agent that does what a test tells it to. What it is told is written down,
// one message on a line, so tests can look at that too.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private)
FAKE :: `import json, os, sys, time
here = os.path.dirname(os.path.abspath(__file__))
work = os.getcwd()
count, cancelled = 0, False
version, methods, login = 1, [], None
def log(what, about):
    with open(f"{here}/log", "a") as f: f.write(f"{what} {json.dumps(about, ensure_ascii=False)}\n")
def send(m):
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", **m}) + "\n"); sys.stdout.flush()
def recv():
    line = sys.stdin.readline()
    if not line: log("end", None); sys.exit(0)
    return json.loads(line)
def ask(method, **params):
    global count, cancelled
    count += 1
    this = f"q{count}"
    send({"id": this, "method": method, "params": {"sessionId": "s1", **params}})
    while True:
        m = recv()
        if m.get("method") == "session/cancel": cancelled = True; log("session/cancel", m["params"])
        elif m.get("id") == this:
            log("answer", m.get("result", m.get("error")))
            return m.get("result")
def of(session, what, **more): send({"method": "session/update", "params": {"sessionId": session, "update": {"sessionUpdate": what, **more}}})
def update(what, **more): of("s1", what, **more)
def say(text, kind="agent_message_chunk"): update(kind, content={"type": "text", "text": text})
def permit(call, *names): return ask("session/request_permission", toolCall=call, options=[{"optionId": n, "name": n.title(), "kind": n} for n in names])
def read(path, **more): return ask("fs/read_text_file", path=f"{work}/{path}", **more)
def write(path, text): return ask("fs/write_text_file", path=f"{work}/{path}", content=text)
def until(name):
    end = time.time() + 20
    while not os.path.exists(f"{here}/{name}") and time.time() < end: time.sleep(0.005)
def until_cancel():
    m = recv(); log(m.get("method"), m.get("params"))
def put(path, text, mode="w"):
    with open(f"{work}/{path}", mode) as f: f.write(text)
def turn(text): return "end_turn"
offer, able = {}, {}
def opened(): pass
def other(method, params): return {}
exec(open(f"{here}/script.py").read())
while True:
    m = recv()
    method = m.get("method")
    log(method, m.get("params"))
    if method == "initialize": send({"id": m["id"], "result": {"protocolVersion": version, "agentCapabilities": able, "authMethods": methods}})
    elif method == "authenticate": login = None; send({"id": m["id"], "result": {}})
    elif method == "session/new":
        if login: send({"id": m["id"], "error": {"code": -32000, "message": login}})
        else: send({"id": m["id"], "result": {"sessionId": "s1", **offer}}); opened()
    elif method in ("logout", "auth/status") or method and method.startswith("session/") and "id" in m and method != "session/prompt":
        result = other(method, m["params"])
        if isinstance(result, Exception): send({"id": m["id"], "error": {"code": -32602, "message": str(result)}})
        else: send({"id": m["id"], "result": result})
    elif method == "session/prompt":
        reason = turn(m["params"]["prompt"][0]["text"])
        if isinstance(reason, Exception): send({"id": m["id"], "error": {"code": -32603, "message": str(reason)}})
        else: send({"id": m["id"], "result": {"stopReason": reason}})
`

@(private)
Stage :: struct {
	using k: testkit.Kit,
	t:       ^testing.T,
	dir:     string, // the agent works here
	own:     string, // the files of the agent
	before:  string,
}

// begin starts an editor in a directory of its own, with an agent called demo.
@(private)
begin :: proc(t: ^testing.T, s: ^Stage, name, script: string, repository := true) {
	s.t = t
	s.own = testkit.scratch(t, fmt.tprintf("%s-own", name))
	s.dir = testkit.scratch(t, name) // last: its state directory counts
	s.before, _ = os.get_working_directory(context.temp_allocator)
	testing.expect(t, os.set_working_directory(s.dir) == nil)
	testkit.write(t, s.own, "fake.py", FAKE)
	testkit.write(t, s.own, "script.py", script)
	if repository do git(s, "init", "-q", "-b", "main")
	testkit.start(&s.k, 24, 100)
	editor.run(&s.e, "agent-config", fmt.tprintf("demo python3 %s/fake.py", s.own))
}

// end closes every conversation and expects that no agent is left.
@(private)
end :: proc(s: ^Stage) {
	for i := 0; i < len(s.e.documents); {
		if strings.has_prefix(s.e.documents[i].path, "agent://") && editor.close_document(&s.e, s.e.documents[i]) do continue
		i += 1
	}
	gone := testkit.wait_until(&s.k, proc(k: ^testkit.Kit) -> bool {return len(k.features.agent.links) == 0})
	testing.expect(s.t, gone, "an agent is left behind")
	if gone do testkit.stop(&s.k)
	os.set_working_directory(s.before)
	testkit.discard(s.dir)
	testkit.discard(s.own)
}

@(private)
git :: proc(s: ^Stage, arguments: ..string) -> string {
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, "git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "protocol.file.allow=always")
	append(&argv, ..arguments)
	result := disk.run_command(argv[:], s.dir)
	defer disk.free_process_result(&result)
	testing.expectf(s.t, result.ok && result.exit_code == 0, "git %v: %s", arguments, string(result.stderr))
	return strings.clone(string(result.stdout), context.temp_allocator)
}

@(private)
talk :: proc(s: ^Stage) -> ^editor.Document {
	return editor.find_document(&s.e, "agent://demo")
}

@(private)
words :: proc(d: ^editor.Document) -> string {
	if d == nil do return ""
	return string(rope.read(d.text, 0, make([]u8, rope.length(d.text), context.temp_allocator)))
}

// till lets everything go on until the conversation has text in it.
@(private)
till :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {return strings.contains(words(talk(s)), text)}, text, loc)
}

@(private)
till_says :: proc(s: ^Stage, text: string, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, text: string) -> bool {return strings.contains(s.e.message.text, text)}, text, loc)
}

@(private)
till_true :: proc(s: ^Stage, done: proc(s: ^Stage, text: string) -> bool, text: string, loc := #caller_location) -> bool {
	begin := time.tick_now()
	for !done(s, text) {
		if time.tick_since(begin) > 15 * time.Second {
			testing.expectf(s.t, false, "never came: %q\nmessage: %s\nconversation:\n%s", text, s.e.message.text, words(talk(s)), loc = loc)
			return false
		}
		time.sleep(time.Millisecond)
		editor.collect(&s.e)
		editor.tick(&s.e)
	}
	return true
}

// over waits until the turn is over and there is a prompt again.
@(private)
over :: proc(s: ^Stage, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, _: string) -> bool {
		return talk(s) != nil && !talk(s).saving && talk(s).notice == "" && strings.contains(words(talk(s)), "=== demo ===")
	}, "the next prompt", loc)
}

// till_ready waits until every agent has a session.
@(private)
till_ready :: proc(s: ^Stage, loc := #caller_location) -> bool {
	return till_true(s, proc(s: ^Stage, _: string) -> bool {
		for t in s.features.agent.talks do if t.state != .Ready do return false
		return len(s.features.agent.talks) > 0
	}, "a session", loc)
}

// say sends text to the agent as a person does.
@(private)
say :: proc(s: ^Stage, text: string) {
	testkit.send(&s.k, fmt.tprintf(":agent\rGo%s\x1b:w\r", text))
}

@(private)
has :: proc(s: ^Stage, text, part: string, loc := #caller_location) {
	testing.expectf(s.t, strings.contains(text, part), "no %q in:\n%s", part, text, loc = loc)
}

@(private)
has_not :: proc(s: ^Stage, text, part: string, loc := #caller_location) {
	testing.expectf(s.t, !strings.contains(text, part), "%q is in:\n%s", part, text, loc = loc)
}

@(private)
logged :: proc(s: ^Stage) -> string {
	return testkit.content(s.own, "log")
}

// tell makes the file that until in the script waits for.
@(private)
tell :: proc(s: ^Stage, name: string) {
	testkit.write(s.t, s.own, name, "")
}
