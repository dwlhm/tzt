package rpc_tests

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:jobs"
import "tzt:process"
import "tzt:rpc"

// Heard writes down what came, one word for each message.
@(private = "file")
Heard :: struct {
	words: strings.Builder,
	ended: bool,
}

@(private = "file")
listen :: proc(t: ^testing.T, framing: rpc.Framing, script: string) -> string {
	q: jobs.Queue
	testing.expect(t, jobs.init(&q))
	defer jobs.destroy(&q)
	heard := Heard{words = strings.builder_make(context.temp_allocator)}
	p := process.start(&q, {"python3", "-c", script}, "", {
		data = &heard,
		ended = proc(_: ^process.Process, data: rawptr, _: process.End) {(^Heard)(data).ended = true},
		reader = rpc.reader(framing, proc(_: ^process.Process, data: rawptr, message: rawptr) {
			h, m := (^Heard)(data), (^rpc.Message)(message)
			defer rpc.free_message(m)
			switch m.what {
			case .Value:
				object, _ := m.value.(json.Object)
				fmt.sbprintf(&h.words, "%s:%d ", rpc.id_json(object["id"]), (^int)(m.extra)^)
			case .Garbled: fmt.sbprintf(&h.words, "garbled(%s) ", m.garbled[:min(len(m.garbled), 5)])
			case .Broken: strings.write_string(&h.words, "broken ")
			case .Closed: strings.write_string(&h.words, "closed ")
			case .Log: fmt.sbprintf(&h.words, "log(%d %s) ", len(m.garbled), m.garbled[max(len(m.garbled) - 4, 0):])
			}
		}, {
			run = proc(m: ^rpc.Message) {
				object, _ := m.value.(json.Object)
				text, _ := object["text"].(json.String)
				m.extra = new_clone(len(text))
			},
			drop = proc(extra: rawptr) {free((^int)(extra))},
		}, logs = true),
	})
	process.close_input(p)
	for !heard.ended do jobs.collect(&q, wait = true)
	return strings.trim_space(strings.to_string(heard.words))
}

@(test)
lines_are_messages :: proc(t: ^testing.T) {
	testing.expect_value(t, listen(t, .Line, `import sys, time
w = sys.stdout.buffer
def say(b): w.write(b); w.flush(); time.sleep(0.02)
say(b'{"id":1}\n{"id":"a\\"b"')
say(b'}\r\n\n  \nLog: hi\n[1\n{"id":3,"text":"')
say(b'x' * 300000)
say(b'"}\n{"id":4}')`), `1:0 "a\"b":0 garbled(Log: ) garbled([1) 3:300000 4:0 closed`)
}

@(test)
what_is_too_long_or_too_deep_is_refused :: proc(t: ^testing.T) {
	testing.expect_value(t, listen(t, .Line, `import sys
w = sys.stdout.buffer
w.write(b'[' * 5000000 + b'\n{"id":1,"text":"' + b'[' * 1000 + b'"}\n')
w.write(b'x' * (17 << 20) + b'\n{"id":2}\n')`), "garbled([[[[[) 1:1000 broken")
	testing.expect_value(t, listen(t, .Length, `import sys
w = sys.stdout.buffer
def say(b): w.write(b"Content-Length: %d\r\n\r\n" % len(b) + b)
say(b'{"id":1}'); say(b'nope'); say(b'[' * 1000); say(b'{"id":2}')
w.write(b"Content-Length: 99999999999\r\n\r\n")`), "1:0 garbled(nope) garbled([[[[[) 2:0 broken")
}

@(private = "file")
is_message :: proc(text: string) -> bool {
	m := rpc.read_message(transmute([]u8)text)
	defer rpc.free_message(m)
	return m.what == .Value
}

@(test)
only_json_is_read :: proc(t: ^testing.T) {
	testing.expect(t, is_message(`{"a":-1.5e+3,"b":[true,false,null,"\u00e9\/\"["],"c":{}} `))
	for text in ([?]string{`['a']`, `{a:1}`, `/* */{}`, "// x\n{}"}) do testing.expect(t, !is_message(text), text)
	// Each of these would hide its depth, or make the parser call itself.
	deep := strings.repeat("[", 4_000_000, context.temp_allocator)
	testing.expect(t, !is_message(fmt.tprintf(`['"',%s`, deep)))
	testing.expect(t, !is_message(fmt.tprintf("%s{{}}", strings.repeat("/* */", 2_000_000, context.temp_allocator))))
}

@(test)
an_id_is_answered_as_it_was :: proc(t: ^testing.T) {
	for id in ([?]string{`0`, `-7`, `1099511627777`, `9007199254740992`, `1.5`, `null`, `"a\"b"`}) {
		m := rpc.read_message(transmute([]u8)fmt.tprintf(`{{"id":%s}}`, id))
		defer rpc.free_message(m)
		testing.expect_value(t, rpc.id_json(m.value.(json.Object)["id"]), id)
	}
}

@(test)
names_keep_their_order :: proc(t: ^testing.T) {
	Case :: struct {
		text, names: string,
	}
	for c in ([?]Case {
		{`{"b":{"z":1,"p":{"x":0}},"a":{"q":{},"p":{"z":{"k":1},"a\"\u00e9":[{"no":1}],"m":"no"},"last":{"p":{"no":1}}}}`, `z a"é m`},
		{`{"a":[{"p":{"no":1}}],"p":{"no":1}}`, ""},
		{`{"a":{"p":["no"]}}`, ""},
		{`{"a":"p","p":1}`, ""},
		{`{"a":{"p":{}}}`, ""},
		{`["a","p"]`, ""},
		{`"a"`, ""},
	}) {
		names := rpc.names_in_order(transmute([]u8)c.text, "a", "p", allocator = context.temp_allocator)
		testing.expect_value(t, strings.join(names, " ", context.temp_allocator), c.names)
	}
}

@(test)
the_end_of_the_log_is_kept :: proc(t: ^testing.T) {
	testing.expect_value(t, listen(t, .Line, `import os, sys
print('{"id":1}', flush=True); os.close(1)
sys.stderr.write('x' * 100000 + 'why'); sys.stderr.flush()`), "1:0 closed log(2048 xwhy)")
}

@(test)
bytes_that_are_no_text_do_not_reach_json :: proc(t: ^testing.T) {
	testing.expect_value(t, rpc.escape("a\"\\\n\x01\xffé"), `a\"\\\n\u0001` + "\uFFFDé")
}
