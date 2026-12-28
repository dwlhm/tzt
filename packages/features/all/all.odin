package all

// The features tzt ships with, in the order they are asked for a document.

import "tzt:editor"
import "tzt:features/agent"
import "tzt:features/buffers"
import "tzt:features/chrome"
import "tzt:features/config"
import "tzt:features/directory"
import "tzt:features/ex"
import "tzt:features/file"
import "tzt:features/git"
import "tzt:features/images"
import "tzt:features/lists"
import "tzt:features/lsp"
import "tzt:features/markdown"
import "tzt:features/project"
import "tzt:features/provider"
import "tzt:features/recovery"
import "tzt:features/search"
import "tzt:features/session"
import "tzt:features/splits"
import "tzt:features/syntax"
import "tzt:features/vim"

All :: struct {
	vim:      ^vim.Vim,
	search:   ^search.Search,
	config:   ^config.Config,
	syntax:   ^syntax.Syntax,
	lsp:      ^lsp.Client,
	provider: ^provider.Provider,
	project:  ^project.Project,
	lists:    ^lists.Lists,
	buffers:  ^buffers.Buffers,
	files:    ^file.Files,
	git:      ^git.Git,
	session:  ^session.Session,
	agent:    ^agent.Agent,
	markdown: ^markdown.Markdown,
	images:   ^images.Images,
}

add :: proc(e: ^editor.Editor) -> All {
	p := provider.add(e) // first: user CLI sources can add or override schemes
	im := images.add(e) // before all that makes decor
	g := git.add(e)
	ag := agent.add(e)
	directory.add(e)
	f := file.add(e) // last: it also takes names that do not exist yet
	chrome.add(e)
	ex.add(e)
	b := buffers.add(e)
	pr := project.add(e)
	li := lists.add(e)
	recovery.add(e)
	splits.add(e)
	v := vim.add(e)
	l := lsp.add(e)
	s := session.add(e)
	c := config.add(e)
	sy := syntax.add(e)
	return {v, search.add(e), c, sy, l, p, pr, li, b, f, g, s, ag, markdown.add(e), im}
}

remove :: proc(a: All) {
	agent.remove(a.agent)
	markdown.remove(a.markdown)
	images.remove(a.images)
	project.remove(a.project)
	lists.remove(a.lists)
	buffers.remove(a.buffers)
	file.remove(a.files)
	git.remove(a.git)
	session.remove(a.session)
	lsp.remove(a.lsp)
	syntax.remove(a.syntax)
	config.remove(a.config)
	vim.remove(a.vim)
	search.remove(a.search)
	provider.remove(a.provider)
}

// begin is called once after add; named: the person gave something to open.
begin :: proc(a: All, named: bool) {
	images.begin()
	session.begin(a.session, named)
}

// leave is called once at the end, and returns what went wrong, or "".
leave :: proc(a: All) -> string {
	problem := session.leave(a.session)
	agent.leave(a.agent) // last: it may have to wait for a program to end
	return problem
}

recover :: proc(e: ^editor.Editor) -> int {
	return recovery.save_modified(e)
}
