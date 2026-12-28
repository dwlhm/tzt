package lsp_tests

// Servers that misbehave: slow, garbled, dying, or deaf to being stopped.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:testkit"

@(private = "file")
SERVER :: `import json, signal, sys, time
kind = sys.argv[1]
if kind == "deaf":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
out = sys.stdout.buffer
def frame(msg):
    body = json.dumps(msg).encode()
    return b"content-length: %d\r\nContent-Type: x\r\n\r\n" % len(body) + body
def recv():
    size = 0
    while True:
        line = sys.stdin.buffer.readline()
        if not line: sys.exit(0)
        if line == b"\r\n": break
        if line.lower().startswith(b"content-length:"): size = int(line.split(b":")[1])
    return json.loads(sys.stdin.buffer.read(size))
print("noise on stderr", file=sys.stderr, flush=True)
while True:
    m = recv()
    if m.get("method") == "initialize":
        if kind == "garbage":
            out.write(b"x" * 20000); out.flush(); time.sleep(60)
        out.write(frame({"id": m["id"], "result": {"capabilities": {}}})); out.flush()
    if m.get("method") == "textDocument/didOpen":
        if kind == "dies": sys.exit(3)
        uri = m["params"]["textDocument"]["uri"]
        text = "é" * 40000
        raw = b"".join(frame({"method": "textDocument/publishDiagnostics", "params": {"uri": uri, "diagnostics": [
            {"range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 3}}, "message": "%d %s" % (i, text)}]}})
            for i in range(3))
        # Cut anywhere: inside a header, inside a character.
        for at in range(0, len(raw), 9973):
            out.write(raw[at:at + 9973]); out.flush()
`

@(private = "file")
start :: proc(t: ^testing.T, k: ^testkit.Kit, dir, kind: string) {
	testkit.write(t, dir, "server.py", SERVER)
	testkit.write(t, dir, "a.odin", "one\ntwo\n")
	testkit.start(k)
	testkit.open(k, fmt.tprintf("%s/a.odin", dir))
	testkit.send(k, fmt.tprintf(":lsp python3 %s/server.py %s\r", dir, kind))
}

@(private = "file")
last_note :: proc(k: ^testkit.Kit) -> bool {
	for layer in k.e.current.notes do if len(layer.notes) > 0 && strings.contains(layer.notes[0].text, "2 é") do return true
	return false
}

@(private = "file")
no_jobs :: proc(k: ^testkit.Kit) -> bool {
	return k.e.jobs.running == 0
}

@(test)
messages_cut_in_pieces_are_put_together :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-pieces")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir, "pieces")
	defer testkit.stop(&k)
	testing.expect(t, testkit.wait_until(&k, last_note), "all three messages arrive, the last one counts")
	testkit.send(&k, ":lsp-stop\r")
	testing.expect_value(t, k.e.message.text, "LSP stopped")

	// It can start again right away, while the old one is still ending.
	testkit.send(&k, fmt.tprintf(":lsp python3 %s/server.py pieces\r", dir))
	testing.expect(t, testkit.wait_until(&k, last_note))
	testkit.send(&k, ":lsp-stop\r")
}

@(test)
a_server_that_dies_or_talks_nonsense_is_gone :: proc(t: ^testing.T) {
	for kind in ([]string{"dies", "garbage"}) {
		dir := testkit.scratch(t, fmt.tprintf("lsp-%s", kind))
		defer testkit.discard(dir)
		k: testkit.Kit
		start(t, &k, dir, kind)
		defer testkit.stop(&k)
		testing.expect(t, testkit.wait_until(&k, no_jobs), kind)
		testkit.press(&k, "ix\x1b:lsp-hover\r")
		testing.expect_value(t, k.e.message.text, "LSP is not ready (run :lsp)")
		testing.expect_value(t, testkit.text(&k), "xone\ntwo\n")
	}
}

@(test)
stopping_a_deaf_server_does_not_hold_up_the_editor :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-deaf")
	defer testkit.discard(dir)
	k: testkit.Kit
	start(t, &k, dir, "deaf")
	defer testkit.stop(&k)
	testing.expect(t, testkit.wait_until(&k, last_note))
	begin := time.tick_now()
	testkit.send(&k, ":lsp-stop\r")
	testing.expect(t, time.tick_since(begin) < 100 * time.Millisecond)
	testing.expect(t, k.e.jobs.running > 0, "it is still being ended")
	testkit.send(&k, "ix\x1b")
	testing.expect_value(t, testkit.text(&k), "xone\ntwo\n")
	testing.expect(t, testkit.wait_until(&k, no_jobs), "by force in the end")
}
