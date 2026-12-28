package lsp_tests

// A language server that does what a test tells it to. What it is told is
// written down, one message on a line, so tests can look at that too.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private)
FAKE :: `import json, os, sys, time
from urllib.parse import quote, unquote
here = os.path.dirname(os.path.abspath(__file__))
name, root = sys.argv[1], "?"
out = sys.stdout.buffer
def send(m):
    body = json.dumps({"jsonrpc": "2.0", **m}).encode()
    out.write(b"Content-Length: %d\r\n\r\n" % len(body) + body); out.flush()
def recv():
    size = 0
    while True:
        line = sys.stdin.buffer.readline()
        if not line: sys.exit(0)
        if line == b"\r\n": break
        if line.lower().startswith(b"content-length:"): size = int(line.split(b":")[1])
    return json.loads(sys.stdin.buffer.read(size))
def log(what, about):
    with open(f"{here}/{name}.log", "a") as f: f.write(f"{root} {what} {json.dumps(about)}\n")
def span(line, a, b=None): return {"start": {"line": line, "character": a}, "end": {"line": line, "character": a if b is None else b}}
def uri(path): return "file://" + quote(path if path.startswith("/") else f"{here}/{path}")
def place(path, line, a=0, b=1): return {"uri": uri(path), "range": span(line, a, b)}
def problem(line, a, b, message, severity=1): return {"range": span(line, a, b), "severity": severity, "message": message}
def report(where, *problems, version=None):
    send({"method": "textDocument/publishDiagnostics", "params": {"uri": where, "diagnostics": problems, **({"version": version} if version else {})}})
KEEP = object()     # says: this answer comes later, or never
capabilities, answers, position = {}, {}, None
def told(method, params): pass
exec(open(f"{here}/{name}.py").read())
while True:
    m = recv()
    method, params = m.get("method"), m.get("params")
    if method == "initialize": root = os.path.basename(unquote(params["rootUri"]))
    if method is None:
        log("answer", m)
    elif "id" not in m:
        log(method, params)
        told(method, params)
    else:
        log(method, params)
        this = m["id"]
        if method == "initialize" and method not in answers: result = {"capabilities": capabilities}
        elif method in answers: result = answers[method](params)
        else: send({"id": this, "error": {"code": -32601, "message": "not in the script"}}); continue
        if isinstance(result, Exception): send({"id": this, "error": {"code": -32000, "message": str(result)}})
        elif result is not KEEP: send({"id": this, "result": result})
`

// serve writes the server called name, and returns the command that runs it.
@(private)
serve :: proc(t: ^testing.T, dir, name, script: string) -> string {
	testkit.write(t, dir, "fake_server.py", FAKE)
	testkit.write(t, dir, fmt.tprintf("%s.py", name), script)
	return fmt.tprintf("python3 %s/fake_server.py %s", dir, name)
}

// wait lets everything go on until done says so, however long the server
// takes, but not for ever.
@(private)
wait :: proc(k: ^testkit.Kit, done: proc(k: ^testkit.Kit, want: string) -> bool, want: string, limit := 30 * time.Second) -> bool {
	begin := time.tick_now()
	for !done(k, want) {
		if time.tick_since(begin) > limit do return false
		time.sleep(time.Millisecond)
		editor.collect(&k.e)
		editor.tick(&k.e)
	}
	return true
}

@(private)
says :: proc(k: ^testkit.Kit, want: string) -> bool {
	return strings.contains(k.e.message.text, want)
}

@(private)
shows :: proc(k: ^testkit.Kit, path: string) -> bool {
	return k.e.current.path == path
}

@(private)
hints :: proc(k: ^testkit.Kit, want: string) -> bool {
	return k.e.hint.active == (want != "") && strings.contains(k.e.hint.text, want)
}

@(private)
notes :: proc(k: ^testkit.Kit, want: string) -> bool {
	for layer in k.e.current.notes {
		if layer.version == k.e.current.version do for note in layer.notes do if strings.contains(note.text, want) do return true
	}
	return false
}

@(private)
has_no_notes :: proc(k: ^testkit.Kit, _: string) -> bool {
	return len(k.e.current.notes) == 0
}

// logged tells whether the server of a log, "dir/name", was told want.
@(private)
logged :: proc(_: ^testkit.Kit, want: string) -> bool {
	log, _, line := strings.partition(want, "\n")
	slash := strings.last_index_byte(log, '/')
	return strings.contains(testkit.content(log[:slash], fmt.tprintf("%s.log", log[slash + 1:])), line)
}

@(private)
in_log :: proc(dir, name, line: string) -> string {
	return fmt.tprintf("%s/%s\n%s", dir, name, line)
}

@(private)
expect_message :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
	testing.expectf(t, wait(k, says, want), "%q is said, not %q", want, k.e.message.text, loc = loc)
}

// cursor returns the line and the byte in it, from 0.
@(private)
cursor :: proc(k: ^testkit.Kit) -> [2]int {
	d := k.e.current
	line := rope.line_of(d.text, d.view.cursor)
	return {line, d.view.cursor - rope.line_start(d.text, line)}
}

// open_with starts an editor on file, with a server for it that is ready.
@(private)
open_with :: proc(t: ^testing.T, k: ^testkit.Kit, dir, file, script: string, loc := #caller_location) {
	command := serve(t, dir, "fake", script)
	testkit.start(k)
	testkit.open(k, fmt.tprintf("%s/%s", dir, file))
	testkit.send(k, fmt.tprintf(":lsp %s\r", command))
	testing.expect(t, wait(k, logged, in_log(dir, "fake", "initialized")), "the server is ready", loc = loc)
}

// close_with stops the servers, which would keep the editor waiting.
@(private)
close_with :: proc(k: ^testkit.Kit) {
	testkit.send(k, "\x1b\x1b:lsp-stop!\r")
	testkit.stop(k)
}
