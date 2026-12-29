package vim

// The keys of the grammar: one table says which there are, in which modes, and
// what they are for. Commands of other features have keys too; those come from
// the editor's keymap like these do.

import "core:strconv"
import "core:strings"
import "tzt:editor"
import "tzt:keys"

@(private)
Act :: enum {
	None,
	Escape,

	// Motions.
	Left, Right, Down, Up,
	Line_Start, First_Nonblank, Line_End,
	First_Line, Last_Line,
	Word, Big_Word, Word_End, Big_Word_End, Word_Back, Big_Word_Back,
	Paragraph, Paragraph_Back,
	Match, Find_Again, Find_Again_Back, Next_Line,
	Function, Function_Back, Type, Type_Back,

	// These need one more character.
	Find, Find_Back, Till, Till_Back,
	Mark, To_Mark, To_Mark_Line,
	Inside, Around,
	Replace, Register, Record, Play,

	// Surround is the s of ys, cs and ds, and S; the others wait for what is
	// to go, to change, to come, and for the rest of a tag.
	Surround, Surround_Delete, Surround_Change, Surround_With, Surround_Tag,

	Fold_Toggle, Fold_Open, Fold_Close, Fold_Open_All, Fold_Close_All,

	Cursor_Add, Cursor_Skip, Cursor_Drop,

	// Operators, and commands that are one with its motion built in.
	Delete, Change, Yank, Shift_Right, Shift_Left, Filter, Whole_Lines,
	Delete_Character, Delete_Before, Substitute, Delete_Rest, Change_Rest, Change_Line, Yank_Line,

	Insert, Append, Insert_At_Start, Append_At_End, Open_Below, Open_Above,
	Visual, Visual_Line, Visual_Block,
	Paste, Paste_Before, Join, Toggle_Case, Toggle_Comment,
	Undo, Redo, Repeat,
	Open_Parent, Command_Line,
	Search, Search_Back, Search_Next, Search_Previous, Search_Word,
	Other_End, Expand, Shrink,

	Page_Down, Page_Up, Half_Page_Down, Half_Page_Up,
	Place_Middle, Place_Top, Place_Bottom,
	Jump_Back, Jump_Forward, Previous_Document,

	// While typing.
	New_Line, Indent, Erase, Erase_After, Erase_Word, Erase_Line,
}

@(private)
Where :: enum {
	Normal,
	Visual, // all three
	Operator, // after an operator
	Insert,
}

@(private)
COMMANDS :: bit_set[Where]{.Normal, .Visual}
@(private)
MOTIONS :: bit_set[Where]{.Normal, .Visual, .Operator}

@(private)
MODES_OF := [Where][]string {
	.Normal   = {editor.NORMAL},
	.Visual   = {editor.VISUAL, editor.VISUAL_LINE, editor.VISUAL_BLOCK},
	.Operator = {editor.OPERATOR},
	.Insert   = {editor.INSERT},
}

