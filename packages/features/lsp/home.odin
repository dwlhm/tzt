package lsp

// Which server a file belongs to: the command comes from its extension, the
// root from the directories above it.

import "core:os"
import "core:path/filepath"
import "core:strings"
import "tzt:disk"
import "tzt:editor"

@(private)
Language :: struct {
	extension, name, server: string,
	markers:                 []string, // of a root, the one that says most first
}

@(private)
LANGUAGES := [?]Language {
	{".odin", "odin", "ols", {"ols.json", "odinfmt.json"}},
	{".rs", "rust", "rust-analyzer", {"Cargo.lock", "Cargo.toml"}},
	{".go", "go", "gopls", {"go.work", "go.mod"}},
	{".py", "python", "pyright-langserver --stdio", {"pyrightconfig.json", "pyproject.toml", "setup.py", "setup.cfg", "requirements.txt"}},
	{".c", "c", "clangd", CLANG_MARKERS},
	{".h", "c", "clangd", CLANG_MARKERS},
	{".cpp", "cpp", "clangd", CLANG_MARKERS},
	{".hpp", "cpp", "clangd", CLANG_MARKERS},
	{".ts", "typescript", "typescript-language-server --stdio", NODE_MARKERS},
	{".tsx", "typescriptreact", "typescript-language-server --stdio", NODE_MARKERS},
	{".js", "javascript", "typescript-language-server --stdio", NODE_MARKERS},
	{".jsx", "javascriptreact", "typescript-language-server --stdio", NODE_MARKERS},
}

@(private)
CLANG_MARKERS := []string{"compile_commands.json", "compile_flags.txt", ".clangd"}

@(private)
NODE_MARKERS := []string{"tsconfig.json", "jsconfig.json", "package.json"}

// REPOSITORY marks the root of any project, and the end of the search.
@(private)
REPOSITORY :: ".git"

@(private)
_language_of :: proc(path: string) -> Language {
	extension := filepath.ext(path)
	for language in LANGUAGES do if language.extension == extension do return language
	return {name = "plaintext"}
}

// _command_for returns "" when no server is known for the file at path.
@(private)
_command_for :: proc(c: ^Client, path: string) -> string {
	if command, ok := c.commands[filepath.ext(path)]; ok do return command
	return _language_of(path).server
}

@(private)
_set_command :: proc(c: ^Client, extension, command: string) {
	owned := strings.clone(command) // it may be the one that is replaced
	if extension in c.commands {
		key, old := delete_key(&c.commands, extension)
		delete(key)
		delete(old)
	}
	c.commands[strings.clone(extension)] = owned
}

// Start tells what may happen to a file whose server does not run.
@(private)
Start :: enum {
	No,
	Unless_Tried, // start it, but not again
	Always, // the person asked for it
}

@(private)
Home_Job :: struct {
	using work: Work,
	document:   u64,
	path:       string,
	markers:    []string,
	start:      Start,
	cwd:        string,
	root:       string,
	marked:     bool,
}

// _attach finds out where the file in d belongs and lets it join the server
// there. Looking at directories takes a thread of its own.
@(private)
_attach :: proc(c: ^Client, d: ^editor.Document, start: Start) {
	if !_is_file(d) || _command_for(c, d.path) == "" do return
	f := c.files[d]
	if f == nil {
		f = new(File)
		f.document, f.path = d, strings.clone(d.path)
		c.files[d] = f
	}
	if _alive(f.server) do return
	job := new(Home_Job)
	job.document, job.start = d.id, start
	job.path = strings.clone(d.path)
	job.markers = _language_of(d.path).markers
	_start_work(c, &job.work, job, _find_home, _home_found)
}

@(private)
_is_file :: proc(d: ^editor.Document) -> bool {
	// Lists and directories have lines that lead somewhere; files do not.
	return d.source.follow == nil && filepath.is_abs(d.path)
}

@(private)
_find_home :: proc(data: rawptr) {
	job := (^Home_Job)(data)
	cwd, err := os.get_working_directory(context.allocator)
	job.cwd = cwd if err == nil else strings.clone(filepath.dir(job.path)) // it was deleted
	root, marked := _root_of(job.path, job.markers)
	job.root, job.marked = strings.clone(root if marked else job.cwd), marked
}

// _root_of looks for each marker in the directories above path, nearest first.
// What is above the repository belongs to something else.
@(private)
_root_of :: proc(path: string, markers: []string) -> (root: string, marked: bool) {
	above :: proc(path, top, marker: string) -> (string, bool) {
		for directory := filepath.dir(path); ; directory = filepath.dir(directory) {
			name := strings.concatenate({strings.trim_suffix(directory, "/"), "/", marker}, context.temp_allocator)
			if _, ok := disk.look(name); ok do return directory, true
			if directory == top || len(directory) <= 1 do return "", false
		}
	}
	top, in_repository := above(path, "/", REPOSITORY)
	for marker in markers {
		if directory, ok := above(path, top, marker); ok do return directory, true
	}
	return top, in_repository
}

@(private)
_home_found :: proc(data: rawptr) {
	job := (^Home_Job)(data)
	defer {
		delete(job.path)
		delete(job.cwd)
		delete(job.root)
		free(job)
	}
	c := _end_work(&job.work)
	if c == nil do return
	delete(c.cwd)
	c.cwd = strings.clone(job.cwd)
	for d, f in c.files {
		if d.id != job.document || f.path != job.path || _alive(f.server) do continue
		delete(f.root)
		f.root = strings.clone(job.root)
		f.stray = !job.marked && !_inside(f.path, job.cwd)
		f.server = nil
		_join(c, f, job.start)
		return
	}
}

@(private)
_inside :: proc(path, directory: string) -> bool {
	base := strings.trim_suffix(directory, "/")
	return len(path) > len(base) && strings.has_prefix(path, base) && path[len(base)] == '/'
}

// _join gives f the server for its command and root.
@(private)
_join :: proc(c: ^Client, f: ^File, start: Start) {
	command := _command_for(c, f.path)
	if command == "" do return
	// A file that belongs to no project is most likely looked up from one.
	if f.stray && _alive(c.recent) && c.recent.command == command do f.server = c.recent
	for s in c.servers {
		if f.server == nil && s.command == command && s.root == f.root do f.server = s
	}
	if f.server == nil {
		if start == .No do return
		f.server = new(Server)
		f.server^ = {client = c, command = strings.clone(command), root = strings.clone(f.root)}
		append(&c.servers, f.server)
	}
	s := f.server
	switch s.state {
	case .New:
		_launch(s)
	case .Gone:
		if start == .Always do _launch(s)
	case .Ready:
		_open_file(f)
	case .Starting:
	}
}
