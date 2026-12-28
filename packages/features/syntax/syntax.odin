package syntax

// Syntax highlighting via kernel document hooks. Files up to MAX_FILE_BYTES are
// highlighted whole by a job. Larger ones get only a window around the view,
// when it is drawn. A window does not know what came before it, so one that
// starts inside a multi-line comment or string is styled as if it were code.

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:rope"

MAX_FILE_BYTES :: 128 * 1024

// The window around the top of the view, before it is widened to whole lines.
// An edit highlights it again within the frame, so its size is time per key.
WINDOW_BEFORE :: 8 * 1024
WINDOW_AFTER :: 16 * 1024
// A window is widened by at most this much at each end; in longer lines it
// starts or ends inside the line.
WINDOW_SNAP :: 4 * 1024
WINDOW_MAX :: WINDOW_BEFORE + WINDOW_AFTER + 2 * WINDOW_SNAP
// The top must stay this far inside the window. After it, there must be room
// for everything the screen shows.
MARGIN_BEFORE :: 4 * 1024
MARGIN_AFTER :: 12 * 1024

Lang :: enum {
	None,
	Odin,
	C_Cpp,
	Rust,
	Go,
	Python,
	JS_TS,
	Shell,
	JSON,
	Nix,
}

@(private)
Custom_Lang :: struct {
	exts: [dynamic]string,
	spec: Lang_Spec,
}

Syntax :: struct {
	e:           ^editor.Editor,
	docs:        map[^editor.Document]Doc_State,
	custom:      [dynamic]Custom_Lang,
	next_id:     u64,
	active_jobs: int,
	removed:     bool,
	spans:       [dynamic]editor.Span, // reused for every window
}

// Window is the part [start, end) of a large document that has spans.
@(private)
Window :: struct {
	start, end: int, // end 0: there is none
	version:    u64,
}

@(private)
Doc_State :: struct {
	id:              u64,
	spec:            Lang_Spec,
	shell_hash:      bool,
	backtick_escape: bool,
	in_flight:       bool,
	pending:         bool,
	current_job:     ^Syntax_Job,
	window:          Window,
}

@(private)
Syntax_Job :: struct {
	syntax:          ^Syntax,
	doc:             ^editor.Document,
	doc_id:          u64,
	spec:            Lang_Spec,
	shell_hash:      bool,
	backtick_escape: bool,
	text:            ^rope.Node,
	version:         u64,
	theme:           editor.Theme,
	spans:           [dynamic]editor.Span,
	cancelled:       bool,
}

@(private)
Single_Quote_Mode :: enum {
	None,
	Char_Or_Escape,
	Rust_Char,
	String_Escape,
	String_Raw,
}

@(private)
Lang_Spec :: struct {
	keywords:      string,
	types:         string,
	line_comment:  string,
	block_comment: bool,
	nested_block:  bool,
	single_quote:  Single_Quote_Mode,
	backtick:      bool,
	triple_quotes: bool,
	nix_strings:   bool,
	pascal_types:  bool,
}