// A count can be typed before any of them.
@(private)
GRAMMAR := [?]struct {
	act:    Act,
	places: bit_set[Where],
	keys:   string, // alternatives, apart by spaces
	help:   string,
} {
	{.Escape, MOTIONS + {.Insert}, "<Esc> <C-c> <C-[>", "give up, back to Normal mode"},

	{.Left, MOTIONS, "h <BS>", "left"},
	{.Right, MOTIONS, "l <Space>", "right"},
	{.Down, MOTIONS, "j", "down"},
	{.Up, MOTIONS, "k", "up"},
	{.Left, MOTIONS + {.Insert}, "<Left>", "left"},
	{.Right, MOTIONS + {.Insert}, "<Right>", "right"},
	{.Down, MOTIONS + {.Insert}, "<Down>", "down"},
	{.Up, MOTIONS + {.Insert}, "<Up>", "up"},
	{.Line_Start, MOTIONS, "0", "start of the line"},
	{.Line_Start, MOTIONS + {.Insert}, "<Home>", "start of the line"},
	{.First_Nonblank, MOTIONS, "^", "first character that is not blank"},
	{.Line_End, MOTIONS, "$", "end of the line"},
	{.Line_End, MOTIONS + {.Insert}, "<End>", "end of the line"},
	{.First_Line, MOTIONS, "gg", "first line, or the line of the count"},
	{.Last_Line, MOTIONS, "G", "last line, or the line of the count"},
	{.Word, MOTIONS, "w", "next word"},
	{.Big_Word, MOTIONS, "W", "next word between blanks"},
	{.Word_End, MOTIONS, "e", "end of the word"},
	{.Big_Word_End, MOTIONS, "E", "end of the word between blanks"},
	{.Word_Back, MOTIONS, "b", "word before"},
	{.Big_Word_Back, MOTIONS, "B", "word before between blanks"},
	{.Paragraph, MOTIONS, "}", "next paragraph"},
	{.Paragraph_Back, MOTIONS, "{", "paragraph before"},
	{.Match, MOTIONS, "%", "matching bracket"},
	{.Next_Line, MOTIONS, "<CR>", "open what the line names, or go down a line"},
	{.Function, MOTIONS, "]f", "next function"},
	{.Function_Back, MOTIONS, "[f", "function before"},
	{.Type, MOTIONS, "]c", "next type"},
	{.Type_Back, MOTIONS, "[c", "type before"},
	{.Find, MOTIONS, "f", "to a character in the line"},
	{.Find_Back, MOTIONS, "F", "back to a character in the line"},
	{.Till, MOTIONS, "t", "just before a character in the line"},
	{.Till_Back, MOTIONS, "T", "back to just after a character in the line"},
	{.Find_Again, MOTIONS, ";", "the last f F t or T again"},
	{.Find_Again_Back, MOTIONS, ",", "the last f F t or T the other way"},
	{.To_Mark, MOTIONS, "`", "to a mark"},
	{.To_Mark_Line, MOTIONS, "'", "to the line of a mark"},

	{.Inside, {.Visual, .Operator}, "i", "inside a word, string, bracket or block"},
	{.Around, {.Visual, .Operator}, "a", "around a word, string, bracket or block"},
	{.Whole_Lines, {.Operator}, "d c y > <lt> !", "the operator's own key again: whole lines"},
	{.Surround, {.Operator}, "s", "after y, c, d: put, change, delete brackets, quotes or a tag around"},
	{.Surround, {.Visual}, "S", "put brackets, quotes or a tag around the selection"},

	{.Delete, COMMANDS, "d", "delete"},
	{.Change, COMMANDS, "c", "change"},
	{.Yank, COMMANDS, "y", "copy"},
	{.Shift_Right, COMMANDS, ">", "indent"},
	{.Shift_Left, COMMANDS, "<lt>", "indent less"},
	{.Filter, COMMANDS, "!", "filter lines through a program"},
	{.Delete_Character, COMMANDS, "x <Del>", "delete the character"},
	{.Substitute, COMMANDS, "s", "change the character"},
	{.Delete_Before, {.Normal}, "X", "delete the character before"},
	{.Delete_Rest, {.Normal}, "D", "delete the rest of the line"},
	{.Change_Rest, {.Normal}, "C", "change the rest of the line"},
	{.Change_Line, {.Normal}, "S", "change the line"},
	{.Yank_Line, {.Normal}, "Y", "copy the line"},
	{.Replace, COMMANDS, "r", "replace by a character"},
	{.Toggle_Case, COMMANDS, "~", "upper case to lower and back"},
	{.Toggle_Comment, {.Normal}, "gcc", "comment lines or not"},
	{.Toggle_Comment, {.Visual}, "gc", "comment lines or not"},
	{.Join, COMMANDS, "J", "join lines"},
	{.Paste, COMMANDS, "p", "paste"},
	{.Paste_Before, {.Normal}, "P", "paste before"},
	{.Register, MOTIONS, "\"", "use a register for the next command"},
	{.Undo, {.Normal}, "u", "undo"},
	{.Redo, COMMANDS, "<C-r>", "redo"},
	{.Repeat, {.Normal}, ".", "the last change again"},
	{.Record, {.Normal}, "q", "record a macro, or stop"},
	{.Play, COMMANDS, "@", "play a macro"},
	{.Mark, COMMANDS, "m", "set a mark"},

	{.Insert, {.Normal}, "i", "type here"},
	{.Append, {.Normal}, "a", "type after the character"},
	{.Insert_At_Start, {.Normal}, "I", "type at the start of the line"},
	{.Insert_At_Start, {.Visual}, "I", "type before every line of the block"},
	{.Append_At_End, {.Normal}, "A", "type at the end of the line"},
	{.Open_Below, {.Normal}, "o", "new line below"},
	{.Open_Above, {.Normal}, "O", "new line above"},
	{.Visual, COMMANDS, "v", "select characters"},
	{.Visual_Line, COMMANDS, "V", "select lines"},
	{.Visual_Block, COMMANDS, "<C-v>", "select a block"},
	{.Other_End, {.Visual}, "o", "other end of the selection"},
	{.Cursor_Add, COMMANDS, "<C-n>", "select the word; again: one more cursor, at the next match"},
	{.Cursor_Skip, {.Visual}, "q", "several cursors: the next match instead of this one"},
	{.Cursor_Drop, {.Visual}, "Q", "several cursors: without the last one"},
	{.Append_At_End, {.Visual}, "A", "several cursors: type after each selection"},
	{.Expand, {.Visual}, "+", "select more"},
	{.Shrink, {.Visual}, "-", "select less again"},

	{.Command_Line, COMMANDS, ":", "command line"},
	{.Search, COMMANDS, "/", "search"},
	{.Search_Back, {.Normal}, "?", "search backwards"},
	{.Search_Next, COMMANDS, "n", "next match"},
	{.Search_Previous, COMMANDS, "N", "match before"},
	{.Search_Word, {.Normal}, "*", "search the word under the cursor"},
	{.Open_Parent, {.Normal}, "-", "directory of the file"},

	{.Page_Down, COMMANDS, "<C-f> <PageDown>", "page down"},
	{.Page_Up, COMMANDS, "<C-b> <PageUp>", "page up"},
	{.Half_Page_Down, COMMANDS, "<C-d>", "half a page down"},
	{.Half_Page_Up, COMMANDS, "<C-u>", "half a page up"},
	{.Place_Middle, COMMANDS, "zz", "cursor line to the middle"},
	{.Place_Top, COMMANDS, "zt", "cursor line to the top"},
	{.Place_Bottom, COMMANDS, "zb", "cursor line to the bottom"},
	{.Fold_Toggle, {.Normal}, "za", "close the block here, or open it"},
	{.Fold_Open, {.Normal}, "zo", "open the fold"},
	{.Fold_Close, {.Normal}, "zc", "close the block here, again: the one around it"},
	{.Fold_Open_All, {.Normal}, "zR", "open every fold"},
	{.Fold_Close_All, {.Normal}, "zM", "close every block"},
	{.Jump_Back, COMMANDS, "<C-o>", "place before the last jump"},
	{.Jump_Forward, COMMANDS, "<C-i>", "forward again"},
	{.Jump_Forward, {.Normal}, "<Tab>", "forward again"},
	{.Previous_Document, COMMANDS, "<C-^> <C-6>", "document shown before"},

	{.New_Line, {.Insert}, "<CR>", "new line"},
	{.Indent, {.Insert}, "<Tab>", "indent"},
	{.Erase, {.Insert}, "<BS>", "erase"},
	{.Erase_After, {.Insert}, "<Del>", "erase the character after"},
	{.Erase_Word, {.Insert}, "<C-w>", "erase the word before"},
	{.Erase_Line, {.Insert}, "<C-u>", "erase to the start of the line"},
}

