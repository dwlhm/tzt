# tzt

tzt is a fast, small text editor for the terminal, with the keys of Vim. One idea
runs through all of it: **everything is text in a buffer**. Code, a directory
(`-`), the state of git (`gs`), search results and the talk with a coding agent
are all read, searched and edited with the same keys.

What is in a buffer is one of two kinds:

- **Draft**: your text. You can edit it, and `:w` carries it out. Files,
  directories, git status and the prompt for an agent are Drafts.
- **Readout**: text of a program. You can read, search and copy it, and press
  `Enter` on it, but not edit it. Diffs, commits, `:ls` and what was said with an
  agent are Readouts. The status line shows `[readout]` when all of a buffer is.
  `:w <name>` saves a copy as an ordinary file.

## Pages

New to Vim keys? Read the first four in this order.

1. [Install and run](guide/install.md)
2. [The basics](guide/basics.md): modes, moving, editing, undo, clipboard, macros
3. [Editing code and searching](guide/code-editing.md): text objects, surround,
   folds, several cursors, snippets, search and replace in a project
4. [Files, panes and language servers](guide/workspace.md): directories, splits,
   sessions, recovery, completion, errors
5. [Git](git.md): stage, commit, history, branches, blame
6. [Coding agents](agent.md): prompts, permissions, review and undo
7. [Configuration](guide/configuration.md): options, keys, colours, languages
8. [Custom sources](sources.md): show a program of your own as a buffer
9. [Keys and commands](reference.md): all of them on one page

## One-minute cheat sheet

```text
Save and quit   :w (save)   :wq (save and quit)   :q! (quit, throw changes away)
Modes           i (type)   Esc (back to Normal)   v / V (select)
Move            h j k l   w b (word)   gg G (top/bottom)   Ctrl-d/u (scroll)
Edit            dd (delete line)   yy p (copy, paste)   u / Ctrl-r (undo/redo)   . (again)
Code            daf dif (function)   dac dic (type)   dao dio (if/for)   daa cia (argument)
Select more     v, then + and -
Shell           :!cmd (output in a buffer)   :r !cmd (insert)   !ip sort (filter)
Find            /text (this file)   Ctrl-p (files by name)   g/ (all files)   g* (this word)
Results         ]q [q (next/previous)   gb (back to the list)   gF (filter lines)
Completion      shows as you type: Tab takes it, Up/Down choose
Get around      - (directory)   gs (git status)   gh (git log)   Ctrl-^ (last file)
Agent           Ctrl-g g (talk)   Ctrl-g p (what it asks)   Ctrl-g u (undo its turn)
Look things up  :commands   :keys   :recent
```

Not sure which mode you are in? Press `Esc`. It always leads back to Normal mode.
