package agent

// Pages that an agent wants the person to open: elicitation/create with an
// address. It waits among the questions as a form without fields. The address
// is shown in full, tzt never loads it, and only the person opens it.

import "core:fmt"
import "core:strings"
import "tzt:editor"
import "tzt:process"

// PAGE_MS is how long the agent may wait for what the person does on a page.
@(private)
PAGE_MS :: 10 * 60 * 1000

@(private)
SECURE :: "https"
@(private)
OPEN_TO_ALL :: "http"

// _host_of takes an address apart. It is not ok when tzt does not open such a
// one: a browser could take it for another than the one that is shown.
@(private)
_host_of :: proc(url: string) -> (scheme, user, host: string, ok: bool) {
	for c in transmute([]u8)url do if c <= 0x20 || c == 0x7f || c == '\\' do return
	colon := strings.index(url, "://")
	if colon <= 0 do return
	scheme = strings.to_lower(url[:colon], context.temp_allocator)
	if scheme != SECURE && scheme != OPEN_TO_ALL do return
	rest := url[colon + 3:]
	if end := strings.index_any(rest, "/?#"); end >= 0 do rest = rest[:end]
	if at := strings.last_index_byte(rest, '@'); at >= 0 do user, rest = rest[:at], rest[at + 1:]
	return scheme, user, rest, rest != "" && rest[0] != ':'
}

// _doubts says what is odd about an address, in lines.
@(private)
_doubts :: proc(url: string) -> string {
	scheme, user, host, _ := _host_of(url)
	b := strings.builder_make(context.temp_allocator)
	name := strings.to_lower(host, context.temp_allocator)
	if colon := strings.last_index_byte(name, ':'); colon >= 0 && !strings.has_suffix(name, "]") do name = name[:colon]
	local := name == "localhost" || name == "127.0.0.1" || name == "[::1]"
	if scheme == OPEN_TO_ALL && !local do strings.write_string(&b, "It is not encrypted: others can read and change what is sent.\n")
	if user != "" do strings.write_string(&b, "There is a name before the host. Only what is behind the @ says where it leads.\n")
	strange := false
	for c in transmute([]u8)host do strange ||= c >= 0x80
	if strange || strings.has_prefix(name, "xn--") || strings.contains(name, ".xn--") {
		strings.write_string(&b, "Its host has letters that can look like others. It may not be who it seems to be.\n")
	}
	return strings.to_string(b)
}

// _page_menu is _form_menu for an address.
@(private)
_page_menu :: proc(q: ^Question) -> (menu: ^Menu, line: int) {
	theme := q.talk.a.e.theme
	menu = _begin_form(q, "asks you to open a page. Nothing is opened before you say so, Esc leaves.")
	_, _, host, _ := _host_of(q.form.url)
	_add_line(menu, "")
	_add_line(menu, fmt.tprintf("It leads to %s", _clone_visible(host, context.temp_allocator)), theme.heading)
	_add_line(menu, fmt.tprintf("   %s", _clone_visible(q.form.url, context.temp_allocator)))
	doubts := _doubts(q.form.url)
	for text in strings.split_lines_iterator(&doubts) do _add_line(menu, fmt.tprintf("   ! %s", text), theme.bad)
	return menu, _finish_form(menu, q, "Open it in the browser", "Do not open it")
}

@(private)
_open_page :: proc(a: ^Agent, url: string) {
	process.start(&a.e.jobs, {a.opener, url}, "", {data = a.e, ended = proc(_: ^process.Process, data: rawptr, end: process.End) {
		if end.how != .Exited || end.code != 0 do editor.fail((^editor.Editor)(data), "The browser could not be opened. The address is in the conversation")
	}})
}

// _page_done is for what the agent tells once the person is through with a page.
@(private)
_page_done :: proc(t: ^Talk, id: string) {
	for opened, i in t.pages do if opened == id {
		delete(opened)
		ordered_remove(&t.pages, i)
		_put_note(t, .Note, "[the page is done with]")
		editor.say(t.a.e, "%s: the page is done with", t.name)
		return
	}
}

@(private)
_read_page :: proc(url: string) -> (problem: string) {
	if _, _, _, ok := _host_of(url); !ok do return "tzt opens only whole http and https addresses"
	if len(url) > ADDRESS_MAX do return "the address is too long"
	return ""
}

@(private)
ADDRESS_MAX :: 8 * 1024
