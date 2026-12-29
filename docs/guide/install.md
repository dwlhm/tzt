# Install and run

You need a Mac with Apple silicon and macOS 14 or later. That is the only system
tzt is built for so far.

These are optional, and only needed for what they are named after:

| Program | What for |
| --- | --- |
| [ripgrep](https://github.com/BurntSushi/ripgrep) (`rg`) | `Ctrl-p`, `:find` and `:grep` |
| `git` | Status, history, branches, blame and signs |
| A language server, such as `gopls` or `rust-analyzer` | Completion, definitions, errors, formatting |
| A coding agent that speaks the Agent Client Protocol | `:agent` |

## Download

Each [release](https://github.com/dwlhm/tzt/releases) has one archive and
`SHA256SUMS.txt`. Download both, and in their directory:

```sh
shasum -a 256 -c SHA256SUMS.txt
tar -xzf tzt-*-macos-arm64.tar.gz
xattr -d com.apple.quarantine tzt-*-macos-arm64/tzt
sudo mkdir -p /usr/local/bin
sudo install tzt-*-macos-arm64/tzt /usr/local/bin/
```

tzt is not notarized by Apple. A browser marks what it downloads, and macOS
refuses to run a marked program like that; `xattr` takes the mark away. It says
`No such xattr` when there was none, which is fine.

`tzt --version` tells which one you have. To remove tzt, delete that file; what it
keeps is in `~/.config/tzt` and `~/.local/state/tzt`.

## Build

[Nix](https://nixos.org/download/) with flakes turned on brings the compiler and
everything else:

```sh
git clone https://github.com/dwlhm/tzt.git
cd tzt
./build.sh build src/tzt -o:speed -out:build/tzt
```

The result is one file, `build/tzt`. Copy it to a directory in your `PATH`.

## Run

```sh
tzt                 # an empty buffer
tzt README.md       # a file
tzt packages/       # a directory
```

tzt takes one name at most. Open more from inside, with `:e name`, `Ctrl-p`, or
`-` for the directory of the file.

To use it for commit messages: `git config --global core.editor tzt`.

## Terminals

Any terminal with 256 colours will do. In kitty and Ghostty pictures are shown as
they are; elsewhere, and inside tmux, they are made of coloured blocks.

Next: [The basics](basics.md)
