# Coding agents in tzt

A conversation with a coding agent is a text buffer. You write a prompt at the
end of it, `:w` sends it, and the answer comes in as text. tzt speaks the
[Agent Client Protocol](https://agentclientprotocol.com), version 1, so any
agent that speaks it too can be used.

## Name an agent

tzt ships with none and starts none by itself. Put a line in
`~/.config/tzt/config`: a name of your choice, then the command (its words are
split at blanks; there is no shell).

```text
agent agy agy acp
```

The program starts when you open the conversation, in the directory tzt was
started in, and ends when you close the conversation (`:bd`) or quit tzt. Before
your first `:w` it gets that directory and what you choose from its settings and
earlier conversations, but no prompt and no file names. Going to another file
does not stop it.

## Keys and commands

| Key / Command | What it does |
| --- | --- |
| `Ctrl-g g`, `:agent [name]` | Open the conversation, and name the file you come from in the prompt. When there are several to choose from, the list opens; with a name, the one with that agent that you used last |
| `Ctrl-g l`, `:agent-list` | List all conversations |
| `Ctrl-g n`, `:agent-new [name]` | Start another conversation beside the ones there are |
| `i` (in the conversation) | Above the prompt: go to the end of the prompt and type there. In the prompt it is as anywhere; `a`, `o` and `c` still edit the history |
| `:w` (in the conversation) | Send the prompt |
| `/` (first in the prompt) | Choose one of the agent's own commands and skills |
| `Ctrl-g m`, `:agent-set` | Choose the model, how long it thinks, and the mode |
| `Ctrl-g s`, `:agent-send` | Put the selected lines, or the line at the cursor, in the prompt. In a list or a diff without a selection: all of it. Use the key for a selection: `:` ends it |
| `:agent-send all` | Put the whole text of the buffer in the prompt |
| `:agent-send diagnostics` | Put all diagnostics of the file in the prompt |
| `Ctrl-g p`, `:agent-question` | Show what the agent asks permission for |
| `Ctrl-g c`, `:agent-cancel` | Stop the answer |
| `Ctrl-g r`, `:agent-review [turn]` | Show what a turn changed; take parts of it back |
| `Ctrl-g u`, `:agent-undo [turn]` | Take back all that a turn changed |
| `:agent-login [method]` | Let the agent log in, if it needs to and offers a way |
| `Enter` | On a line with `path:line`: go there |

## How it looks

Answers and prompts are shown as Markdown: headings, lists, tables, links, and
code in a box with colours. Only the screen changes. The text of the buffer
stays what the agent wrote, and that is what you search, copy and save. Going
over a line does not change how it looks. The line you type in (Insert mode)
shows its text as it is, marks included.

- A line over the whole width starts each turn, blue for you and purple for the
  agent. When the turn is over it says how long it took and how many files changed.
- Thoughts, and the output of tools that worked, are folded once something comes
  after them. `za` opens and closes them; a search opens what it finds.
- Output of a tool that failed stays open, with a red line beside it.
- What stands above each part comes from tzt. An agent that writes
  `=== you ===` only gets that text on the screen.
- A link shows its text, not its address. `a` on the line shows the address, and
  `Esc` hides it. A text that looks like an address itself hides nothing.
- `:set emoji off` shows signs in place of emoji.
- Code in ` ```mermaid ` is drawn: flowcharts, sequence diagrams, and
  `xychart-beta` with bars and lines. What tzt cannot draw truthfully stays
  code, and the box around it says why. `a` on it shows its source.
- Pictures that the agent sends, or names on a line of their own as
  `![label](path.png)`, are shown (PNG and JPEG). In kitty and Ghostty you see the
  picture itself, elsewhere coloured blocks. Nothing is downloaded: for a picture
  on the internet you see its label and `not downloaded`, because an address can
  tell its owner what is in your files. Sent pictures are kept in memory only.

## Several conversations

Leaving a conversation, with `-`, `:e` or any other way to a file, does not stop
its agent. It goes on, and the status line of every file says so:
`🤖 agy answering`, or `🤖 3 agents, 1 answering, 1 asking`. It has the colour of
a warning while an agent waits for your permission.

The list (`Ctrl-g l`) shows each conversation with its state and its title, or
the start of its first prompt. `Enter` goes there, and on a line below `New` it
starts one. To end conversations, delete their lines (`dd`) and save (`:w`); you
are asked first if one is answering or has a prompt that was not sent. The second
conversation with `agy` is called `agy#2`, and `:agent agy#2` goes there.

Agents that work in the same directory at the same time see each other's
changes; see [Review and undo](#review-and-undo).

Below `Earlier` are conversations from before, for agents that keep them, also
those you had in the agent's own program in this directory. `Enter` on one has
the agent tell it again, and you go on where it ended. An agent that does not
run yet has to be started for that: `Enter` on `… show those with agy`. While it
is told nothing can be sent; `:agent-cancel` stops it. Turns from before cannot
be reviewed or undone.

The agent decides what it keeps. Some, such as OpenCode, also keep a
conversation in which nothing was said, so opening one there leaves an entry.

## Model, mode and commands

What there is to choose comes from the agent, and differs between agents. The
status line shows what is chosen, such as `Gemini Neon · High · Default`. A mode
other than the one the session started in has the colour of a warning, because
some modes let the agent do more without asking you.

`Ctrl-g m` opens a list; `Enter` on a line chooses it and `Esc` leaves. With
words it goes without the list: `:agent-set mode plan`, `:agent-set model` and a
name. A choice for the model can change what else there is to choose. When the
agent has to be started anew, tzt chooses the same again before it sends your
prompt. If the agent refuses one of them, the prompt comes back to you unsent.

`/` at the start of a prompt shows the commands of the agent. Go on typing to
find one, `Ctrl-n` and `Ctrl-p` move, `Enter` or `Tab` takes it. In such a prompt
the line `Open in the editor: …` goes below the command, and is left out when
there is nothing after the command.

## What is sent

Only the text below the last line `=== you ===` is sent. What is above it is
history: you may edit it, but it goes nowhere. `:agent-send` sends nothing
either. It writes its text into the prompt, with the path and the lines, where
you can read and change it before `:w`. Used while the agent answers, it waits
for the next prompt.

`:agent` from a file puts one line at the top of the prompt, so that you can say
"this file": `Open in the editor: src/main.odin:12`. The number is the line of
your cursor. Only the name is sent; the agent reads the file itself. Coming from
another file or line changes that line. Delete it and that file is not named
again in this prompt.

The agent works with the files on the disk. If other files have unsaved changes,
`:w` names them and asks first (`:w!` does not ask). Files that the agent reads
through tzt come with your unsaved changes; the conversation says so.

While the agent answers there is no prompt. What you type meanwhile stays in the
text and is not sent. Sending puts your cursor at the end, and it goes along with
the answer to the next `=== you ===`. If you move it up to read, or type, it
stays where you are; `G` goes back to the end.

## Questions

When the agent asks for permission, the conversation and the message line say
so. Nothing opens by itself, so a key that you typed for something else cannot
answer. `Ctrl-g p` shows what exactly is asked, with the options of the agent.
`Enter` on the line of an option answers. `Esc` only leaves; the question stays
open.

tzt never answers yes for you. Stopping the turn, closing the conversation,
quitting, or the end of the agent is a no.

Some characters are invisible or change the order of others. In what an agent
says about its tools, such characters are spelled out, for example `<U+202E>`.

**tzt can only ask about what the agent asks about.** An agent is a program with
your rights. What it does without asking, tzt cannot stop.

## Files

An agent can read and write files through tzt, if it chooses to. Then

- only files in the directory of the conversation count, wherever links lead,
  and nothing in `.git`;
- a file with unsaved changes in tzt is not written;
- a write to a file or directory whose name starts with a dot (`.envrc`,
  `.vscode/tasks.json`) is asked about first, as it may make other programs run
  something.

`:agent-cancel` refuses what is still waiting; at most the one write that is
being done right then gets through. An agent that does not take its answers gets
no more files until it does, and at most 1000 requests wait.

## Review and undo

In a git repository tzt takes a snapshot before and after each turn. It does not
touch your index, `HEAD`, branches, stash or files. The contents are kept as
loose objects in `.git/objects`, which git itself removes after a while.

`:agent-review` shows the difference. Delete the hunks or files that you do not
want, then `:w`: tzt lists what it is about to do, and `y` takes them back.
`:agent-undo` does so with the whole turn, including files that were created,
deleted, renamed, or got another mode. Without a number both mean the last turn
that changed something and is not taken back.

- All is checked before anything is written. A part that no longer fits, because
  the file was changed since at that place, is refused, and then nothing at all
  is taken back. Your changes elsewhere in the file stay.
- What is replaced or removed goes to tzt's trash first. The message names the
  directory.
- What you save **during** a turn cannot be told apart from what the agent
  writes. Files saved from tzt during the turn are listed before you agree, also
  those that a save in `[grep]`, a rename, a directory or `git://` changed. A
  switch of the branch lists the repository. What the command of a provider
  writes is not known, so it is not listed.
- A name that changed only in case (`Foo` to `foo`) comes back too. On a disk
  that takes both for one file they can only be taken back together.
- While an agent works nothing can be taken back.

The snapshot does **not** cover

- files that git ignores (`.gitignore`), such as build output or `.env`;
- submodules and repositories inside the repository;
- files larger than 64 MiB, files that cannot be read, and names with a line
  break.

Except for ignored files, the conversation names them, also those that the turn
made. Empty directories that an agent leaves behind stay. A renamed file shows
as one that is deleted and one that is created. Outside of a git repository the conversation works, but review
and undo do not. After you close the conversation or quit tzt, its turns can no
longer be reviewed.

## When something goes wrong

If the agent cannot be started, ends, does not answer the start within a minute,
or does not stop ten seconds after `:agent-cancel`, the conversation says why,
with the end of what the program wrote as its error output. A prompt that was
not sent is there again, as an unsaved change that `:q` does not throw away. The
next `:w` starts the program anew; it then does not know what was said before.

tzt itself keeps no conversation after it ends; an agent that does is asked for
it in the list. `:w name` saves one as an ordinary file and ends the agent.
