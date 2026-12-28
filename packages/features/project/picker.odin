package project

// The prompt of :pick, which narrows the files down while typing.

import "core:slice"
import "core:strings"
import "tzt:editor"
import "tzt:pattern"

@(private)
Picker_State :: struct {
	root:  string,
	files: [dynamic]string,
}

@(private)
Scored :: struct {
	path:  string,
	score: int,
}

// _pick opens the prompt with the files s found.
@(private)
_pick :: proc(s: ^Search) {
	picker := new_clone(Picker_State{strings.clone(s.root), s.names})
	s.names = {}
	label := "pick (there are more files)> " if s.full else "pick> "
	editor.ask(s.e, label, picker, _pick_submit, nil, _pick_change, _pick_nav, _pick_close, text = s.query)
	_pick_change(s.e, picker, s.query)
}

@(private)
_fuzzy_score :: proc(path, query: string, ignore_case: bool) -> (score: int, ok: bool) {
	if query == "" do return 0, true
	qi := 0
	prev_match := -2
	for pi := 0; pi < len(path) && qi < len(query); pi += 1 {
		a, b := path[pi], query[qi]
		if ignore_case {
			if a >= 'A' && a <= 'Z' do a += 'a' - 'A'
			if b >= 'A' && b <= 'Z' do b += 'a' - 'A'
		}
		if a == b {
			score += 10
			if pi == prev_match + 1 do score += 15
			if pi == 0 || path[pi - 1] == '/' || path[pi - 1] == '_' || path[pi - 1] == '-' do score += 12
			prev_match = pi
			qi += 1
		}
	}
	if qi < len(query) do return 0, false
	return score * 100 - len(path), true
}

@(private)
_pick_change :: proc(e: ^editor.Editor, data: rawptr, query: string) {
	p := (^Picker_State)(data)
	q := strings.trim_space(query)
	ignore_case := !pattern.has_capital(q, false)
	scored := make([dynamic]Scored, context.temp_allocator)
	for f in p.files {
		if s, ok := _fuzzy_score(f, q, ignore_case); ok {
			append(&scored, Scored{f, s})
		}
	}
	slice.sort_by(scored[:], proc(a, b: Scored) -> bool {
		if a.score != b.score do return a.score > b.score
		return a.path < b.path
	})
	limit := min(len(scored), 50)
	items := make([]string, limit, context.temp_allocator)
	for i in 0 ..< limit do items[i] = scored[i].path
	editor.popup_show(e, .Bottom, items, 0, 12)
}

@(private)
_pick_nav :: proc(e: ^editor.Editor, _: rawptr, delta: int) -> bool {
	editor.popup_move(e, delta)
	return true
}

@(private)
_pick_submit :: proc(e: ^editor.Editor, data: rawptr, _: string) {
	p := (^Picker_State)(data)
	selected, ok := editor.popup_selected(e)
	if !ok do return
	editor.open(e, _full_path(p.root, selected))
}

@(private)
_pick_close :: proc(e: ^editor.Editor, data: rawptr) {
	editor.popup_close(e)
	p := (^Picker_State)(data)
	if p == nil do return
	_free_names(&p.files)
	delete(p.root)
	free(p)
}