@(private)
SPECS := [Lang]Lang_Spec{
	.None = {},
	.Odin = {
		keywords = "asm auto_cast bit_field bit_set break case cast context continue defer distinct do dynamic else enum fallthrough false for foreign if import in map matrix nil not_in or_break or_continue or_else or_return package proc return struct switch transmute true union using when where",
		types = "any b16 b32 b64 b8 bool byte complex128 complex32 complex64 cstring f16 f32 f64 i128 i16 i32 i64 i8 int quaternion128 quaternion256 quaternion64 rawptr rune string typeid u128 u16 u32 u64 u8 uint uintptr",
		line_comment = "//", block_comment = true, nested_block = true,
		single_quote = .Char_Or_Escape, backtick = true, pascal_types = true,
	},
	.C_Cpp = {
		keywords = "alignof auto break case catch class const constexpr continue decltype default delete do else enum explicit extern false final for friend goto if inline mutable namespace new noexcept nullptr operator override private protected public register restrict return signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual volatile while",
		types = "FILE bool char char16_t char32_t char8_t double float int int16_t int32_t int64_t int8_t long ptrdiff_t short size_t ssize_t uint16_t uint32_t uint64_t uint8_t void wchar_t",
		line_comment = "//", block_comment = true,
		single_quote = .Char_Or_Escape, pascal_types = true,
	},
	.Rust = {
		keywords = "Self as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self static struct super trait true type unsafe use where while",
		types = "Box Option Result String Vec bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize",
		line_comment = "//", block_comment = true, nested_block = true,
		single_quote = .Rust_Char, pascal_types = true,
	},
	.Go = {
		keywords = "break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var",
		types = "any bool byte comparable complex128 complex64 error float32 float64 int int16 int32 int64 int8 rune string uint uint16 uint32 uint64 uint8 uintptr",
		line_comment = "//", block_comment = true,
		single_quote = .Char_Or_Escape, backtick = true, pascal_types = true,
	},
	.Python = {
		keywords = "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield",
		types = "bool bytearray bytes complex dict float frozenset int list object set str tuple type",
		line_comment = "#", single_quote = .String_Escape,
		triple_quotes = true, pascal_types = true,
	},
	.JS_TS = {
		keywords = "as async await break case catch class const continue debugger default delete do else enum export extends false finally for from function if implements import in instanceof interface let new null of package private protected public readonly return static super switch this throw true try type typeof undefined var void while with yield",
		types = "Array Map Promise Record Set any bigint boolean never number object string symbol unknown",
		line_comment = "//", block_comment = true,
		single_quote = .String_Escape, backtick = true, pascal_types = true,
	},
	.Shell = {
		keywords = "break case continue coproc declare do done elif else esac exit export false fi for function if in local readonly return select then time true typeset unset until while",
		line_comment = "#",
		single_quote = .String_Raw, backtick = true,
	},
	.JSON = {
		keywords = "false null true",
	},
	.Nix = {
		keywords = "abort assert else false if import in inherit let null or rec then throw true with",
		line_comment = "#",
		block_comment = true, nix_strings = true,
	},
}

add :: proc(e: ^editor.Editor) -> ^Syntax {
	for spec in SPECS do assert(_is_sorted(spec.keywords) && _is_sorted(spec.types), "syntax: words are not sorted")
	s := new(Syntax)
	s.e = e
	_load_custom_specs(s)
	editor.add_hook(e, {
		on_open   = _on_open_or_change,
		on_change = _on_open_or_change,
		on_close  = _on_close,
		on_view   = _on_view,
		data      = s,
	})
	e.highlight = {run = _highlight, data = s}
	return s
}

// LANGUAGE_NAMES are those that are not also what file names end with.
@(private)
LANGUAGE_NAMES := [?][2]string {
	{"bash", ".sh"}, {"c++", ".cpp"}, {"golang", ".go"}, {"javascript", ".js"}, {"jsonc", ".json"},
	{"python", ".py"}, {"python3", ".py"}, {"rust", ".rs"}, {"shell", ".sh"}, {"typescript", ".ts"},
}

@(private)
_highlight :: proc(data: rawptr, language: string, text: []u8, out: ^[dynamic]editor.Span) {
	s := (^Syntax)(data)
	name := strings.to_lower(language, context.temp_allocator)
	path := strings.concatenate({"code.", name}, context.temp_allocator)
	for known in LANGUAGE_NAMES do if known[0] == name do path = known[1]
	if spec, shell_hash, backtick_escape, ok := _spec_for_path(s, path); ok {
		tokenize_spec(text, &spec, s.e.theme, out, nil, shell_hash, backtick_escape)
	}
}

remove :: proc(s: ^Syntax) {
	if s == nil do return
	s.removed = true
	s.e.highlight = {}
	for _, &st in s.docs {
		if st.current_job != nil do sync.atomic_store(&st.current_job.cancelled, true)
	}
	for s.active_jobs > 0 do editor.collect(s.e, wait = true)
	for &cl in s.custom {
		for ext in cl.exts do delete(ext)
		delete(cl.exts)
		delete(cl.spec.keywords)
		delete(cl.spec.types)
		delete(cl.spec.line_comment)
	}
	delete(s.custom)
	delete(s.docs)
	delete(s.spans)
	free(s)
}

lang_for_path :: proc(path: string) -> Lang {
	switch filepath.ext(path) {
	case ".odin":
		return .Odin
	case ".c", ".h", ".cpp", ".hpp", ".cc", ".hh", ".cxx", ".hxx":
		return .C_Cpp
	case ".rs":
		return .Rust
	case ".go":
		return .Go
	case ".py":
		return .Python
	case ".js", ".ts", ".jsx", ".tsx", ".mjs", ".cjs":
		return .JS_TS
	case ".sh", ".bash", ".zsh":
		return .Shell
	case ".json":
		return .JSON
	case ".nix":
		return .Nix
	}
	return .None
}

