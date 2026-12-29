package agent

// Who an agent works for: its ways to log in, the accounts it has, and logging
// out. A login that needs a terminal gets the one that tzt runs in, after the
// person saw what will run there.

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "tzt:editor"
import "tzt:process"
import "tzt:rpc"

// Login is a way to log in that the agent offers.
@(private)
Login :: struct {
	id, name, about: string,
	terminal:        bool, // the program does it, started with what is below
	arguments:       []string,
	environment:     []string, // NAME=value
}

// Account is what the agent tells about itself. It is shown and nothing else:
// it is never written down, and decides nothing.
@(private)
Account :: struct {
	state: string,
	lines: [dynamic]string,
	told:  bool,
}

@(private)
_read_logins :: proc(t: ^Talk, methods: json.Array) {
	for entry in methods {
		method, _ := entry.(json.Object)
		type, typed := method["type"].(json.String)
		if typed && type != "agent" && type != "terminal" do continue
		login: Login
		login.id = strings.clone(_text_of(method, "id").? or_else "")
		login.name, login.about = _read_line(method, "name"), _read_line(method, "description")
		if typed && type == "terminal" {
			login.terminal = true
			list, _ := method["args"].(json.Array)
			arguments := make([dynamic]string)
			for item in list do if text, ok := item.(json.String); ok do append(&arguments, strings.clone(text))
			login.arguments = arguments[:]
			object, _ := method["env"].(json.Object)
			environment := make([dynamic]string)
			for name, value in object do if text, ok := value.(json.String); ok {
				append(&environment, strings.concatenate({name, "=", text}))
			}
			slice.sort(environment[:])
			login.environment = environment[:]
		}
		append(&t.logins, login)
	}
}

@(private)
_free_logins :: proc(t: ^Talk) {
	for login in t.logins {
		delete(login.id)
		delete(login.name)
		delete(login.about)
		_delete_all(login.arguments)
		_delete_all(login.environment)
	}
	clear(&t.logins)
}

@(private)
_forget_account :: proc(t: ^Talk) {
	for line in t.account.lines do delete(line)
	delete(t.account.lines)
	delete(t.account.state)
	t.account = {}
}

@(private)
_learn_account :: proc(t: ^Talk, from: json.Object) {
	_forget_account(t)
	t.account.told = true
	t.account.state = strings.clone(_text_of(from, "state").? or_else "")
	accounts, _ := from["accounts"].(json.Array)
	for entry in accounts {
		object, _ := entry.(json.Object)
		active, _ := object["active"].(json.Boolean)
		b := strings.builder_make()
		strings.write_string(&b, "● " if active else "○ ")
		first := true
		for name in ([?]string{"label", "name", "email", "organization", "description"}) {
			text := _read_line(object, name)
			defer delete(text)
			if text == "" do continue
			if !first do strings.write_string(&b, " · ")
			strings.write_string(&b, text)
			first = false
		}
		append(&t.account.lines, strings.to_string(b))
	}
	if d := editor.find_document(t.a.e, _account_path(t)); d != nil && _menu_of(d) != nil do _renew_menu(t.a.e, d, _account_menu(t))
}

@(private)
_account_path :: proc(t: ^Talk) -> string {
	return fmt.tprintf("%s/account", t.path)
}

@(private)
_account_menu :: proc(t: ^Talk) -> ^Menu {
	theme := t.a.e.theme
	menu := new(Menu)
	menu.talk = t.document
	_add_line(menu, fmt.tprintf("%s: Enter on a line does it, Esc leaves.", t.name), theme.faint)
	_add_line(menu, "")
	switch {
	case .Account not_in t.able: _add_line(menu, "It does not tell whether it is logged in", theme.heading)
	case !t.account.told: _add_line(menu, "Asking...", theme.heading)
	case:
		switch t.account.state {
		case "authenticated": _add_line(menu, "Logged in", theme.heading)
		case "unauthenticated": _add_line(menu, "Not logged in", theme.heading)
		case "not_required": _add_line(menu, "No login is needed", theme.heading)
		case: _add_line(menu, "It does not know whether it is logged in", theme.heading)
		}
	}
	for line in t.account.lines do _add_line(menu, fmt.tprintf("  %s", line))
	if len(t.logins) > 0 {
		_add_line(menu, "")
		_add_line(menu, "Log in", theme.heading)
		for login in t.logins {
			text := fmt.tprintf("  + %s  %s", login.name, login.about)
			_add_line(menu, strings.trim_right_space(text), {}, "agent-login", login.id)
		}
	}
	if .Logout in t.able {
		_add_line(menu, "")
		_add_line(menu, "Log out", theme.heading, "agent-logout")
	}
	return menu
}

