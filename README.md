# tzt

A text editor for the terminal, written in Odin. Files, directories and
everything else are text in the same kind of buffer, with the same undo.

    ./build.sh build src/tzt -o:speed -out:build/tzt
    build/tzt [file or directory]

Nix provides the tools; the scripts enter the dev shell on their own.

## Using it

Keys are Vim's: counts, `d c y > <` with motions and text objects, `v V`, `.`,
`u`, `Ctrl-r`, `p P`, `/ ? n N *`, `"+y` for the system clipboard.
`:w :q :wq :e name :42`, with `!` to insist.

`-` opens the directory of the current file. There, Enter opens a line, and
editing the text edits the directory: change a name to rename, copy a line to
copy, delete a line to move the entry to the trash, write a new line to create
(end it with `/` for a directory). `:w` shows what will happen and waits for `y`.
Trash is kept in `~/.local/state/tzt/trash`.

`Ctrl-^` goes back to the previous document. Escape gives up a slow open or search.

## How it is built

`packages/editor` is the kernel: documents, views, commands, prompts. What tzt
can do lives in `packages/features`, each a user of the same public API.
`packages/host` is the only part that talks to the terminal. The rules and what
checks them: [docs/laws.md](docs/laws.md).

    ./check.sh        everything, before a change is done
    ./test.sh         only the tests

`scripts/vim_oracle.py` asks Neovim again after a change to the Vim test cases.
