package all

// The features tzt ships with, in the order they are asked for a document.

import "tzt:editor"
import "tzt:features/buffers"
import "tzt:features/chrome"
import "tzt:features/config"
import "tzt:features/directory"
import "tzt:features/ex"
import "tzt:features/file"
import "tzt:features/git"
import "tzt:features/lsp"
import "tzt:features/project"
import "tzt:features/provider"
import "tzt:features/recovery"
import "tzt:features/search"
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
}

add :: proc(e: ^editor.Editor) -> All {
	p := provider.add(e) // first: user CLI sources can add or override schemes
	git.add(e)
	directory.add(e)
	file.add(e) // last: it also takes names that do not exist yet
	chrome.add(e)
	ex.add(e)
	buffers.add(e)
	project.add(e)
	recovery.add(e)
	splits.add(e)
	v := vim.add(e)
	l := lsp.add(e)
	c := config.add(e)
	sy := syntax.add(e)
	return {v, search.add(e), c, sy, l, p}
}

remove :: proc(a: All) {
	lsp.remove(a.lsp)
	syntax.remove(a.syntax)
	config.remove(a.config)
	vim.remove(a.vim)
	search.remove(a.search)
	provider.remove(a.provider)
}

recover :: proc(e: ^editor.Editor) -> int {
	return recovery.save_modified(e)
}
