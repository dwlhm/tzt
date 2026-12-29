# Git in tzt

Git works the same way as `-` (the directory buffer): status, diffs, history,
and branches are text buffers that use Vim motions, `Enter`, `-` and `Esc`.
Status and branches can be edited, with undo and with `:w`, which asks first.
The others are read-only.

## Keys and commands

| Key / Command | What it opens |
| --- | --- |
| `gs`, `:G`, `:git` | Git status scoped to the active file, folder, or repo |
| `gh`, `:Glog` | Commit history scoped to the active file, folder, or repo (including staged/unstaged changes at the top) |
| `:Gdiff` | Unstaged diff for the active file or repo (`:Gdiff --staged` for staged diff) |
| `:Gbranch` | Editable local branch list |
| `:blame` | Who last changed each line of the text in view, saved or not |
| `]h` / `[h` | Next / previous change against the index; takes a count (`3]h`) |
| `Enter` | Follow the line under the cursor (diff, commit, hunk jump, or branches) |
| `-` | Walk up one level (file -> folder -> repo -> directory) |
| `Esc` (in Normal mode) | Close the git buffer and return to the previous buffer |
| `Ctrl-o` / `Ctrl-i` | Walk back and forward in the jump list |
| `:e!` | Refresh the current git buffer |

## Signs and hunks (`]h`, `[h`)

In a file that git tracks, a sign left of a line tells how the text in the
editor differs from the **index** (what is staged), also before you save:

| Sign | Meaning |
| --- | --- |
| `+` | The line is new |
| `~` | The line is changed |
| `-` | Lines below this one are gone (on the first line: possibly above it) |

- Signs follow shortly after you stop typing, and after `git add`, `git reset`
  or a commit from outside. Staged changes have no sign: they are in the index.
- `]h` and `[h` go to the next and previous change, `3]h` three further. With
  fewer than that left they stop at the last one; they do not wrap around.
  `Ctrl-o` jumps back.
- There are no signs in a file that is untracked or ignored, has merge
  conflicts, or is larger than 16 MiB. `]h` then says which it is.
- The colors are `sign_add`, `sign_change` and `sign_delete`.

## Blame (`:blame`)

```text
# blame: src/app.odin  (with the unsaved changes)  [Enter: commit, -: file]
a1b2c3d4e5 Ada Lovelace     2025-03-01  main :: proc() {
0000000000 not committed                    run()
```

- It is about the text as it is in the editor. When that has unsaved changes the
  first line says so, and those lines are `not committed`. `:e!` in the blame
  buffer loads it again from the file on disk, and then it says that instead.
- `Enter` opens the commit of the line (`git://show/...`), with the file under
  the name it had then. On a line that is not committed it goes to that line.
- `-` goes back to the file. The buffer is read-only.

## Status, staging, and committing (`gs`)

`gs` scopes itself to whatever you are currently viewing:

- **In a file (`src/app.odin`)**: opens `git://status<repo>?src/app.odin`. You
  see `[commit]`, `[staged]`, `[unstaged]` for that file, followed immediately
  by `[diff]` with its working-tree / staged diff.
- **In a directory (`src/`)**: opens `git://status<repo>?src` with only the
  files under `src/`.
- **At the repo root**: opens `git://status<repo>` for the whole repository.

```text
# scope: src/app.odin  (branch: main)  [Enter: branches]

[commit]

[staged]

[unstaged]
M  src/app.odin

[diff]
diff --git a/src/app.odin b/src/app.odin
...
```

### Editing and saving (`:w`)

Edit the buffer with normal Vim commands, then run `:w`. `tzt` shows a plan of
every git action it will run and waits for `y` before touching the repository:

- **Stage**: move a line from `[unstaged]` into `[staged]` (e.g. `dd` then `p`).
- **Unstage**: move a line from `[staged]` into `[unstaged]` (or delete it from `[staged]`).
- **Discard**: delete a line from `[unstaged]`:
  - Tracked files are restored with `git checkout -- <path>`.
  - Untracked (`?`) files are moved to tzt's trash (`~/.local/state/tzt/trash`),
    not deleted permanently.
- **Commit**: write your commit message under `[commit]` (lines starting with
  `#` are ignored), make sure at least one file is in `[staged]`, then `:w` and
  confirm with `y`.

Lines under `[diff]` are ignored when saving, so you can inspect a file's diff
and stage + commit it in the same `gs` buffer.

### Navigating from `gs`

- `Enter` on `# scope: ...` opens the editable branch buffer (`git://branches`).
- `Enter` on a file line opens its diff (`git://diff/...`).
- `Enter` on any hunk line under `[diff]` jumps straight to that file and line.
- `-` walks up: `file` -> `parent folder` -> `repo status` -> `repo directory`.

## History (`gh` / `:Glog`)

`gh` opens a scoped timeline for the active file, folder, or repo:

```text
# history: src/app.odin  [Enter: diff/show, -: up]
*  [staged]    1 change
*  [unstaged]  1 change
a1b2c3d (HEAD -> main) fix parser edge case
9f8e7d6 initial commit
```

- Uncommitted changes for the current scope appear at the top as `*  [staged]`
  and `*  [unstaged]`.
- `Enter` on `*  [staged]` or `*  [unstaged]` opens the corresponding diff.
- `Enter` on a commit opens `git://show/<hash>...` (scoped to the same path),
  where `Enter` on any hunk line jumps straight to the file and line.
- `-` walks up: `show` -> `history (file)` -> `history (folder)` -> `history (repo)` -> `status (repo)`.

## Branches (`:Gbranch`)

```text
# branches  (move * to switch, rename, delete, or add line, then :w)
* main
  feat/git
```

Edit the buffer and run `:w` (confirm with `y`):

- **Switch**: move `*` to another branch line.
- **Create**: add a new line `new-branch` (or `* new-branch` to create and switch).
- **Rename**: edit an existing branch name in place.
- **Delete**: delete a branch line (`git branch -d`; use `:w!` to force `-D`).
- `-` returns to `git://status`.

## Dismissing with `Esc`

Pressing `Esc` in clean Normal mode closes any git or directory buffer and
returns to the previous buffer. If the buffer has unsaved edits, `Esc` refuses
to discard them (use `:bd!` to force close).
