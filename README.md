# tzt

A text editor for the terminal, written in Odin. Files, directories and
everything else are text in the same kind of buffer, with the same undo.

    ./build.sh build src/tzt -o:speed -out:build/tzt
    build/tzt [file or directory]

Nix provides the tools; the scripts enter the dev shell on their own.

## Using it

Keys are Vim's: counts, `d c y > < !` with motions and text objects (including
`af`/`if` for functions, `ac`/`ic` for structs/classes/types, `ao`/`io` for
control blocks, `aa`/`ia` for arguments, and `]f`/`[f`, `]c`/`[c` to jump
between them), `v V Ctrl-v` (with `+`/`-` or `Enter`/`Backspace` for
incremental structural selection), `.`, `u` (persisted across sessions in
`~/.local/state/tzt/undo`), `Ctrl-r`, `"a`–`"z` / `"A`–`"Z` named registers,
`"+y` for the system clipboard, `p P`, `/ ? n N *`, and `Ctrl-p` (`:pick`) for
interactive fuzzy file picking. `:w :q :wq :e name :42 :!cmd :r !cmd :set`,
with `!` to insist.
For a complete beginner-friendly guide, see [docs/guide.md](docs/guide.md).

`-` opens the directory of the current file. There, Enter opens a line, and
editing the text edits the directory: change a name to rename, copy a line to
copy, delete a line to move the entry to the trash, write a new line to create
(end it with `/` for a directory). `:w` shows what will happen and waits for `y`.
Trash is kept in `~/.local/state/tzt/trash`.

`gs` opens scoped Git status (with inline diff when on a file; edit + `:w` to
stage, unstage, discard, or commit) and `gh` opens scoped Git history. `Esc` in
Normal mode dismisses git and directory buffers back to the previous file.
See [docs/git.md](docs/git.md) for Git usage and [docs/sources.md](docs/sources.md)
for writing custom CLI sources (`source <scheme> <command>`).

`Ctrl-^` goes back to the previous document. Escape gives up a slow open or search.
Custom syntax recipes live in `~/.config/tzt/syntax/*.conf` (generate from any
Tree-sitter grammar with `scripts/ts2tzt.py`), alongside LSP semantic tokens and
popup completion (`Ctrl-n` / `Ctrl-p`).

## How it is built

`packages/editor` is the kernel: documents, views, commands, prompts. What tzt
can do lives in `packages/features`, each a user of the same public API.
`packages/host` is the only part that talks to the terminal. The rules and what
checks them: [docs/laws.md](docs/laws.md).

    ./check.sh        everything, before a change is done
    ./test.sh         only the tests

`scripts/vim_oracle.py` asks Neovim again after a change to the Vim test cases.