// _connected returns the conversation at hand if its agent can be asked things
// about the account. nil: it has said why.
@(private)
_connected :: proc(a: ^Agent) -> ^Talk {
	t := _talk_here(a)
	if t == nil || t.state != .Connected && t.state != .Ready {
		editor.fail(a.e, "No agent is running that could log in")
		return nil
	}
	return t
}

@(private)
_cmd_account :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	t := _connected((^Agent)(data))
	if t == nil do return
	if .Account in t.able do _ask(t, .Account, "auth/status", "{}")
	menu := _account_menu(t)
	at := 0
	for line, i in menu.lines do if line.command != "" {
		at = i
		break
	}
	_open_menu(e, _account_path(t), menu, at)
}

@(private)
_cmd_logout :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	t := _connected((^Agent)(data))
	switch {
	case t == nil:
	case .Logout not_in t.able: editor.fail(e, "%s cannot log out from here; do it with the program itself", t.name)
	case _turn(t) != nil: editor.fail(e, "%s is still at work", t.name)
	case:
		_ask(t, .Logout, "logout", "{}")
		editor.say(e, "Asked %s to log out", t.name)
	}
}

@(private)
_was_logged_out :: proc(t: ^Talk, why: string, failed: bool) {
	if failed {
		editor.fail(t.a.e, "%s could not log out: %s", t.name, rpc.one_line(why))
		return
	}
	editor.say(t.a.e, "%s has logged out", t.name)
	if .Account in t.able do _ask(t, .Account, "auth/status", "{}")
}

@(private)
_tell_login :: proc(t: ^Talk, why: string) {
	_put_note(t, .Trouble, "\n[%s needs a login: %s]", t.name, why)
	for login in t.logins {
		_put_note(t, .Trouble, "  :agent-login %s   %s%s%s", _clone_visible(login.id, context.temp_allocator), login.name, ": " if login.about != "" else "", login.about)
	}
	_put_note(t, .Trouble, "  Or log in with the program itself, in a terminal: %s", t.command)
}

@(private)
_cmd_login :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	t := _talk_here((^Agent)(data))
	if t == nil || t.state != .Connected && t.state != .Ready {
		editor.fail(e, "No agent waits for a login")
		return
	}
	wanted := strings.trim_space(arguments)
	if wanted == "" && len(t.logins) == 1 do wanted = t.logins[0].id
	for login in t.logins do if login.id == wanted {
		if login.terminal {
			_open_menu(e, fmt.tprintf("%s/login", t.path), _login_menu(t, login), 0)
			return
		}
		_ask(t, .Login, "authenticate", fmt.tprintf(`{{"methodId":"%s"}}`, rpc.escape(login.id)))
		editor.say(e, "Asked %s to log in with %s", t.name, login.name)
		return
	}
	names := strings.builder_make(context.temp_allocator)
	for login in t.logins do fmt.sbprintf(&names, " %s", login.id)
	if len(t.logins) == 0 do editor.fail(e, "%s offers no login here; log in with the program itself", t.name)
	else do editor.fail(e, "Which login? One of%s", _clone_visible(strings.to_string(names), context.temp_allocator))
}

// STEERING are the names in an environment that decide which programs run, what
// they load, and whom they trust. A star stands for any end.
@(private)
STEERING ::
	"PATH LD_* DYLD_* NODE_OPTIONS NODE_PATH NODE_EXTRA_CA_CERTS NPM_CONFIG_* PYTHON* RUBY* PERL5* " +
	"BASH_ENV ENV ZDOTDIR PROMPT_COMMAND SHELL IFS GIT_* SSH_* HOME XDG_* *_PROXY SSL_* CURL_* " +
	"REQUESTS_CA_BUNDLE EDITOR VISUAL *PAGER LESSOPEN BROWSER MAKEFLAGS CC CXX RUSTC* RUSTFLAGS " +
	"CARGO_* GOFLAGS GOPROXY GOTOOLCHAIN JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS"