tokenize :: proc(text: []u8, lang: Lang, theme: editor.Theme, out: ^[dynamic]editor.Span, cancelled: ^bool = nil) {
	if lang == .None || len(text) == 0 do return
	spec := SPECS[lang]
	tokenize_spec(text, &spec, theme, out, cancelled, lang == .Shell, lang == .JS_TS)
}

tokenize_spec :: proc(
	text: []u8,
	spec: ^Lang_Spec,
	theme: editor.Theme,
	out: ^[dynamic]editor.Span,
	cancelled: ^bool = nil,
	shell_hash := false,
	backtick_escape := false,
) {
	if spec == nil || len(text) == 0 do return
	n := len(text)
	i := 0
	iters := 0
	known: Word_Filter
	_add_words(&known, spec.keywords)
	_add_words(&known, spec.types)
	for i < n {
		iters += 1
		if cancelled != nil && (iters & 255) == 0 && sync.atomic_load(cancelled) do return
		b := text[i]

		if len(spec.line_comment) > 0 && _starts_with(text, i, spec.line_comment) {
			if !shell_hash || i == 0 || (text[i - 1] != '$' && text[i - 1] != '{') {
				start := i
				i += len(spec.line_comment)
				for i < n && text[i] != '\n' do i += 1
				append(out, editor.Span{start, i, theme.comment})
				continue
			}
		}

		if spec.block_comment && i + 1 < n && b == '/' && text[i + 1] == '*' {
			end := _scan_block_comment(text, i, spec.nested_block)
			append(out, editor.Span{i, end, theme.comment})
			i = end
			continue
		}

		if spec.triple_quotes && (b == '"' || b == '\'') && i + 2 < n && text[i + 1] == b && text[i + 2] == b {
			end := _scan_triple_quote(text, i, b)
			append(out, editor.Span{i, end, theme.string_lit})
			i = end
			continue
		}

		if spec.nix_strings && b == '\'' && i + 1 < n && text[i + 1] == '\'' {
			end := _scan_nix_string(text, i)
			append(out, editor.Span{i, end, theme.string_lit})
			i = end
			continue
		}

		if b == '"' {
			end := _scan_quoted(text, i, '"', escape = true, single_line = false)
			append(out, editor.Span{i, end, theme.string_lit})
			i = end
			continue
		}

		if spec.backtick && b == '`' {
			end := _scan_quoted(text, i, '`', escape = backtick_escape, single_line = false)
			append(out, editor.Span{i, end, theme.string_lit})
			i = end
			continue
		}

		if b == '\'' && spec.single_quote != .None {
			if end, ok := _scan_single_quote(text, i, spec.single_quote); ok {
				append(out, editor.Span{i, end, theme.string_lit})
				i = end
				continue
			}
		}

		if b >= '0' && b <= '9' {
			start := i
			i += 1
			for i < n {
				c := text[i]
				if _is_ident_cont(c) {
					i += 1
				} else if c == '.' && i + 1 < n && text[i + 1] >= '0' && text[i + 1] <= '9' {
					i += 1
				} else {
					break
				}
			}
			append(out, editor.Span{start, i, theme.number})
			continue
		}

		if _is_ident_start(b) {
			start := i
			i += 1
			for i < n && _is_ident_cont(text[i]) do i += 1
			if style, ok := _classify_word(text, i, string(text[start:i]), spec, &known, theme); ok {
				append(out, editor.Span{start, i, style})
			}
			continue
		}

		i += 1
	}
}

@(private)
_spec_for_path :: proc(s: ^Syntax, path: string) -> (spec: Lang_Spec, shell_hash, backtick_escape, ok: bool) {
	ext := filepath.ext(path)
	if ext != "" {
		for &cl in s.custom {
			for e in cl.exts do if e == ext {
				return cl.spec, false, false, true
			}
		}
	}
	lang := lang_for_path(path)
	if lang == .None do return {}, false, false, false
	return SPECS[lang], lang == .Shell, lang == .JS_TS, true
}

