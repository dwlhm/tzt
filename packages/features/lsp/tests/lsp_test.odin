package lsp_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
MOCK_LSP :: `import json, sys

def send(msg):
    body = json.dumps(msg).encode("utf-8")
    sys.stdout.buffer.write(f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body)
    sys.stdout.buffer.flush()

def recv():
    headers = b""
    while not headers.endswith(b"\r\n\r\n"):
        b = sys.stdin.buffer.read(1)
        if not b:
            return None
        headers += b
    length = 0
    for line in headers.decode("ascii", "ignore").splitlines():
        if line.lower().startswith("content-length:"):
            length = int(line.split(":", 1)[1].strip())
    return json.loads(sys.stdin.buffer.read(length).decode("utf-8"))

while True:
    msg = recv()
    if msg is None:
        break
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {
            "definitionProvider": True, "hoverProvider": True, "documentFormattingProvider": True,
            "codeActionProvider": True, "completionProvider": {}, "renameProvider": True,
        }}})
    elif method == "textDocument/didOpen":
        uri = msg["params"]["textDocument"]["uri"]
        send({
            "jsonrpc": "2.0",
            "method": "textDocument/publishDiagnostics",
            "params": {
                "uri": uri,
                "diagnostics": [{
                    "range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 7}},
                    "severity": 1,
                    "message": "undefined symbol",
                }, {
                    "range": {"start": {"line": 1, "character": 8}, "end": {"line": 1, "character": 9}},
                    "severity": 2,
                    "message": "second on this line",
                }, {
                    "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 7}},
                    "severity": 2,
                    "message": "  odd name \n  more about it",
                }],
            },
        })
    elif method == "textDocument/definition":
        uri = msg["params"]["textDocument"]["uri"]
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "uri": uri,
                "range": {"start": {"line": 2, "character": 0}, "end": {"line": 2, "character": 4}},
            },
        })
    elif method == "textDocument/hover":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {"contents": {"kind": "plaintext", "value": "fn target() -> int"}},
        })
    elif method == "textDocument/formatting":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": [{
                "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 12}},
                "newText": "package main // fmt",
            }],
        })
    elif method == "textDocument/codeAction":
        uri = msg["params"]["textDocument"]["uri"]
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": [{
                "title": "Fix bad_sym",
                "edit": {
                    "changes": {
                        uri: [{
                            "range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 7}},
                            "newText": "good_sym",
                        }],
                    },
                },
            }],
        })
    elif method == "textDocument/completion":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {"items": [
                {"label": "target_one"},
                {"label": "target_two"},
            ]},
        })
    elif method == "textDocument/rename":
        uri = msg["params"]["textDocument"]["uri"]
        new_name = msg["params"]["newName"]
        if new_name == "multi_name":
            other_uri = uri.rsplit("/", 1)[0] + "/other.odin"
            send({
                "jsonrpc": "2.0",
                "id": mid,
                "result": {
                    "changes": {
                        uri: [{"range": {"start": {"line": 2, "character": 0}, "end": {"line": 2, "character": 6}}, "newText": new_name}],
                        other_uri: [{"range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 6}}, "newText": new_name}],
                    },
                },
            })
        else:
            send({
                "jsonrpc": "2.0",
                "id": mid,
                "result": {
                    "changes": {
                        uri: [{"range": {"start": {"line": 2, "character": 0}, "end": {"line": 2, "character": 6}}, "newText": new_name}],
                    },
                },
            })
    elif method == "shutdown":
        send({"jsonrpc": "2.0", "id": mid, "result": None})
    elif method == "exit":
        break
`

@(private = "file")
wait_until :: proc(k: ^testkit.Kit, pred: proc(^testkit.Kit) -> bool, steps := 20) -> bool {
	for _ in 0 ..< steps {
		if pred(k) do return true
		if k.e.jobs.running > 0 do editor.collect(&k.e, wait = true)
	}
	return pred(k)
}

@(private = "file")
has_diag_layer :: proc(k: ^testkit.Kit) -> bool {
	for layer in k.e.current.layers {
		if layer.name == "diagnostics" && len(layer.spans) > 0 do return true
	}
	return false
}

@(private = "file")
on_line_2 :: proc(k: ^testkit.Kit) -> bool {
	return rope.line_of(k.e.current.text, k.e.current.view.cursor) == 2
}