// _steers tells whether a variable can make other things run than what is shown.
@(private)
_steers :: proc(variable: string) -> bool {
	name, _, _ := strings.partition(variable, "=")
	name = strings.to_upper(name, context.temp_allocator)
	names := STEERING
	for known in strings.fields_iterator(&names) {
		switch {
		case strings.has_suffix(known, "*"): if strings.has_prefix(name, known[:len(known) - 1]) do return true
		case strings.has_prefix(known, "*"): if strings.has_suffix(name, known[1:]) do return true
		case name == known: return true
		}
	}
	return false
}

// _login_menu shows what a login in the terminal starts. Only Enter on its line
// there starts it.
@(private)
_login_menu :: proc(t: ^Talk, login: Login) -> ^Menu {
	theme := t.a.e.theme
	menu := new(Menu)
	menu.talk = t.document
	_add_line(menu, fmt.tprintf("%s logs in with a program of its own. Enter on the last line runs it, Esc leaves.", t.name), theme.faint)
	_add_line(menu, "")
	_add_line(menu, "Command", theme.heading)
	_add_line(menu, fmt.tprintf("  %s", _clone_visible(t.command, context.temp_allocator)))
	for argument in login.arguments do _add_line(menu, fmt.tprintf("  | %s", _clone_visible(_as_word(argument), context.temp_allocator)))
	if len(login.environment) > 0 {
		_add_line(menu, "")
		_add_line(menu, "With these in its environment", theme.heading)
		for variable in login.environment {
			steers := _steers(variable)
			_add_line(menu, fmt.tprintf("  | %s", _clone_visible(_as_word(variable), context.temp_allocator)), theme.bad if steers else editor.Style{})
			if steers do _add_line(menu, "    ! this can change which programs run or whom they trust", theme.bad)
		}
	}
	_add_line(menu, "")
	_add_line(menu, "Run it in this terminal", theme.heading, "agent-login-run", login.id)
	return menu
}

@(private)
_cmd_login_run :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	menu := _menu_of(e.current)
	t := _talk_of(a, menu.talk) if menu != nil else nil
	// Nobody has seen what it would run otherwise.
	if t == nil || !strings.has_suffix(e.current.path, "/login") {
		editor.fail(e, "Choose the login with :agent-login first")
		return
	}
	if _turn(t) != nil || t.state != .Connected && t.state != .Ready {
		editor.fail(e, "%s is still at work", t.name)
		return
	}
	for login in t.logins do if login.id == arguments && login.terminal {
		// The agent may have been started again since, and offer something else.
		now := _login_menu(t, login)
		defer _forget_menu(now)
		if _menu_text(now) != _menu_text(menu) {
			editor.fail(e, "%s now logs in with something else: look at it with :agent-login", t.name)
			return
		}
		command := slice.concatenate([][]string{strings.fields(t.command, context.temp_allocator), login.arguments}, context.temp_allocator)
		a.closing = e.current.id
		a.logging_in = t.document
		editor.run_outside(e, command, login.environment, t.cwd, a, _login_over)
		return
	}
	editor.fail(e, "%s does not offer that login any more", t.name)
}

// _login_over starts the agent anew when its program has logged in: only then
// does it know of it.
@(private)
_login_over :: proc(e: ^editor.Editor, data: rawptr, problem: string) {
	a := (^Agent)(data)
	t := _talk_of(a, a.logging_in)
	if t == nil do return
	if problem != "" {
		editor.fail(e, "%s did not log in: %s", t.name, problem)
		return
	}
	_end_questions(t, "the agent is started anew")
	_drop_files(t)
	_drop_children(t, close = false)
	if t.link != nil {
		process.stop(t.link.process)
		t.link.talk, t.link = nil, nil
	}
	_remember_session(t)
	_forget_session(t)
	_expect_nothing(t)
	editor.show(e, _document(t))
	editor.say(e, "%s has logged in; :w sends the prompt", t.name)
	_wake(t)
}