@(private)
NEEDS_CHARACTER :: bit_set[Act]{
	.Find, .Find_Back, .Till, .Till_Back, .Mark, .To_Mark, .To_Mark_Line,
	.Inside, .Around, .Replace, .Register, .Record, .Play,
}

@(private)
_add_keys :: proc(e: ^editor.Editor) {
	for &rule in GRAMMAR {
		rest := rule.keys
		for alternative in strings.split_iterator(&rest, " ") {
			for place in rule.places {
				for mode in MODES_OF[place] do editor.add_built_in(e, mode, alternative, int(rule.act), rule.help)
			}
		}
	}
}

// _resolve adds key to the sequence being typed and returns what that means.
// more: it is not complete yet.
@(private)
_resolve :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) -> (binding: ^editor.Key_Binding, more: bool) {
	mode := editor.OPERATOR if v.operator != 0 else MODE_NAMES[v.mode]
	stroke := keys.stroke_of(key)
	v.sequence[v.typed] = stroke
	v.typed += 1
	typed := v.sequence[:v.typed]
	defer if !more do v.typed = 0
	binding, more = editor.find_key(e, mode, typed)
	if binding != nil || more do return
	// An arrow is one with Shift too. Ctrl may stay down for the rest of keys
	// that begin with it.
	last := &typed[len(typed) - 1]
	switch {
	case stroke.name == .Char && stroke.mods == {.Ctrl} && len(typed) > 1 && typed[0].mods == {.Ctrl}:
	case stroke.name != .Char && stroke.mods != {} && !(stroke.name == .Tab && .Shift in stroke.mods):
	case:
		return
	}
	last.mods = {}
	return editor.find_key(e, mode, typed)
}