@(private = "file")
has_hover_msg :: proc(k: ^testkit.Kit) -> bool {
	return strings.contains(k.e.message.text, "fn target() -> int")
}

@(private = "file")
has_formatted :: proc(k: ^testkit.Kit) -> bool {
	return strings.contains(testkit.text(k), "package main // fmt")
}

@(private = "file")
has_autofixed :: proc(k: ^testkit.Kit) -> bool {
	return strings.contains(testkit.text(k), "good_sym()")
}

@(private = "file")
has_completion_1 :: proc(k: ^testkit.Kit) -> bool {
	return strings.contains(testkit.text(k), "target_one")
}

@(private = "file")
has_renamed :: proc(k: ^testkit.Kit) -> bool {
	return strings.contains(testkit.text(k), "renamed_fn :: proc()")
}

@(private = "file")
in_rename_buf :: proc(k: ^testkit.Kit) -> bool {
	return k.e.current.path == "[rename]"
}

@(test)
lsp_errors_when_not_started_or_bad_binary :: proc(t: ^testing.T) {
	old_cfg := os.get_env("TZT_CONFIG", context.temp_allocator)
	os.set_env("TZT_CONFIG", "/nonexistent/tzt-test-config")
	defer os.set_env("TZT_CONFIG", old_cfg)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.press(&k, ":lsp-def\r")
	testing.expect(t, k.e.message.error, "lsp-def fails when not running")
	testkit.press(&k, ":lsp-hover\r")
	testing.expect(t, k.e.message.error, "lsp-hover fails when not running")
	testkit.press(&k, ":fmt\r")
	testing.expect(t, k.e.message.error, "fmt fails when not running")
	testkit.press(&k, ":lsp /nonexistent/tzt-lsp-server-xyz\r")
	testing.expect(t, k.e.message.error, "missing server binary fails loudly")
}

@(test)
lsp_diagnostics_definition_hover_fmt_fix_complete_rename :: proc(t: ^testing.T) {
	old_cfg := os.get_env("TZT_CONFIG", context.temp_allocator)
	os.set_env("TZT_CONFIG", "/nonexistent/tzt-test-config")
	defer os.set_env("TZT_CONFIG", old_cfg)

	dir := testkit.scratch(t, "lsp")
	defer testkit.discard(dir)
	testkit.write(t, dir, "mock_lsp.py", MOCK_LSP)
	testkit.write(t, dir, "sample.odin", "package main\nbad_sym()\ntarget :: proc() {}\n")
	testkit.write(t, dir, "other.odin", "target()\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	sample_path := fmt.tprintf("%s/sample.odin", dir)
	testkit.open(&k, sample_path)
	testing.expect_value(t, k.e.current.path, sample_path)

	cmd := fmt.tprintf(":lsp python3 %s/mock_lsp.py\r", dir)
	testkit.send(&k, cmd)
	testing.expect(t, wait_until(&k, has_diag_layer), "diagnostics span layer should arrive from mock LSP")

	// :lsp-diag opens [diagnostics] and Enter jumps to line 1 (0-based).
	testkit.send(&k, ":lsp-diag\r")
	testing.expect_value(t, k.e.current.path, "[diagnostics]")
	testing.expect(t, strings.contains(testkit.text(&k), "undefined symbol"))
	testkit.send(&k, "\r")
	testing.expect_value(t, k.e.current.path, sample_path)
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)

	// ga (:lsp-fix) applies the single quick fix immediately.
	testkit.send(&k, "ga")
	testing.expect(t, wait_until(&k, has_autofixed), "ga should apply codeAction fix")

	// :fmt formats the document in 1 undoable transaction.
	testkit.send(&k, ":fmt\r")
	testing.expect(t, wait_until(&k, has_formatted), ":fmt should apply formatting edits")
	testkit.send(&k, "u")
	testing.expect(t, !strings.contains(testkit.text(&k), "// fmt"), "undo reverts :fmt in one step")

	// gd (:lsp-def) jumps to line 2 (0-based).
	testkit.send(&k, "gd")
	testing.expect(t, wait_until(&k, on_line_2), "gd should jump to definition line 2")

	// K (:lsp-hover) displays hover text.
	testkit.send(&k, "K")
	testing.expect(t, wait_until(&k, has_hover_msg), "K should display hover info")

	// :lsp-rename single-file applies in place.
	testkit.send(&k, ":lsp-rename renamed_fn\r")
	testing.expect(t, wait_until(&k, has_renamed), "single-file rename should apply in place")
	testkit.send(&k, "u")

	// Insert-mode Ctrl-n triggers completion and cycles candidates.
	testkit.send(&k, "otarg\x0e")
	testing.expect(t, wait_until(&k, has_completion_1), "Ctrl-n should insert first completion")
	testkit.send(&k, "\x0e")
	testing.expect(t, strings.contains(testkit.text(&k), "target_two"), "second Ctrl-n cycles to target_two")
	testkit.send(&k, "\x1bu")

	// Multi-file :lsp-rename opens [rename] plan; :w previews (consent), 'y' applies to disk.
	testkit.send(&k, ":w\r") // what is not saved would be refused
	for k.e.current.saving do editor.collect(&k.e, wait = true)
	testkit.send(&k, ":lsp-rename multi_name\r")
	testing.expect(t, wait_until(&k, in_rename_buf), "multi-file rename opens [rename] buffer")
	testkit.send(&k, ":w\r")
	for k.e.jobs.running > 0 && !k.e.consent.active do editor.collect(&k.e, wait = true)
	testing.expect(t, k.e.consent.active, "multi-file rename requires consent preview")
	testkit.send(&k, "y")
	for k.e.current.saving do editor.collect(&k.e, wait = true)
	testing.expect(t, strings.contains(testkit.content(dir, "other.odin"), "multi_name()"), "other.odin updated on disk")

	// :lsp-stop cleans up spans and stops cleanly.
	testkit.send(&k, ":lsp-stop\r")
	testing.expect(t, !has_diag_layer(&k), "diagnostics spans cleared on stop")
}

