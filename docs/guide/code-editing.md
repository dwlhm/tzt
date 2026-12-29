# Editing code and searching

## Operator and target

In Normal mode an **action** goes together with any **target**:

- **Actions:** `d` (delete), `c` (change: delete and type), `y` (copy), `>` `<`
  (indent), `!` (filter through a shell command).
- **Targets:** every key that moves, and these *text objects*:
  - `iw` / `aw`: the word / the word and its blanks
  - `ip` / `ap`: the paragraph / with the empty lines after it
  - `i(` / `a(`, and the same with `{` `[` `<` `"` `'` `` ` ``: what is inside /
    with the brackets or quotes
  - `it` / `at`: what is inside a tag / with the tag

So `ci"` changes the text in quotes and `d}` deletes to the end of the paragraph.
`gcc` comments a line or takes the comment away; `gc` does so for a selection.

## Functions, types and arguments

These work in languages with `{ }` (Odin, C, C++, Rust, Go, JavaScript, Java, Zig)
and in those with indentation (Python, Nim, YAML). The cursor can be anywhere
inside, also in a nested block.

| Target | What it is |
| --- | --- |
| `af` / `if` | The whole function / only its body |
| `ac` / `ic` | A struct, enum, union, class, interface, trait or impl / its body |
| `ao` / `io` | An `if`, `else`, `for`, `while`, `switch`, `match`, `try` or `catch` / its body |
| `aa` / `ia` | An argument with its comma / only the argument |

```text
foo(bar(1, 2), "a, b", third)

daa on bar          foo("a, b", third)
cia99 on "a, b"     foo(bar(1, 2), 99, third)
```

- `]f` / `[f` go to the next / previous function, `]c` / `[c` to the next /
  previous type. They take a count: `2]f`.
- In Visual mode `+` or `Enter` selects one level more (word, argument or
  brackets, block, function, type, file), and `-` or `Backspace` one less.
- `Enter` after `{`, `(`, `[` or `:` indents the new line, and `}` at the start of
  a line moves it back.

## Surround: brackets, quotes and tags

| Key | What it does |
| --- | --- |
| `ys<target><mark>` | Put around: `ysiw)` on `one` gives `(one)` |
| `yss<mark>` | Around the text of the line (`2yss}`: two lines) |
| `cs<old><new>` | Change: `cs"'` on `"a"` gives `'a'` |
| `ds<mark>` | Take away: `ds)` on `f(a)` gives `fa` (`2ds)`: the second pair from inside) |
| `S<mark>` (Visual) | Around the selection; after `V` on lines of their own |

- Marks are `( ) [ ] { } < >`, quotes, and other signs such as `*`. Short names:
  `b` is `)`, `B` is `}`, `r` is `]`, `a` is `>`.
- An **opening** bracket puts blanks inside (`ysiw(` gives `( one )`), a
  **closing** one does not.
- `t` or `<` is a tag: `ysiwtdiv>` gives `<div>one</div>`. End it with `>` or
  `Enter`. In `cst`, `Enter` keeps the old attributes and `>` drops them.
- `.` does it again, and `u` takes it back in one step.

## Brackets that close themselves

Typing `(`, `[`, `{`, `"`, `'` or `` ` `` writes the closing one too. `:set
auto-pair off` stops that.

- Typing the closing one steps over the one that is there.
- `Backspace` between an empty pair deletes both.
- `Enter` between `{` and `}` opens an indented block.

None is added right before a word, for a quote after a letter (`don't`), and in
text that you paste.

## Folds

| Key | What it does |
| --- | --- |
| `za` | Fold the block at the cursor, or open its fold |
| `zc` | Fold; again: the block around it |
| `zo` | Open one fold; folds inside stay closed |
| `zM` / `zR` | Fold every block / open all |

- What folds is a `{ … }` block or an indented one. The first line stays, with
  `··· 12 lines` behind it.
- `dd`, `yy` and other actions on lines take all of a fold. A search, a jump or an
  edit that leads inside opens it.
- Folds are refused while a `gF` filter is on. `zc` looks at 128 KiB around the
  cursor, `zM` works up to 256 MiB.

## Several cursors

| Key | What it does |
| --- | --- |
| `Ctrl-n` | Select the word; again: add a cursor at the next match |
| `q` | Skip this match and take the next |
| `Q` | Drop the last cursor |
| `c` `d` `i` `a` `I` `A`, then type | Acts at every cursor, as one step to undo |
| `Esc` | Back to one cursor |

To rename: `Ctrl-n` `Ctrl-n` `Ctrl-n`, `c`, the new name, `Esc`.

- There can be 200 cursors. Matches are case-sensitive and looked for up to 1 MiB
  ahead.
- Completion and snippets do not work with several cursors; `Tab` indents.
- `p`, `J`, `~`, `gc`, `>`, `<`, `!`, `r`, `ys`, `.`, `o`, `O` and `@` are refused
  with a message.

## Snippets

