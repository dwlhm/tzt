package agent

// What a session is opened with: where the agent works, and what the person's
// config gives it besides. Nothing of it ever comes from a project or from an
// agent, as it can start programs and carries keys.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:rpc"

@(private)
Transport :: enum {
	Program,
	Http,
	Sse,
}

// Server is an MCP server that the agents connect to.
@(private)
Server :: struct {
	name:      string,
	transport: Transport,
	target:    string, // a program or an address
	arguments: []string,
	pairs:     [][2]string, // of its environment, or headers
}

// SSE stands before the address of a server of that older kind.
@(private)
SSE :: "sse+"

// INSTRUCTIONS_MAX is how long a file with instructions may be.
@(private)
INSTRUCTIONS_MAX :: 256 * 1024

@(private)
_free_server :: proc(server: Server) {
	delete(server.name)
	delete(server.target)
	_delete_all(server.arguments)
	for pair in server.pairs {
		delete(pair[0])
		delete(pair[1])
	}
	delete(server.pairs)
}

// _words_in splits a line at its blanks. Quotes keep what is between them
// together. It is not ok when one is not closed.
@(private)
_words_in :: proc(line: string) -> (words: []string, ok: bool) {
	found := make([dynamic]string, context.temp_allocator)
	word := strings.builder_make(context.temp_allocator)
	quote: u8
	any := false
	for c in transmute([]u8)line {
		switch {
		case quote != 0:
			if c == quote do quote = 0
			else do strings.write_byte(&word, c)
		case c == '"' || c == '\'':
			quote, any = c, true
		case c == ' ' || c == '\t':
			if any do append(&found, strings.clone(strings.to_string(word), context.temp_allocator))
			strings.builder_reset(&word)
			any = false
		case:
			strings.write_byte(&word, c)
			any = true
		}
	}
	if any do append(&found, strings.to_string(word))
	return found[:], quote == 0
}

@(private)
_cmd_server :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	a := (^Agent)(data)
	words, ok := _words_in(arguments)
	at := 1
	pairs := make([dynamic][2]string, context.temp_allocator)
	for at < len(words) {
		name, equals, value := strings.partition(words[at], "=")
		if equals == "" || name == "" || strings.contains_any(name, "/:. ") do break
		append(&pairs, [2]string{name, value})
		at += 1
	}
	// What was written is not repeated: there may be a key in it.
	if !ok || at >= len(words) {
		editor.fail(e, "Usage: mcp <name> [NAME=value ...] <command or address> [arguments]")
		return
	}
	server := Server{name = strings.clone(words[0])}
	target := words[at]
	switch {
	case strings.has_prefix(target, SSE):
		server.transport, target = .Sse, target[len(SSE):]
	case strings.contains(target, "://"):
		server.transport = .Http
	}
	server.target = strings.clone(target)
	server.arguments = make([]string, len(words) - at - 1)
	for word, i in words[at + 1:] do server.arguments[i] = strings.clone(word)
	server.pairs = make([][2]string, len(pairs))
	for pair, i in pairs do server.pairs[i] = {strings.clone(pair[0]), strings.clone(pair[1])}
	for &known in a.servers do if known.name == server.name {
		_free_server(known)
		known = server
		return
	}
	append(&a.servers, server)
}

// _own_path makes a path from the config whole.
@(private)
_own_path :: proc(path: string) -> string {
	if !strings.has_prefix(path, "~/") do return path
	home := os.get_env("HOME", context.temp_allocator)
	return strings.concatenate({home, path[1:]}, context.temp_allocator)
}

@(private)
_recipe_and_path :: proc(e: ^editor.Editor, a: ^Agent, arguments, usage: string) -> (recipe: ^Recipe, path: string) {
	name, _, rest := strings.partition(strings.trim_space(arguments), " ")
	path = _own_path(strings.trim_space(rest))
	recipe = _recipe_of(a, name)
	switch {
	case path == "": editor.fail(e, "Usage: %s <agent> <path>", usage)
	case recipe == nil: editor.fail(e, "%s: no agent is called %s; name it above this line", usage, name)
	case !strings.has_prefix(path, "/"): editor.fail(e, "%s: %s is not a whole path", usage, path)
	case: return
	}
	return nil, ""
}

@(private)
_cmd_directory :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	recipe, path := _recipe_and_path(e, (^Agent)(data), arguments, "agent-directory")
	if recipe == nil || slice.contains(recipe.directories[:], path) do return
	append(&recipe.directories, strings.clone(path))
}

@(private)
_cmd_instructions :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	recipe, path := _recipe_and_path(e, (^Agent)(data), arguments, "agent-instructions")
	if recipe == nil do return
	delete(recipe.instructions)
	recipe.instructions = strings.clone(path)
}