// _idle tells whether no part of a command is typed yet.
@(private)
_idle :: proc(v: ^Vim) -> bool {
	return v.mode == .Normal && v.waiting == .None && v.typed == 0 && v.operator == 0 && v.count == 0 && v.reg_name == 0
}

@(private)
_command_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	if v.waiting == .Surround_Tag {
		_surround_tag_key(e, v, key)
		return
	}
	if v.waiting != .None {
		_waited(e, v, key)
		return
	}
	if c := key.char; v.typed == 0 && key.name == .Char && key.mods == {} && (c >= '1' && c <= '9' || c == '0' && v.count > 0) {
		v.count = min(v.count * 10 + int(c - '0'), 1_000_000)
		return
	}
	binding, more := _resolve(e, v, key)
	switch {
	case more:
	case binding == nil: // also gives up an operator
		_reset(v)
	case binding.kind == .Command:
		_run_bound(e, v, binding^)
	case:
		_act(e, v, Act(binding.id), key)
	}
}

// _run_bound runs the command of another feature.
@(private)
_run_bound :: proc(e: ^editor.Editor, v: ^Vim, binding: editor.Key_Binding) {
	_many_drop(v)
	if binding.jump do _record_jump(v, e.current, e.current.view.cursor)
	buf: [16]u8
	count := strconv.write_int(buf[:], i64(v.count), 10) if v.count > 0 else ""
	arguments, _ := strings.replace_all(binding.arguments, editor.COUNT, count, context.temp_allocator)
	_reset(v)
	editor.run(e, binding.command, arguments)
}

@(private)
_act :: proc(e: ^editor.Editor, v: ^Vim, act: Act, key: keys.Key) {
	if act == .Record && v.macro_reg != 0 {
		idx := v.macro_reg - 'a'
		_forget_keys(&v.macros[idx])
		v.macros[idx], v.macro_buf = v.macro_buf, v.macros[idx]
		v.macro_reg = 0
		_reset(v)
		return
	}
	t := text_of(e)
	if (act == .Inside || act == .Around) && v.mode == .Visual && _many_act(e, v, &t, act) do return
	if act == .Replace {
		at := e.current.view.cursor
		if _is_visual(v) do at, _, _ = _selected(e, v, &t)
		if editor.refuses(e, at) {
			_reset(v)
			return
		}
	}
	if act in NEEDS_CHARACTER {
		v.waiting = act
		return
	}
	#partial switch act {
	case .Cursor_Add, .Cursor_Skip, .Cursor_Drop:
		_cursor_key(e, v, &t, act)
		return
	case .Whole_Lines:
		if key.char != v.operator {
			_reset(v)
			return
		}
	}
	if _many_act(e, v, &t, act) do return
	if m, ok, is_motion := _motion(e, v, &t, act); is_motion {
		_move(e, v, &t, m, ok)
		return
	}
	if act == .Whole_Lines {
		_whole_lines(e, v, &t)
	} else if v.mode == .Normal {
		_action(e, v, &t, act)
	} else {
		_visual_action(e, v, &t, act, key.char)
	}
}