@(test)
lsp_auto_start_from_config :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-auto")
	defer testkit.discard(dir)
	testkit.write(t, dir, "mock_lsp.py", MOCK_LSP)
	testkit.write(t, dir, "auto.odin", "package main\nbad_sym()\n")
	cfg_path := fmt.tprintf("%s/config", dir)
	cfg_body := fmt.tprintf("lsp .odin python3 %s/mock_lsp.py\nset lsp-auto on\n", dir)
	testkit.write(t, dir, "config", cfg_body)

	old_cfg := os.get_env("TZT_CONFIG", context.temp_allocator)
	os.set_env("TZT_CONFIG", cfg_path)
	defer os.set_env("TZT_CONFIG", old_cfg)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	editor.open(&k.e, fmt.tprintf("%s/auto.odin", dir))
	testing.expect(t, wait_until(&k, has_diag_layer), "lsp-auto should start configured server and deliver diagnostics")

	// The first line of the first message on each line is shown after it.
	first, second := testkit.row(&k, 0), testkit.row(&k, 1)
	testing.expectf(t, strings.has_suffix(first, "package main  ● odd name"), "row 0: %q", first)
	testing.expectf(t, strings.has_suffix(second, "bad_sym()  ● undefined symbol"), "row 1: %q", second)

	testkit.send(&k, ":lsp-stop\r")
	testing.expect_value(t, len(k.e.current.notes), 0)
	testing.expect(t, strings.has_suffix(testkit.row(&k, 0), "package main"), "notes leave the screen on stop")
	testing.expect(t, strings.has_suffix(testkit.row(&k, 1), "bad_sym()"), "notes leave the screen on stop")
}