A snippet is a piece of code with places to fill in. It comes from your language
server (marked `…` in the popup) or from a file of yours.

| Key (Insert) | What it does |
| --- | --- |
| `Tab` / `Shift-Tab` | Next / previous place |
| Typing | Replaces what is highlighted; places with the same number change too |
| `Down` / `Up`, `Ctrl-n` / `Ctrl-p` | Choose, when a place has choices; `Enter` closes the list |
| `Esc` | Done |

`Tab` means the first of these that applies: take the choice in the popup, go to
the next place, put in your snippet named before the cursor, indent.

Your own go into `~/.config/tzt/snippets/<extension>.json`, in the format of VS
Code. For example `go.json`:

```json
{
  "If error": {
    "prefix": "iferr",
    "body": ["if ${1:err} != nil {", "\treturn $1$0", "}"]
  }
}
```

- Known forms: `$1`, `${1:text}` (also nested), `${1|one,two|}`, `$0` for where the
  cursor ends, and `\$` for a plain dollar sign.
- Variables: `TM_FILENAME`, `TM_FILENAME_BASE`, `TM_DIRECTORY`, `TM_FILEPATH`,
  `TM_CURRENT_LINE`, `TM_CURRENT_WORD`, `TM_LINE_INDEX`, `TM_LINE_NUMBER`.
- Transformations such as `${1/a/b/}` are read but not carried out.
- A broken file is reported with line and column. Saving it in tzt loads it again.
  It can have up to 1 MiB.

## Shell commands

| Command / Key | What it does |
| --- | --- |
| `:!cmd` | Run it; the output comes into the buffer `[shell]`, and `Esc` closes that |
| `:r !cmd` | Put the output below the cursor line |
| `!!`, `!<target>`, Visual `!` | Send lines through a program and replace them by its output: `!ip sort`. If the program fails, the text stays |

Commands run in the directory of the file you are in. From a directory buffer that
is the one above it.

## Search in this file

| Key / Command | What it does |
| --- | --- |
| `/text` / `?text` | Search forward / backward |
| `n` / `N` | Next / previous match |
| `*` | Search the word under the cursor |
| `:noh` | Stop showing the matches |

Lower case finds both cases; a capital letter makes the search case-sensitive.
`Esc` gives up a slow search.

### Replace in this file

| Command | What it does |
| --- | --- |
| `:s/old/new/` | Replace the first match in this line |
| `:s/old/new/g` | All matches in this line |
| `:%s/old/new/g` | All matches in the file |

- Add `i` to find both cases: `:%s/old/new/gi`. Without it the case has to match.
- `old` is a regular expression. In `new`, `&` stands for the text that was found,
  and `\&` for a plain `&`. Groups such as `$1` are not supported.
- Another sign can take the place of `/`: `:s#a/b#a-b#`.
- Ranges such as `:1,5s` are not supported, and a selection does not limit it. For
  a few places use [several cursors](#several-cursors).

## Search in the project

These use [ripgrep](https://github.com/BurntSushi/ripgrep), which must be
installed (`brew install ripgrep`).

| Key / Command | What it does |
| --- | --- |
| `Ctrl-p`, `:pick [text]` | Find a file by typing parts of its name; `Up`/`Down` choose, `Enter` opens |
| `:find [text]` | List the files with that in their name |
| `g/`, `:grep <pattern>` | Search in all files |
| `g*` | Search in all files for the word, or for the selection as it is written |

- Files that match `.gitignore` are skipped, and so is `.git`. Hidden files are
  searched.
- The pattern of `:grep` is a regular expression.
- Results come in while the search runs. `Esc` stops it and keeps what is there.
  The limits are 10,000 results for `:grep` and 100,000 files; tzt says when one is
  reached.

**Narrow it down** with ` -- ` and then paths or globs:

```text
:grep TODO -- src docs         only in src and docs
:grep TODO -- *.odin !*_test*  only .odin files, no tests
:find config -- packages       files named "config" in packages
```

- A path cannot have a blank here; use a glob such as `my?folder/**`.
- A glob that names ignored files finds them: `:find -- *.log`.
- When the pattern itself has ` -- `, end with ` --`: `:grep a -- b --`.

### Replace in the project

Edit the lines in `[grep]` and `:w`. tzt shows what will change and waits for `y`.
A line that you delete from the list means "leave this one".

Nothing at all is written when

- the search still runs;
- a file changed or went away since the search (search again; `:w!` does not
  help);
- a file is open with unsaved changes;
- a line is longer than 4096 bytes, as the list then shows only a part of it.

### Going through results

| Key / Command | What it does |
| --- | --- |
| `]q` / `[q` | Open the next / previous place of the last list (`3]q` works) |
| `gb` | Back to that list |
| `gF`, `:filter [pattern]` | Show only the lines that match |

`gF` works in every buffer, also in directories and git. It only hides lines: `:w`
still sees all of the text. `gF` and `Enter` without a pattern shows all again.

Next: [Files, panes and language servers](workspace.md)
