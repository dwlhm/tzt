# Keys and commands

In tzt itself `:keys` and `:commands` show these lists, with your own keys and
sources in them.

## Normal and Visual mode

### Moving

| Key | Where it goes |
| --- | --- |
| `h` `j` `k` `l`, arrows | Left, down, up, right |
| `w` `b` `e`, `W` `B` `E` | Next word, word before, end of the word; capitals: between blanks |
| `0` `^` `$`, `Home` `End` | Start of the line, first character that is not blank, end |
| `gg` `G` | First / last line, or the line of the count |
| `{` `}` | Paragraph before / next |
| `f` `t` `F` `T`, then `;` `,` | To a character in the line; again, or the other way |
| `%` | Matching bracket |
| `]f` `[f`, `]c` `[c` | Next / previous function; type |
| `]h` `[h` | Next / previous change against git |
| `]d` `[d` | Next / previous error or warning |
| `]q` `[q` | Next / previous place of the last list |
| `` `a `` `'a` | To mark `a`; to its line |
| `Ctrl-o` `Ctrl-i` | Before the last jump; forward again |
| `Ctrl-^` | The file shown before |
| `Ctrl-d` `Ctrl-u`, `Ctrl-f` `Ctrl-b` | Half a page down / up; a page |
| `zt` `zz` `zb` | Scroll this line to the top, middle, bottom |

### Editing

| Key | What it does |
| --- | --- |
| `d` `c` `y` `>` `<` `!` and a target | Delete, change, copy, indent, indent less, filter |
| `dd` `cc` `yy` `>>` `<<` `!!` | The same for the line |
| `x` `X` `s` | Delete the character, the one before; change it |
| `D` `C` `S` `Y` | Delete or change the rest of the line; change, copy the line |
| `r` `~` `J` | Replace a character, change its case, join lines |
| `gcc`, `gc` (Visual) | Comment or not |
| `ys` `cs` `ds`, `S` (Visual) | Put, change, delete what is around |
| `p` `P` | Paste after / before |
| `"a` | Use register `a` for the next key; `"+` is the system clipboard |
| `u` `Ctrl-r` | Undo, redo |
| `.` | The last change again |
| `qa` … `q`, `@a`, `@@` | Record a macro, play it, play the last one |
| `ma` | Set mark `a` |
| `i` `a` `I` `A` `o` `O` | Type before, after, at the start, at the end, on a new line |

### Selecting

| Key | What it does |
| --- | --- |
| `v` `V` `Ctrl-v` | Characters, lines, a block |
| `o` | Other end of the selection |
| `+` `-` | Select more / less, by the structure of the code |
| `I` (block) | Type before every line of it |
| `Ctrl-n`, then `q` `Q` | One more cursor at the next match; skip one, drop the last |

### Targets