@(private)
_on_open_or_change :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	s := (^Syntax)(data)
	if s.removed || d == nil do return
	spec, shell_hash, backtick_escape, ok := _spec_for_path(s, d.path)
	if !ok {
		if st, has := &s.docs[d]; has {
			if st.current_job != nil do sync.atomic_store(&st.current_job.cancelled, true)
			delete_key(&s.docs, d)
		}
		editor.clear_spans(d, "syntax")
		return
	}
	state, exists := &s.docs[d]
	if !exists {
		s.next_id += 1
		s.docs[d] = Doc_State{id = s.next_id, spec = spec, shell_hash = shell_hash, backtick_escape = backtick_escape}
		state = &s.docs[d]
	} else {
		state.spec = spec
		state.shell_hash = shell_hash
		state.backtick_escape = backtick_escape
	}
	if rope.length(d.text) > MAX_FILE_BYTES {
		state.pending = false
		if state.current_job != nil do sync.atomic_store(&state.current_job.cancelled, true)
		// Free the spans of the whole file. Those of a window are few, and
		// _on_view replaces them.
		if state.window.end == 0 do editor.clear_spans(d, "syntax")
		return
	}
	state.window = {}
	if state.in_flight {
		if state.current_job != nil do sync.atomic_store(&state.current_job.cancelled, true)
		state.pending = true
		return
	}
	_schedule(s, d, state)
}

// _on_view highlights what a large document shows, unless its window still
// covers that.
@(private)
_on_view :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	s := (^Syntax)(data)
	size := rope.length(d.text)
	if s.removed || size <= MAX_FILE_BYTES do return
	state, ok := &s.docs[d]
	if !ok do return
	top := clamp(d.view.top, 0, size)
	if state.window.version == d.version && _covers(state.window, top, size) do return

	start, end := _window_around(d.text, top)
	buf: [WINDOW_MAX]u8 = ---
	clear(&s.spans)
	tokenize_spec(rope.read(d.text, start, buf[:end - start]), &state.spec, e.theme, &s.spans, nil, state.shell_hash, state.backtick_escape)
	for &span in s.spans {
		span.start += start
		span.end += start
	}
	editor.set_spans(d, "syntax", d.version, s.spans[:])
	state.window = {start, end, d.version}
}

@(private)
_covers :: proc(w: Window, top, size: int) -> bool {
	if w.end == 0 do return false
	before := w.start == 0 || top >= w.start + MARGIN_BEFORE
	after := w.end == size || top + MARGIN_AFTER <= w.end
	return before && after
}

// _window_around returns the window for a view that starts at top. It holds
// at most WINDOW_MAX bytes.
@(private)
_window_around :: proc(text: ^rope.Node, top: int) -> (start, end: int) {
	start = max(top - WINDOW_BEFORE, 0)
	end = min(top + WINDOW_AFTER, rope.length(text))
	line_start := rope.line_start(text, rope.line_of(text, start))
	line_end := rope.line_end(text, rope.line_of(text, end))
	if start - line_start <= WINDOW_SNAP do start = line_start
	if line_end - end <= WINDOW_SNAP do end = line_end
	return
}

@(private)
_on_close :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	s := (^Syntax)(data)
	if st, ok := &s.docs[d]; ok {
		if st.current_job != nil do sync.atomic_store(&st.current_job.cancelled, true)
		delete_key(&s.docs, d)
	}
}

@(private)
_schedule :: proc(s: ^Syntax, d: ^editor.Document, state: ^Doc_State) {
	job := new(Syntax_Job)
	job.syntax = s
	job.doc = d
	job.doc_id = state.id
	job.spec = state.spec
	job.shell_hash = state.shell_hash
	job.backtick_escape = state.backtick_escape
	job.text = rope.retain(d.text)
	job.version = d.version
	job.theme = s.e.theme
	state.in_flight = true
	state.pending = false
	state.current_job = job
	s.active_jobs += 1
	jobs.start(&s.e.jobs, job, _work, _done)
}

@(private)
_work :: proc(data: rawptr) {
	job := (^Syntax_Job)(data)
	if sync.atomic_load(&job.cancelled) do return
	size := rope.length(job.text)
	if size == 0 || size > MAX_FILE_BYTES do return
	buf := make([]u8, size)
	defer delete(buf)
	read_slice := rope.read(job.text, 0, buf)
	tokenize_spec(read_slice, &job.spec, job.theme, &job.spans, &job.cancelled, job.shell_hash, job.backtick_escape)
}

@(private)
_done :: proc(data: rawptr) {
	job := (^Syntax_Job)(data)
	s := job.syntax
	defer {
		rope.release(&s.e.pool, job.text)
		delete(job.spans)
		free(job)
	}
	s.active_jobs -= 1
	if s.removed do return
	state, ok := &s.docs[job.doc]
	if !ok || state.id != job.doc_id do return
	state.in_flight = false
	if state.current_job == job do state.current_job = nil
	if !sync.atomic_load(&job.cancelled) && rope.length(job.doc.text) <= MAX_FILE_BYTES {
		editor.set_spans(job.doc, "syntax", job.version, job.spans[:])
	}
	if state.pending {
		state.pending = false
		if rope.length(job.doc.text) <= MAX_FILE_BYTES do _schedule(s, job.doc, state)
	}
}

