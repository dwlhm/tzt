# Configuration

Settings are lines in `~/.config/tzt/config`. Create the file if it is not there;
tzt reads it when it starts. A line that starts with `#` is a comment, and a line
that tzt cannot read is reported.

```text
# a small example
set tab-width 4
set expandtab on
set lsp-auto on
map INSERT jk <Esc>
color comment 245 - italic
```

| Line | What it does |
| --- | --- |
| `set <option> <value>` | [Set an option](#options) |
| `map <MODE> <keys> <keys>` | [Give keys another meaning](#keys) |
| `color <role> <text> <background> [style...]` | [Change a colour](#colours) |
| `lsp .<extension> <command>` | [Choose a language server](#language-servers) |
| `agent <name> <command>` | [Name a coding agent](../agent.md#name-an-agent) |
| `agent-directory`, `agent-instructions`, `mcp` | [Give agents more to work with](../agent.md#name-an-agent) |
| `source <scheme> <command>` | [Show a program as a buffer](../sources.md) |

## Options

`:set <option> <value>` changes one until you quit; a `set` line in the config
keeps it. `:set` alone shows the first eight.

| Option | Value | What it does |
| --- | --- | --- |
| `tab-width` | `1` to `16`, `8` at first | How wide a tab is |
| `expandtab` | `on`, **`off`** | Indent with blanks |
| `relative-number` | `on`, **`off`** | Count lines from the cursor |
| `wrap` | **`on`**, `off` | Break long lines at words, or scroll sideways |
| `auto-complete` | **`auto`**, `manual`, `off` | Offer completions while typing, only with `Ctrl-n`, or never |
| `auto-pair` | **`on`**, `off` | [Close brackets and quotes](code-editing.md#brackets-that-close-themselves) |
| `decor` | **`on`**, `off` | Show Markdown and agents with headings, tables, diagrams and pictures. The file does not change. Markdown files up to 64 KiB |
| `emoji` | **`on`**, `off` | Use emoji as signs with agents |
| `lsp-auto` | `on`, **`off`** | Start language servers when files are opened |
| `format-on-save` | `on`, **`off`** | Format with the language server at `:w` |
| `session` | `on`, **`off`** | [Open what was open last time](workspace.md#sessions) |

Bold is what holds when you set nothing.

## Keys

```text
map INSERT jk <Esc>
map NORMAL gt :open<Space>todo://list<CR>
```

- Modes: `NORMAL`, `INSERT`, `VISUAL`, `V-LINE`, `V-BLOCK`.
- Names of keys: `<Esc>` `<CR>` `<Tab>` `<Space>` `<BS>` `<Del>` `<Up>` `<Down>`
  `<Left>` `<Right>` `<Home>` `<End>` `<PageUp>` `<PageDown>`, `<C-x>` for Ctrl,
  `<C-Space>`, and `<lt>` for `<`.
- Yours always win over those of tzt, so look in `:keys` first whether a key is
  taken.

## Colours

```text
color mode_insert 16 114 bold
color comment 245 - italic
```

A colour is a number of the palette of 256, and `-` is that of the terminal. Styles
are `bold`, `dim`, `italic`, `underline` and `reverse`.

| Where | Roles |
| --- | --- |
| Status line | `status`, `status_inactive` (of other panes), `status_strong` (file and place), `status_notice`, `status_place` (branch) |
| Mode | `mode_command`, `mode_insert`, `mode_visual` |
| Line numbers | `gutter`, `gutter_current` |
| Git signs | `sign_add`, `sign_change`, `sign_delete` |
| Code | `keyword`, `string_lit`, `comment`, `number`, `type_name`, `function`, `diag_error`, `diag_warn` |
| Markdown | `heading`, `strong`, `code`, `link`, `rule` (lines and boxes) |
| Agents | `mine` (you), `theirs` (the agent), `faint` (thoughts and output), `good`, `warn`, `bad` |
| Other | `selection`, `match`, `cursor`, `border`, `popup`, `popup_selected`, `error` |

## Language servers

```text
lsp .zig zls
lsp .py pylsp
```

The command replaces the one that tzt knows for that extension.
[Which server runs](workspace.md#which-server-runs) lists those.

## More languages in colour

Odin, C and C++, Rust, Go, Python, JavaScript and TypeScript, Shell, JSON and Nix
are built in. For another one put a file into `~/.config/tzt/syntax/`:

```ini
ext = .zig .zon
line-comment = //
block-comment = false
single-quote = char
pascal-types = true
keywords = align allowzero and
types = anyerror bool u8 usize
```

The source of tzt has a script that makes one from a Tree-sitter grammar:

```sh
python3 scripts/ts2tzt.py path/to/tree-sitter-zig --ext .zig,.zon -o ~/.config/tzt/syntax/zig.conf
```

## Where tzt keeps things

| Place | What is there |
| --- | --- |
| `~/.config/tzt/config` | Your settings |
| `~/.config/tzt/snippets/` | [Your snippets](code-editing.md#snippets) |
| `~/.config/tzt/syntax/` | Your languages |
| `~/.local/state/tzt/trash/` | [Deleted files](workspace.md#a-directory-is-a-buffer) |
| `~/.local/state/tzt/recovery/` | [Unsaved text](workspace.md#after-the-terminal-went-away) |
| `~/.local/state/tzt/undo/` | Undo history |
| `~/.local/state/tzt/session`, `recent` | Sessions and recent files |

`XDG_CONFIG_HOME` and `XDG_STATE_HOME` move the two directories. `TZT_CONFIG`
names another config file, and `TZT_SYNTAX_DIR` another directory for languages.