@(test)
lsp_utf16_columns_on_non_ascii_and_emoji :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "lsp-utf16")
	defer testkit.discard(dir)

	// Line 0: "café 🚀 foo()\n"
	// UTF-16 indices: c(0) a(1) f(2) é(3) ' '(4) 🚀(5,6) ' '(7) f(8) o(9) o(10)
	// So "foo" is UTF-16 [8, 11), while in UTF-8 bytes it is [11, 14).
	utf16_lsp := `import json, sys
def read_msg():
    cl = 0
    while True:
        line = sys.stdin.buffer.readline()
        if not line: return None
        if line in (b"\r\n", b"\n"): break
        if line.lower().startswith(b"content-length:"):
            cl = int(line.split(b":", 1)[1].strip())
    return json.loads(sys.stdin.buffer.read(cl))
def send(obj):
    raw = json.dumps(obj).encode("utf-8")
    sys.stdout.buffer.write(f"Content-Length: {len(raw)}\r\n\r\n".encode("ascii") + raw)
    sys.stdout.buffer.flush()
other_uri = ""
while True:
    m = read_msg()
    if m is None: break
    mid = m.get("id")
    meth = m.get("method", "")
    if meth == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {"documentFormattingProvider": True, "renameProvider": True}}})
    elif meth == "textDocument/didOpen":
        uri = m["params"]["textDocument"]["uri"]
        send({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": {
            "uri": uri,
            "diagnostics": [{"range": {"start": {"line": 0, "character": 8}, "end": {"line": 0, "character": 11}}, "severity": 2, "message": "ready"}],
        }})
    elif meth == "textDocument/formatting":
        send({"jsonrpc": "2.0", "id": mid, "result": [
            {"range": {"start": {"line": 0, "character": 8}, "end": {"line": 0, "character": 11}}, "newText": "bar"}
        ]})
    elif meth == "textDocument/rename":
        uri = m["params"]["textDocument"]["uri"]
        other_uri = uri.rsplit("/", 1)[0] + "/other.odin"
        new_name = m["params"]["newName"]
        pos = m["params"]["position"]
        # Verify client sent UTF-16 column (8 for "bar" after "café 🚀 ").
        tag = new_name if pos["character"] == 8 else f"WRONG_COL_{pos['character']}"
        send({"jsonrpc": "2.0", "id": mid, "result": {"changes": {
            uri: [{"range": {"start": {"line": 0, "character": 8}, "end": {"line": 0, "character": 11}}, "newText": tag}],
            other_uri: [{"range": {"start": {"line": 0, "character": 8}, "end": {"line": 0, "character": 11}}, "newText": tag}],
        }}})
    elif meth == "shutdown":
        send({"jsonrpc": "2.0", "id": mid, "result": None})
    elif meth == "exit":
        break
`
	testkit.write(t, dir, "utf16_lsp.py", utf16_lsp)
	testkit.write(t, dir, "main.odin", "café 🚀 foo()\n")
	testkit.write(t, dir, "other.odin", "café 🚀 bar()\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/main.odin", dir))
	testkit.send(&k, fmt.tprintf(":lsp python3 %s/utf16_lsp.py\r", dir))
	testing.expect(t, wait_until(&k, has_diag_layer), "LSP should become ready")

	// Format replaces UTF-16 [8, 11) ("foo") with "bar" without corrupting é or 🚀.
	testkit.send(&k, ":fmt\r")
	testing.expect(t, wait_until(&k, proc(k: ^testkit.Kit) -> bool {
		return testkit.text(k) == "café 🚀 bar()\n"
	}), fmt.tprintf("got %q", testkit.text(&k)))

	// Move cursor to 'b' of "bar" (byte offset 11, UTF-16 col 8) and multi-file rename.
	testkit.send(&k, ":w\r") // what is not saved would be refused
	for k.e.current.saving do editor.collect(&k.e, wait = true)
	editor.move(k.e.current, 11)
	testkit.send(&k, ":lsp-rename baz\r")
	testing.expect(t, wait_until(&k, proc(k: ^testkit.Kit) -> bool {
		return k.e.current.path == "[rename]"
	}), "rename opens [rename]")
	testkit.send(&k, ":w\r")
	for k.e.jobs.running > 0 && !k.e.consent.active do editor.collect(&k.e, wait = true)
	testing.expect(t, k.e.consent.active)
	testkit.send(&k, "y")
	for k.e.current.saving do editor.collect(&k.e, wait = true)

	testing.expect_value(t, testkit.content(dir, "other.odin"), "café 🚀 baz()\n")
	testkit.send(&k, ":lsp-stop\r")
}

