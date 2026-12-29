# Files, panes and language servers

## A directory is a buffer

`-` opens the directory of the file you are in.

| Key | What it does there |
| --- | --- |
| `Enter` | Open the file or directory on this line |
| `-` | Go up to the parent |
| `Esc` | Close it and go back to the file |

**You manage files by editing the text.** `:w` then shows what will happen and
waits for `y`:

- **Rename:** change the name.
- **Create:** write a new line. End it with `/` for a directory.
- **Copy:** copy the line (`yy`, `p`) and give it another name.
- **Delete:** delete the line (`dd`). It goes to tzt's trash, not away for good.

Copying and renaming work within one listing. A line from another directory, or
from a listing that you closed, is refused at `:w`. To move a file to another
directory use `mv` in a shell.

**Getting a deleted file back:** after `y`, `u` does not bring it back. Each save
that deleted something has a directory of its own in `~/.local/state/tzt/trash`,
with the files named like `0-notes.md`. Move them back from there. tzt never
empties its trash.

## Files that change outside tzt

tzt watches open files, for example when `git checkout`, a formatter or an agent
changes them.

| The buffer | What happens |
| --- | --- |
| Has no unsaved changes | It is loaded again. The cursor stays, and `u` brings the old text back |
| Has unsaved changes | Your text is **never touched**. The status line says `[changed outside, see :changes]`, and `:w` refuses to write over the file |
| The file was removed | The text stays, with `[removed outside]`; `:w!` writes it again |
| The file grew beyond 64 MiB | It is not loaded by itself; `:e` does it |

To settle a conflict:

- `:changes` compares the disk (`-`) with your text (`+`).
- `:w!` takes your text.
- `:e!` takes the one on the disk (`u` still brings yours back).

## After the terminal went away

When the terminal window closes or a connection drops while you have unsaved
changes, tzt keeps them. `:recover` lists what was kept:

1. `:recover`, then `Enter` on a file. The names start with the time, so the newest
   is the last.
2. The first line, `# tzt-recovery …`, says which file it was. The rest is your
   text.
3. Copy what you need, or delete the first line and save it in the place of the
   file: `:w! path/to/file`. If that file is open too, close it first (`:bd`).

The files are in `~/.local/state/tzt/recovery`, and only you can read them. Delete
the ones you are done with there. When tzt is killed by force (`kill -9`) or the
computer loses power, nothing is kept.

## Sessions

When you quit, tzt notes the open files, the cursors and the panes, **for each
directory** you start it in. Unsaved text is not part of it.

| Command | What it does |
| --- | --- |
| `:session` | Open what was open here last time |
| `set session on` (in the config) | Do that by itself when tzt starts **without a name** |

- Files that are gone are skipped, and named in the message.
- Opening a single file, such as a commit message, does not replace a session that
  holds more.

## Panes

| Command / Key | What it does |
| --- | --- |
| `:sp [file]`, `Ctrl-w s` | Split, one above the other |
| `:vsp [file]`, `Ctrl-w v` | Split side by side |
| `Ctrl-h` `Ctrl-j` `Ctrl-k` `Ctrl-l` | Go to the pane left, below, above, right (also with `Ctrl-w` first) |
| `Ctrl-w >` / `<` | Wider / narrower, with a count: `10 Ctrl-w >` |
| `Ctrl-w +` / `-` | Taller / shorter |
| `Ctrl-w =` | All the same size |
| `Ctrl-w q`, `Ctrl-w c` | Close this pane |
| `Ctrl-w o`, `:only` | Close the others |

## Open buffers

| Command / Key | What it does |
| --- | --- |
| `:ls`, `:buffers` | List them; `Enter` goes to one |
| `:b <name or number>` | Go to one |
| `:bd` (`:bd!` to insist) | Close this one |
| `Ctrl-^` | Back to the one before |
| `:recent` | The last 200 files you opened, also in other sessions |

## Finding a command or key

`:commands` lists every command and `:keys` every key, with those of your config.
`Enter` on a line writes the command into the command line, and nothing runs until
you press `Enter` again. `gF` filters the list.

## Language servers

With a language server installed you get:

| Key / Command | What it does |
| --- | --- |
| Typing; `Ctrl-n` / `Ctrl-p` | **Completion**, from the server or else from words of the buffer. `Tab` takes a choice, `Down`/`Up` move, `Enter` takes it once you moved, `Esc` closes |
| Typing a call | Its parameters, with the current one underlined |
| `gd`, `:lsp-def` | Go to the definition (`Ctrl-o` comes back) |
| `gr`, `:lsp-refs` | List where a name is used |
| `K`, `:lsp-hover` | Type and documentation |
| `:symbols [word]` | The symbols of this file, or those of the project that match |
| `]d` / `[d` | Next / previous error or warning |
| `:lsp-diag` | All errors and warnings, also of files that are not open |
| `ga`, `:lsp-fix` | Fixes and other code actions |
| `:fmt`, `:lsp-fmt` | Format this file |
| `:lsp-rename <name>` | Rename everywhere |
| `:lsp [command]` | Start the server for this file, or another program for its extension |
| `:lsp-stop` (`:lsp-stop!` all) | Stop it |

A rename or fix that reaches other files is listed first, in `[rename]` or
`[fix]`. `:w` and `y` then write all files at once. Nothing is written when one of
them has unsaved changes, changed since, is gone, or cannot be written.

### Which server runs

These are known without any setting; the program itself has to be installed:

| Files | Program | The root of the project has one of |
| --- | --- | --- |
| Odin | `ols` | `ols.json`, `odinfmt.json` |
| Rust | `rust-analyzer` | `Cargo.lock`, `Cargo.toml` |
| Go | `gopls` | `go.work`, `go.mod` |
| Python | `pyright-langserver` | `pyrightconfig.json`, `pyproject.toml`, `setup.py`, `setup.cfg`, `requirements.txt` |
| C, C++ | `clangd` | `compile_commands.json`, `compile_flags.txt`, `.clangd` |
| JavaScript, TypeScript | `typescript-language-server` | `tsconfig.json`, `jsconfig.json`, `package.json` |

Without such a file the root is where `.git` is, or else the directory tzt was
started in. Each project and language has a server of its own, and they run side by
side. For other languages see [Configuration](configuration.md#language-servers).

- `:lsp` starts a server, or `set lsp-auto on` does when a file is opened.
- One that ended is not started again by itself; run `:lsp`.
- Files larger than 1 MiB are not sent.

Next: [Git](../git.md)
