# The basics

## Modes

| Mode | What it is for | How to get there | Back to Normal |
| --- | --- | --- | --- |
| **Normal** | Moving, deleting, copying, commands. tzt starts here | | |
| **Insert** | Typing text | `i`, `a`, `o`, `c` | `Esc` |
| **Visual** | Selecting text to delete, copy or change it | `v` (characters), `V` (lines), `Ctrl-v` (a block) | `Esc` |

## Save and quit

Type `:`, the command, and `Enter`:

| Command | What it does |
| --- | --- |
| `:w` | Save |
| `:w name` | Save under a name |
| `:q` | Quit; refused while there are unsaved changes |
| `:wq` or `:x` | Save and quit |
| `:q!` | Quit and throw unsaved changes away |
| `:e name` | Open a file or directory |
| `:42` | Go to line 42 |

`!` after a command means that you insist.

## Moving

| Key | Where it goes |
| --- | --- |
| `h` `j` `k` `l` | Left, down, up, right (the arrow keys work too) |
| `w` / `b` / `e` | Next word / word before / end of the word |
| `W` / `B` / `E` | The same, with only blanks between words |
| `0` / `^` / `$` | Start of the line / first character that is not blank / end |
| `gg` / `G` | Top / bottom of the file |
| `{` / `}` | Paragraph before / next paragraph |
| `f<char>` / `t<char>` | To / just before a character in this line; `F` and `T` go back |
| `;` / `,` | The last `f` `t` `F` `T` again / the other way |
| `%` | The matching bracket |
| `Ctrl-d` / `Ctrl-u` | Half a page down / up |
| `Ctrl-f` / `Ctrl-b` | A page down / up |
| `zt` / `zz` / `zb` | Scroll so that this line is at the top / middle / bottom |

A number before a key repeats it: `3w`, `10j`. `42G` goes to line 42.

### Going back

- `Ctrl-o` goes back to where you were before a jump, `Ctrl-i` forward again.
- `Ctrl-^` switches between this file and the one before.
- **Marks:** `ma` marks this place as `a` (`a` to `z`). `` `a `` goes to that very
  place, `'a` to the start of its line, also from another file that is open.
  Marks move along with the text and last until you close the file.

## Editing

| Key | What it does |
| --- | --- |
| `i` / `a` | Type before / after the cursor |
| `I` / `A` | Type at the start / end of the line |
| `o` / `O` | New line below / above, and type |
| `x` / `dd` | Delete a character / a line (`3dd`: three lines) |
| `D` / `C` | Delete / change the rest of the line |
| `r<char>` | Replace one character |
| `~` | Upper case to lower and back |
| `J` | Join this line and the next |
| `yy` | Copy a line |
| `p` / `P` | Paste after / before the cursor |
| `u` / `Ctrl-r` | Undo / redo |
| `.` | Do the last change again |

**Pasting over a selection:** select, then `p`. The text that was there is
replaced. It does not go into the register, so you can paste the same again.
`P` does nothing in Visual mode.

**Undo lasts:** the history of a file is kept when you save, and is there when you
open the file again, as long as nothing else changed it meanwhile. That holds for
the last 64 steps and files up to 1 MiB.

### Registers and the clipboard

- `"ayy` copies into register `a`, and `"ap` pastes from it. There are `a` to `z`;
  a capital letter adds to what is there (`"Ayy`).
- `y` also copies to the clipboard of your system, except into a named register.
  What you delete (`d`, `x`, `c`) does not go there, unless you say so: `"+d`.
- `"+p` pastes from the system clipboard. tzt asks the terminal for it, and
  Ghostty may ask you (`clipboard-read`). Keys you press meanwhile wait; `Esc`
  gives up.
- In Insert mode the paste key of your terminal (`Cmd-V`) works as well.
- Dragging with the mouse selects, and copies when you let go.

### Macros

A macro is a series of keys that you record and play again.

1. `qa` starts recording into `a` (`a` to `z`).
2. Do the change once, on one line or item.
3. `q` stops.
4. `@a` plays it, `10@a` ten times, and `@@` plays the last one again.

End with a key that goes to the next item, such as `j`, so that a count works.
Playing stops as soon as an edit is refused because the text is a Readout. Macros
last until you quit.

## Pictures

PNG and JPEG are shown in three places: a picture you open (`:e photo.png`), a
line of Markdown with only `![label](photo.png)`, and what an agent sends.

- Nothing is downloaded. For a picture on the internet you see its label and
  `not downloaded`.
- A picture is at most 20 rows high, or 40 when it is the file itself, and no
  higher than its line of Markdown has characters.
- One that changed on the disk is read again after `:e`.
- When one cannot be shown the reason stands beside the label. Progressive JPEG
  is not supported yet.

Next: [Editing code and searching](code-editing.md)