@(private)
_starts_with :: proc(text: []u8, at: int, prefix: string) -> bool {
	if at + len(prefix) > len(text) do return false
	for k in 0 ..< len(prefix) do if text[at + k] != prefix[k] do return false
	return true
}

@(private)
_scan_block_comment :: proc(text: []u8, start: int, nested: bool) -> int {
	i := start + 2
	depth := 1
	for i < len(text) && depth > 0 {
		if nested && i + 1 < len(text) && text[i] == '/' && text[i + 1] == '*' {
			depth += 1
			i += 2
		} else if i + 1 < len(text) && text[i] == '*' && text[i + 1] == '/' {
			depth -= 1
			i += 2
		} else {
			i += 1
		}
	}
	return i
}

@(private)
_scan_triple_quote :: proc(text: []u8, start: int, quote: u8) -> int {
	i := start + 3
	for i < len(text) {
		if text[i] == '\\' && i + 1 < len(text) {
			i += 2
			continue
		}
		if i + 2 < len(text) && text[i] == quote && text[i + 1] == quote && text[i + 2] == quote {
			return i + 3
		}
		i += 1
	}
	return i
}

@(private)
_scan_nix_string :: proc(text: []u8, start: int) -> int {
	i := start + 2
	for i < len(text) {
		if i + 1 < len(text) && text[i] == '\'' && text[i + 1] == '\'' {
			if i + 2 < len(text) && (text[i + 2] == '\'' || text[i + 2] == '$' || text[i + 2] == '\\') {
				i += 3
				continue
			}
			return i + 2
		}
		i += 1
	}
	return i
}

@(private)
_scan_quoted :: proc(text: []u8, start: int, quote: u8, escape, single_line: bool) -> int {
	i := start + 1
	for i < len(text) {
		c := text[i]
		if escape && c == '\\' && i + 1 < len(text) {
			if single_line && text[i + 1] == '\n' do return i + 1
			i += 2
			continue
		}
		if c == quote do return i + 1
		if single_line && c == '\n' do return i
		i += 1
	}
	return i
}

@(private)
_scan_single_quote :: proc(text: []u8, start: int, mode: Single_Quote_Mode) -> (int, bool) {
	switch mode {
	case .None:
		return start, false
	case .String_Escape:
		return _scan_quoted(text, start, '\'', escape = true, single_line = false), true
	case .String_Raw:
		return _scan_quoted(text, start, '\'', escape = false, single_line = false), true
	case .Char_Or_Escape:
		return _scan_quoted(text, start, '\'', escape = true, single_line = true), true
	case .Rust_Char:
		n := len(text)
		if start + 1 >= n do return start, false
		if text[start + 1] == '\\' {
			end := _scan_quoted(text, start, '\'', escape = true, single_line = true)
			if end > start + 2 && end - start <= 12 && text[end - 1] == '\'' do return end, true
			return start, false
		}
		limit := min(start + 6, n)
		for k in start + 2 ..< limit {
			if text[k] == '\n' do break
			if text[k] == '\'' do return k + 1, true
		}
		return start, false
	}
	return start, false
}

@(private)
_is_ident_start :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

@(private)
_is_ident_cont :: proc(c: u8) -> bool {
	return _is_ident_start(c) || (c >= '0' && c <= '9')
}

// _has_word finds word in list, whose words are sorted by their bytes and
// separated by one space.
@(private)
_has_word :: proc(list, word: string) -> bool {
	lo, hi := 0, len(list)
	for lo < hi {
		start := lo + (hi - lo) / 2
		for start > lo && list[start - 1] != ' ' do start -= 1
		end := start
		for end < hi && list[end] != ' ' do end += 1
		switch strings.compare(word, list[start:end]) {
		case 0:
			return true
		case -1:
			hi = max(start - 1, lo)
		case:
			lo = end + 1
		}
	}
	return false
}

@(private)
_is_sorted :: proc(list: string) -> bool {
	rest, previous := list, ""
	for word in strings.split_iterator(&rest, " ") {
		if word <= previous do return false
		previous = word
	}
	return true
}

// Word_Filter tells at once that most words are in no list: a bit for the length
// is set where the first and the last byte lead to. What it lets through may
// still be in none.
@(private)
Word_Filter :: [128]u32