@(test)
buffer_word_completion_popup_cycles_and_accepts :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 50)
	defer testkit.stop(&k)

	testkit.put(&k, "alpha_one alpha_two alpha_three\nal")
	// Move to end of line 2 ("al") and trigger Ctrl-n in Insert mode without LSP.
	testkit.press(&k, "GA\x0e")
	testing.expect(t, k.e.popup.active, "popup should open with multiple buffer-word matches")
	testing.expect_value(t, len(k.e.popup.items), 3)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nalpha_one")
	editor.draw(&k.e) // render cursor-anchored popup

	// Ctrl-n cycles to second match ("alpha_three" sorted), Ctrl-p cycles back to "alpha_one".
	testkit.press(&k, "\x0e")
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nalpha_three")
	testkit.press(&k, "\x10")
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nalpha_one")

	// Enter accepts completion and closes popup without inserting a newline.
	testkit.press(&k, "\r\x1b")
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nalpha_one")
}

@(test)
auto_popup_debounce_preview_filter_and_accept :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 50)
	defer testkit.stop(&k)

	testkit.put(&k, "alpha_one alpha_two alpha_three")
	// Typing "al" in Insert mode arms the debounce timer without opening popup yet.
	testkit.press(&k, "oal")
	testing.expect(t, !k.e.popup.active, "popup should wait for debounce before opening")
	testing.expect(t, editor.timeout_ms(&k.e) >= 0, "debounce timer should be armed")
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nal\n")

	// Firing the debounce timer opens preview popup without mutating buffer text.
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.popup.active, "auto-popup should open after debounce")
	testing.expect(t, k.e.popup.preview)
	testing.expect(t, !k.e.popup.navigated)
	testing.expect_value(t, len(k.e.popup.items), 3)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nal\n")

	// Enter without navigating closes popup and inserts a newline as normal.
	testkit.press(&k, "\r")
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nal\n\n")

	// Type "al", open popup, then extend to "alpha_t" -> filters cache immediately without needing tick.
	testkit.press(&k, "al")
	editor.tick(&k.e, force = true)
	testing.expect_value(t, len(k.e.popup.items), 3)
	testkit.press(&k, "pha_t")
	testing.expect(t, k.e.popup.active, "extending same word should filter cache immediately")
	testing.expect_value(t, len(k.e.popup.items), 2)

	// Navigate down to "alpha_two" and press Enter -> accepts without newline.
	testkit.press(&k, "\x1b[B")
	testing.expect(t, k.e.popup.navigated)
	testkit.press(&k, "\r")
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nal\nalpha_two\n")

	// Tab accepts the first preview candidate directly.
	testkit.press(&k, " al")
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.popup.active)
	testkit.press(&k, "\t\x1b")
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two alpha_three\nal\nalpha_two alpha_one\n")
}

@(test)
auto_complete_modes_manual_and_off :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 50)
	defer testkit.stop(&k)

	testkit.put(&k, "alpha_one alpha_two")

	// Manual mode: typing does not arm debounce or open popup, but Ctrl-n works.
	testkit.press(&k, ":set auto-complete manual\r")
	testkit.press(&k, "oal")
	testing.expect_value(t, editor.timeout_ms(&k.e), i32(-1))
	testing.expect(t, !k.e.popup.active)
	testkit.press(&k, "\x0e")
	testing.expect(t, k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two\nalpha_one\n")
	testkit.press(&k, "\x1b")

	// Off mode: neither typing nor Ctrl-n triggers completion.
	testkit.press(&k, ":set auto-complete off\r")
	testkit.press(&k, "oal\x0e")
	testing.expect_value(t, editor.timeout_ms(&k.e), i32(-1))
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "alpha_one alpha_two\nalpha_one\nal\n")
	testkit.press(&k, "\x1b")
}

@(test)
auto_popup_keeps_all_candidates_without_truncation :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 50)
	defer testkit.stop(&k)

	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 70 {
		fmt.sbprintf(&b, "w_%02d ", i)
	}
	strings.write_byte(&b, '\n')
	testkit.put(&k, strings.to_string(b))

	testkit.press(&k, "ow_")
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.popup.active)
	testing.expect_value(t, len(k.e.popup.items), 70)

	// Narrowing to "w_69" must still find the 70th candidate.
	testkit.press(&k, "69")
	testing.expect(t, !k.e.popup.active) // exact match already typed, no longer candidate
	testkit.press(&k, "\x7f") // backspace to "w_6"
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.popup.active)
	testing.expect_value(t, len(k.e.popup.items), 10)
	testkit.press(&k, "\x1b")
}