`iw` `ip` `i(` `i[` `i{` `i<` `i"` `i'` `` i` `` `it` `if` `ic` `io` `ia`, and the
same with `a`: word, paragraph, brackets, quotes, tag, function, type, block,
argument.

### Searching and going places

| Key | What it does |
| --- | --- |
| `/` `?`, `n` `N`, `*` | Search in this file; next, previous; this word |
| `Ctrl-p` | Files by name |
| `g/` `g*` | Search in all files; for this word or selection |
| `gb` `gF` | Back to the last list; filter lines |
| `-` | Directory of the file, or one up |
| `Enter` | Open what the line names |
| `gs` `gh` | Git status, git history |
| `gd` `gr` `K` `ga` | Definition, uses, documentation, fixes |
| `za` `zo` `zc` `zM` `zR` | Folds: toggle, open, close, close all, open all |

### Panes

| Key | What it does |
| --- | --- |
| `Ctrl-h` `Ctrl-j` `Ctrl-k` `Ctrl-l` | Go left, down, up, right |
| `Ctrl-w s` `Ctrl-w v` | Split above and below, side by side |
| `Ctrl-w q` `Ctrl-w c`, `Ctrl-w o` | Close this one; the others |
| `Ctrl-w >` `<` `+` `-` `=` | Wider, narrower, taller, shorter, all the same |

### Agents

| Key | What it does |
| --- | --- |
| `Ctrl-g g` `Ctrl-g l` `Ctrl-g n` | Talk, list of conversations, new conversation |
| `Ctrl-g s` | Put the selection or line in the prompt |
| `Ctrl-g p` `Ctrl-g c` | What the agent asks; stop its answer |
| `Ctrl-g m` | Model and mode |
| `Ctrl-g r` `Ctrl-g u` | Review, undo what a turn changed |

## Insert mode

| Key | What it does |
| --- | --- |
| `Esc`, `Ctrl-c` | Back to Normal mode |
| `Tab` | Take the completion, next place of a snippet, expand a snippet, or indent |
| `Shift-Tab` | Place before, in a snippet |
| `Ctrl-n` `Ctrl-Space`, `Ctrl-p` | Complete or next choice; choice before |
| `Ctrl-w` `Ctrl-u` | Erase the word before; to the start of the line |

## Commands

`Tab` completes the names of commands, and of files after those that take one. `!`
after a command insists.

### Files and buffers

| Command | What it does |
| --- | --- |
| `:w [name]`, `:write` | Save |
| `:q`, `:quit`; `:wq`, `:x` | Quit; save and quit |
| `:e [name]`, `:edit` | Open, or load this one again |
| `:42` | Go to a line |
| `:ls`, `:buffers`; `:b`, `:buffer`; `:bd`, `:bdelete` | List, go to, close buffers |
| `:recent` | Files opened last |
| `:changes` | Compare with the disk |
| `:recover` | Unsaved text kept when the terminal went away |
| `:session` | What was open here last time |
| `:sp`, `:split`; `:vsp`, `:vsplit`; `:only` | Panes |
| `:open <template>` | Open an address; `{file}`, `{dir}`, `{line}` are filled in |

### Text and search

| Command | What it does |
| --- | --- |
| `:s/old/new/`, `:%s/old/new/g` | Replace in the line; in the file |
| `:!cmd`, `:r !cmd` | Run a shell command; insert its output |
| `:noh`, `:nohl` | Stop showing matches |
| `:pick`, `:find`, `:grep` | Files by name, a list of files, search in all files |
| `:filter [pattern]` | Show only the lines that match |

### Git

| Command | What it does |
| --- | --- |
| `:git`, `:G` | Status |
| `:Glog`, `:Gdiff [--staged]`, `:Gbranch` | History, changes, branches |
| `:blame` | Who changed each line last |

### Language servers

| Command | What it does |
| --- | --- |
| `:lsp [command]`, `:lsp-stop` | Start, stop |
| `:lsp-def`, `:lsp-refs`, `:lsp-hover`, `:symbols [word]` | Definition, uses, documentation, symbols |
| `:lsp-diag`, `:lsp-fix`, `:lsp-rename <name>` | Errors, fixes, rename |
| `:fmt`, `:lsp-fmt` | Format |

### Agents

| Command | What it does |
| --- | --- |
| `:agent [name]`, `:agent-list`, `:agent-new [name]` | Talk, list, new conversation |
| `:agent-earlier <name>` | What was talked about before |
| `:agent-send [all or diagnostics]` | Put text in the prompt |
| `:agent-question`, `:agent-cancel` | What the agent asks; stop |
| `:agent-set [setting] [value]` | Model and mode |
| `:agent-review [turn]`, `:agent-undo [turn]` | Review, undo |
| `:agent-title <text>` | Another title |
| `:agent-account`, `:agent-login`, `:agent-logout` | Your account with the agent |

### tzt itself

| Command | What it does |
| --- | --- |
| `:set [option] [value]` | Show or change [options](guide/configuration.md#options) |
| `:commands`, `:keys` | Everything there is |

`:commands` shows some more that keys and the config use, such as `pane-wider` and
`lsp-config`.