@(private)
_filter_bit :: proc(word: string) -> (index: int, bit: u32) {
	return (int(word[0]) + 31 * int(word[len(word) - 1])) % len(Word_Filter), 1 << uint(min(len(word), 31))
}

@(private)
_add_words :: proc(filter: ^Word_Filter, list: string) {
	rest := list
	for word in strings.split_iterator(&rest, " ") {
		if word == "" do continue
		index, bit := _filter_bit(word)
		filter[index] |= bit
	}
}

@(private)
_classify_word :: proc(text: []u8, after: int, word: string, spec: ^Lang_Spec, known: ^Word_Filter, theme: editor.Theme) -> (editor.Style, bool) {
	if index, bit := _filter_bit(word); known[index] & bit != 0 {
		if _has_word(spec.keywords, word) do return theme.keyword, true
		if _has_word(spec.types, word) do return theme.type_name, true
	}
	j := after
	for j < len(text) && (text[j] == ' ' || text[j] == '\t') do j += 1
	if j < len(text) && text[j] == '(' do return theme.function, true
	if spec.pascal_types && word[0] >= 'A' && word[0] <= 'Z' {
		for k in 1 ..< len(word) {
			if word[k] >= 'a' && word[k] <= 'z' do return theme.type_name, true
		}
	}
	return {}, false
}

@(private)
_load_custom_specs :: proc(s: ^Syntax) {
	dir, ok := disk.config_path("TZT_SYNTAX_DIR", "syntax")
	if !ok do return
	dp := posix.opendir(disk.c_path(dir))
	if dp == nil do return
	defer posix.closedir(dp)
	for entry := posix.readdir(dp); entry != nil; entry = posix.readdir(dp) {
		name := string(cstring(&entry.d_name[0]))
		if !strings.has_suffix(name, ".conf") do continue
		full := strings.join({dir, name}, "/", context.temp_allocator)
		data, err := os.read_entire_file(full, context.temp_allocator)
		if err != nil do continue
		if cl, parsed := _parse_recipe(string(data)); parsed {
			append(&s.custom, cl)
		}
	}
}

@(private)
_sort_words :: proc(raw: string) -> string {
	words := make([dynamic]string, context.temp_allocator)
	for w in strings.fields(raw, context.temp_allocator) do append(&words, w)
	if len(words) == 0 do return ""
	slice.sort(words[:])
	// Deduplicate so binary search never sees duplicates.
	out := make([dynamic]string, 0, len(words), context.temp_allocator)
	for w in words {
		if len(out) == 0 || out[len(out) - 1] != w do append(&out, w)
	}
	return strings.join(out[:], " ")
}

@(private)
_parse_recipe :: proc(body: string) -> (cl: Custom_Lang, ok: bool) {
	rest := body
	for raw_line in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw_line)
		if line == "" || strings.has_prefix(line, "#") do continue
		key, sep, val := strings.partition(line, "=")
		if sep == "" do continue
		key = strings.trim_space(key)
		val = strings.trim_space(val)
		switch key {
		case "ext":
			for e in strings.fields(val, context.temp_allocator) {
				if strings.has_prefix(e, ".") do append(&cl.exts, strings.clone(e))
			}
		case "line-comment":
			delete(cl.spec.line_comment)
			cl.spec.line_comment = strings.clone(val)
		case "block-comment":
			cl.spec.block_comment = val == "true" || val == "on"
		case "nested-block":
			cl.spec.nested_block = val == "true" || val == "on"
		case "backtick":
			cl.spec.backtick = val == "true" || val == "on"
		case "triple-quotes":
			cl.spec.triple_quotes = val == "true" || val == "on"
		case "pascal-types":
			cl.spec.pascal_types = val == "true" || val == "on"
		case "single-quote":
			switch val {
			case "none":   cl.spec.single_quote = .None
			case "char":   cl.spec.single_quote = .Char_Or_Escape
			case "rust":   cl.spec.single_quote = .Rust_Char
			case "escape": cl.spec.single_quote = .String_Escape
			case "raw":    cl.spec.single_quote = .String_Raw
			}
		case "keywords":
			delete(cl.spec.keywords)
			cl.spec.keywords = _sort_words(val)
		case "types":
			delete(cl.spec.types)
			cl.spec.types = _sort_words(val)
		}
	}
	if len(cl.exts) == 0 {
		delete(cl.spec.line_comment)
		delete(cl.spec.keywords)
		delete(cl.spec.types)
		return {}, false
	}
	return cl, true
}
