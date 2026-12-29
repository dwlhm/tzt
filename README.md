# tzt

A text editor for the terminal, written in Odin. Files, directories and
everything else are text in the same kind of buffer, with the same undo.

For Macs with Apple silicon. This installs the latest release, or updates to it
([more about it](docs/guide/install.md)):

    curl -fsSL https://raw.githubusercontent.com/dwlhm/tzt/main/install.sh | sh
    tzt [file or directory]

The documentation is also a website: <https://dwlhm.github.io/tzt/>.

To build it, Nix provides the tools; the scripts enter the dev shell on their own:

    ./build.sh build src/tzt -o:speed -out:build/tzt

## Using it

Keys are Vim's: counts, `d c y > < !` with motions and text objects (including
`af`/`if` for functions, `ac`/`ic` for structs/classes/types, `ao`/`io` for
control blocks, `aa`/`ia` for arguments, and `]f`/`[f`, `]c`/`[c` to jump
between them), `v V Ctrl-v` (with `+`/`-` or `Enter`/`Backspace` for
incremental structural selection), `.`, `u` (persisted across sessions in
`~/.local/state/tzt/undo`), `Ctrl-r`, `"a`–`"z` / `"A`–`"Z` named registers,
`y` also copies to the system clipboard, as does dragging with the mouse, and
`"+p` pastes from it, `p P`, `/ ? n N *`, and `Ctrl-p` (`:pick`) for
interactive fuzzy file picking. `:w :q :wq :e name :42 :!cmd :r !cmd :set`,
with `!` to insist.
For a complete beginner-friendly guide, see [docs/guide.md](docs/guide.md), and for
all keys and commands [docs/reference.md](docs/reference.md).

`ys` `cs` `ds`, and `S` on a selection, put brackets, quotes and tags around a
text, change them and take them away. Brackets and quotes close themselves while
typing (`set auto-pair off` stops that). `za` `zc` `zo` `zM` `zR` fold blocks.
`Ctrl-n` in Normal mode selects the word, and again adds a cursor at the next
match (`q` skips one, `Q` drops the last, Escape leaves one; at most 200).

Snippets come from language servers and from `~/.config/tzt/snippets/<ext>.json`
in the format of VS Code. `Tab` takes the choice of a popup, else goes to the
next place of a running snippet, else expands the snippet named before the
cursor, else indents; `Shift-Tab` goes back.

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

`:agent` talks to a coding agent in a buffer, with permission questions, review
and undo of what it changes: [docs/agent.md](docs/agent.md).

`:grep` (`g/`, or `g*` for the word at the cursor) searches the project with
[ripgrep](https://github.com/BurntSushi/ripgrep), which must be installed, and
`:find` lists its files; `-- <path or glob>` narrows both. Edit the results of
`:grep` and `:w` to replace in all files. `]q` `[q` go through the last list,
`gb` goes back to it, and `gF` filters any buffer without changing it.
`:recent` lists the files opened last, `:commands` and `:keys` everything tzt
can do.

Language servers (`:lsp`, or `set lsp-auto on`) run side by side, one for each
project and language. `gd` goes to a definition, `gr` lists references,
`:symbols [word]` the symbols of the file or the project, and `:lsp-diag` all
errors and warnings; in these lists Enter goes to the place. `]d` and `[d` step
through diagnostics, and typing a call shows its signature.

Signs mark the lines that differ from the git index, `]h` / `[h` walk between
them, and `:blame` tells who last changed each line, also of unsaved text.

A file that changes outside is loaded again, and `u` brings the old text back.
Unsaved changes are never touched: the status line says so, `:changes` compares.
`:session` opens what was open in this directory last time, split the same way;
with `set session on` that happens whenever tzt is started without a name.

`Ctrl-^` goes back to the previous document. Escape gives up a slow open or search.
Custom syntax recipes live in `~/.config/tzt/syntax/*.conf` (generate from any
Tree-sitter grammar with `scripts/ts2tzt.py`), alongside LSP semantic tokens and
popup completion (`Ctrl-n` / `Ctrl-p`).

## How it is built

`packages/editor` is the kernel: documents, views, commands, prompts. What tzt
can do lives in `packages/features`, each a user of the same public API.
`packages/host` is the only part that talks to the terminal. The rules and what
checks them: [docs/laws.md](docs/laws.md).

    ./dev.sh          build it and install it as tzt-dev, beside a release
    ./check.sh        everything, before a change is done
    ./test.sh         only the tests

`scripts/vim_oracle.py` asks Neovim again after a change to the Vim test cases.

`site/` is the website of the documentation. It shows the pages of `docs/`, so
write there. `pnpm --dir site install` once, then `pnpm dev`. A push to `main`
publishes it.

## Releasing

The git tag is the version; no file has it. Run `./check.sh` first: CI runs the same
checks but does not judge time, as its machines are shared. Then:

    git tag -a v0.1.0 -m v0.1.0
    git push origin v0.1.0

The tag is checked, built and published with the `feat`, `fix` and `perf` commits
since the tag before as its notes. One with a `-`, such as `v0.1.0-rc.1`, becomes a
prerelease. `scripts/package.sh dev` makes the same archive here, in `build/release`.

## License

[MIT](LICENSE)
