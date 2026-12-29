# Custom CLI Sources

Any URI scheme (`<scheme>://...`) in `tzt` can be backed by an external CLI
program or shell script. Custom sources get the same buffer experience as
directory (`-`) and git (`gs`/`gh`): async loading on a worker thread,
editable `:w` with consent preview, hidden line IDs, `Enter` follow, `-`
parent navigation, and `Esc` dismiss.

## Configuration

Add `source` directives and optional keymaps in `~/.config/tzt/config` (or the
file pointed to by `TZT_CONFIG`):

```text
# Register a CLI for the "jj://" scheme
source jj /path/to/tzt-jj

# Bind a key in NORMAL mode using :open with context placeholders
map NORMAL gj :open<Space>jj://status?{file}<CR>
```

> Note: use `<Space>` for spaces inside `map` right-hand sides.

User-registered sources are checked **before** built-in sources, so you can
also override a built-in scheme (for example `source git /path/to/my-git-cli`).

### `:open` placeholders

The `:open <template>` command expands these placeholders from the active
buffer before opening the URI:

| Placeholder | Value |
| --- | --- |
| `{file}` | Full path of the current buffer |
| `{dir}` | Directory of the current buffer (or working directory if none) |
| `{line}` | Current 1-based cursor line number |

## CLI Protocol

`tzt` invokes your configured command directly (no shell) with subcommands:

| Invocation | Stdin | Stdout | Exit != 0 |
| --- | --- | --- | --- |
| `<cmd> load <uri>` | empty | Buffer text (optional `@tzt` header) | Load fails; stderr shown |
| `<cmd> plan <uri>` | edited text | Consent plan (empty = no changes) | Save fails; stderr shown |
| `<cmd> save <uri> [--force]` | edited text | Optional refreshed buffer text (optional `@tzt` header) | Save fails; stderr shown |

`--force` is passed to `save` when the user runs `:w!`.

### Optional `@tzt` header

If `load` or `save` starts stdout with `@tzt\n`, lines up to `---\n` configure
buffer behavior and O(1) navigation (no subprocess is spawned when pressing
`Enter` or `-`):

```text
@tzt
parent <uri-or-path>
message <status-line-text>
readonly
follow <0-based-line> <target-path-or-uri> [<0-based-target-line> [<0-based-byte-in-it>]]
---
<buffer text starts here>
```

- **`parent`**: where `-` navigates.
- **`message`**: text shown on the status line after loading/saving.
- **`readonly`**: the text cannot be edited, and `:w` without a name is refused.
- **`follow`**: maps a 0-based line in the buffer to a file path or URI opened
  on `Enter`. After it may come a 0-based line number, and after that the byte
  in that line where the cursor goes. Without the byte it goes to the start of
  the line. A place that the file does not have any more becomes the nearest
  one it has.

If a line has no explicit `follow` directive, `Enter` automatically falls back
to recognizing `path:line` or `path:line:column` at its start (for grep,
compiler, or test output). Both numbers count from 1, and the column counts
bytes. A column followed by a letter, `_` or `.` is taken as text of the line.

### Hidden entry IDs (for editable buffers)

If a line starts with `/<number><tab>` (for example `/1\tbuy milk`), `tzt`
hides the `/<number>\t` prefix in the margin while keeping it in the buffer
text passed to `plan` and `save`. This lets users rename, reorder, delete, and
undo lines without losing item identity.

## Examples

Write the whole path of the program in the config: `~` is not filled in there.

### 1. Minimal read-only plugin (`man://`)

```sh
#!/bin/sh
# Save as ~/.local/bin/tzt-man and chmod +x
page="${2#man://}"

if [ "$1" = "load" ]; then
  text="$(GROFF_NO_SGR=1 man "$page" | col -bx)"
  [ -n "$text" ] || exit 1
  printf '@tzt\nreadonly\nmessage man %s\n---\n%s\n' "$page" "$text"
fi
```

In `~/.config/tzt/config`:

```text
source man /Users/you/.local/bin/tzt-man
```

Then `:open man://ls` shows the page of `ls`.

### 2. Editable plugin with consent (`todo://`)

```sh
#!/bin/sh
# Save as ~/.local/bin/tzt-todo and chmod +x
STORE="${HOME}/.local/state/tzt/todo.txt"
mkdir -p "$(dirname "$STORE")"
touch "$STORE"

case "$1" in
  load)
    printf '@tzt\nmessage todo list\n---\n'
    cat "$STORE"
    ;;
  plan)
    input="$(cat)"
    if [ "$input" = "$(cat "$STORE")" ]; then
      exit 0
    fi
    printf 'update %s\n' "$STORE"
    ;;
  save)
    cat > "$STORE"
    printf '@tzt\nmessage todo saved\n---\n'
    cat "$STORE"
    ;;
esac
```

In `~/.config/tzt/config`:

```text
source todo /Users/you/.local/bin/tzt-todo
map NORMAL gt :open<Space>todo://list<CR>
```