// _setup returns what a session is opened with. What the agent cannot take is
// left out, and the conversation says so.
@(private)
_setup :: proc(t: ^Talk) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '{')
	if t.session != "" do fmt.sbprintf(&b, `"sessionId":"%s",`, rpc.escape(t.session))
	fmt.sbprintf(&b, `"cwd":"%s","mcpServers":[`, rpc.escape(t.cwd))
	count := 0
	for server in t.a.servers {
		if server.transport == .Http && .Http not_in t.able || server.transport == .Sse && .Sse not_in t.able {
			_put_note(t, .Trouble, "[%s cannot connect to the MCP server %s: it does not take this kind of address]", t.name, server.name)
			continue
		}
		if count > 0 do strings.write_byte(&b, ',')
		_write_server(&b, server)
		count += 1
	}
	strings.write_byte(&b, ']')
	_set_roots(t)
	if len(t.roots) > 1 {
		strings.write_string(&b, `,"additionalDirectories":[`)
		for root, i in t.roots[1:] do fmt.sbprintf(&b, `%s"%s"`, "," if i > 0 else "", rpc.escape(root))
		strings.write_byte(&b, ']')
	}
	if text := _instructions(t); text != "" {
		fmt.sbprintf(&b, `,"systemPrompt":{{"mode":"append","content":[{{"type":"text","text":"%s"}}]}}`, rpc.escape(text))
	}
	if .Options in t.able do _write_chosen(&b, t.chosen[:])
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
_write_server :: proc(b: ^strings.Builder, server: Server) {
	write_pairs :: proc(b: ^strings.Builder, pairs: [][2]string) {
		for pair, i in pairs do fmt.sbprintf(b, `%s{{"name":"%s","value":"%s"}}`, "," if i > 0 else "", rpc.escape(pair[0]), rpc.escape(pair[1]))
	}
	switch server.transport {
	case .Program:
		fmt.sbprintf(b, `{{"name":"%s","command":"%s","args":[`, rpc.escape(server.name), rpc.escape(_program(server.target)))
		for argument, i in server.arguments do fmt.sbprintf(b, `%s"%s"`, "," if i > 0 else "", rpc.escape(argument))
		strings.write_string(b, `],"env":[`)
	case .Http, .Sse:
		fmt.sbprintf(b, `{{"type":"%s","name":"%s","url":"%s","headers":[`, "http" if server.transport == .Http else "sse", rpc.escape(server.name), rpc.escape(server.target))
	}
	write_pairs(b, server.pairs)
	strings.write_string(b, "]}")
}

// _program returns the whole path of a program that is found by its name.
@(private)
_program :: proc(name: string) -> string {
	if strings.contains(name, "/") do return _own_path(name)
	rest := os.get_env("PATH", context.temp_allocator)
	for directory in strings.split_iterator(&rest, ":") {
		path := fmt.tprintf("%s/%s", directory, name)
		info: posix.stat_t
		if directory == "" || posix.stat(disk.c_path(path), &info) != .OK || !posix.S_ISREG(info.st_mode) do continue
		if posix.access(disk.c_path(path), {.X_OK}) == .OK do return path
	}
	return name
}

// _set_roots takes the directories in which the agent may have files: its own,
// and those of the config if the agent is told of them.
@(private)
_set_roots :: proc(t: ^Talk) {
	_delete_all(t.roots)
	roots := make([dynamic]string)
	append(&roots, strings.clone(t.cwd))
	recipe := _recipe_of(t.a, t.agent)
	if .Directories in t.able && recipe != nil do for path in recipe.directories {
		real, there := disk.real_path(path)
		if !there || !os.is_dir(real) do _put_note(t, .Trouble, "[there is no directory %s]", path)
		else if !slice.contains(roots[:], real) do append(&roots, strings.clone(real))
	}
	else if recipe != nil && len(recipe.directories) > 0 {
		_put_note(t, .Trouble, "[%s takes no other directories: it works only in %s]", t.name, t.cwd)
	}
	t.roots = roots[:]
}

@(private)
_instructions :: proc(t: ^Talk) -> string {
	recipe := _recipe_of(t.a, t.agent)
	if recipe == nil || recipe.instructions == "" do return ""
	if .Instructions not_in t.able {
		_put_note(t, .Trouble, "[%s takes no instructions: %s is left out]", t.name, recipe.instructions)
		return ""
	}
	info, there := disk.look(recipe.instructions)
	problem := ""
	switch {
	case !there: problem = "it is not there"
	case info.st_size > INSTRUCTIONS_MAX: problem = "it is too large"
	case:
		data, err := os.read_entire_file(recipe.instructions, context.temp_allocator)
		if err == nil do return strings.trim_space(strings.to_valid_utf8(string(data), "?", context.temp_allocator))
		problem = fmt.tprintf("%v", err)
	}
	_put_note(t, .Trouble, "[the instructions in %s are left out: %s]", recipe.instructions, problem)
	return ""
}

// _write_chosen asks for what the person chose, in the order in which the agent
// has its settings. The answer says what became of it.
@(private)
_write_chosen :: proc(b: ^strings.Builder, chosen: []Chosen) {
	all := slice.clone(chosen, context.temp_allocator)
	slice.stable_sort_by(all, proc(x, y: Chosen) -> bool {return x.place < y.place})
	count := 0
	for choice in all {
		if choice.method != .Option && choice.method != .Switch do continue
		strings.write_string(b, `,"configOptions":[` if count == 0 else ",")
		count += 1
		id := rpc.escape(choice.id)
		if choice.method == .Switch do fmt.sbprintf(b, `{{"configId":"%s","type":"boolean","value":%s}}`, id, YES if choice.value == YES else NO)
		else do fmt.sbprintf(b, `{{"configId":"%s","value":"%s"}}`, id, rpc.escape(choice.value))
	}
	if count > 0 do strings.write_byte(b, ']')
}
