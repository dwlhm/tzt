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

More lines give an agent more to work with. Below the line that names it:

```text
agent-directory agy ~/project/shared
agent-instructions agy ~/notes/how-I-work.md
mcp files /opt/homebrew/bin/mcp-files --root "/Users/me/my notes"
mcp tracker Authorization="Bearer my-key" https://mcp.example.com/mcp
```

- `agent-directory` is another directory in which it may have files and run
  commands. There can be several.
- `agent-instructions` is a file whose text the agent gets with every new
  session.
- `mcp` names a server of the Model Context Protocol for all agents: a program
  with its arguments, or an address (`sse+https://…` for one of the older kind).
  What is written as `NAME=value` before it goes into the environment of the
  program, or into the headers of the requests. Quotes keep blanks together.

These lines count only in your config, never in a project. When an agent cannot
take one of them, the conversation says so and goes on without it.

## Keys and commands

| Key / Command | What it does |
| --- | --- |
| `Ctrl-g g`, `:agent [name]` | Open the conversation, and name the file you come from in the prompt. When there are several to choose from, the list opens; with a name, the one with that agent that you used last |
| `Ctrl-g l`, `:agent-list` | List all conversations |
| `Ctrl-g n`, `:agent-new [name]` | Start another conversation beside the ones there are |
| `i` (in the conversation) | Above the prompt: go to the end of the prompt and type there. In the prompt it is as anywhere. The history itself is read-only |
| `:w` (in the conversation) | Send the prompt |
| `/` (first in the prompt) | Choose one of the agent's own commands and skills |
| `Ctrl-g m`, `:agent-set` | Choose the model, how long it thinks, and the mode |
| `Ctrl-g s`, `:agent-send` | Put the selected lines, or the line at the cursor, in the prompt. In a list or a diff without a selection: all of it. Use the key for a selection: `:` ends it |
| `:agent-send all` | Put the whole text of the buffer in the prompt |
| `:agent-send diagnostics` | Put all diagnostics of the file in the prompt |
| `Ctrl-g p`, `:agent-question` | Show what the agent asks: a permission, or a form to fill in |
| `Ctrl-g c`, `:agent-cancel` | Stop the answer |
| `Ctrl-g r`, `:agent-review [turn]` | Show what a turn changed; take parts of it back |
| `Ctrl-g u`, `:agent-undo [turn]` | Take back all that a turn changed |
| `:agent-account` | Show who is logged in, and the ways to log in and out |
| `:agent-login [method]`, `:agent-logout` | Let the agent log in or out, if it offers that |
| `:agent-title <text>` | Give the conversation another title, if the agent allows it |
| `Enter` | On a line with `path:line`: go there. On a line with `subagent` or `terminal` and a number: show it |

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

`dd` on a line below `Earlier`, then `:w`, has the agent delete that conversation
for good. You are asked first.

The agent decides what it keeps. Some, such as OpenCode, also keep a
conversation in which nothing was said, so opening one there leaves an entry.

## Subagents

An agent can give parts of its work to others. A line such as
`* subagent 3: Look for tests` says so, and `Enter` on it shows what that one
says and does, in a buffer of its own. It takes no prompts. What it asks you is
among the other questions, with its name. `:agent-cancel` there stops only that
one, if the agent allows it.

Subagents can go on after the answer. The status line then says
`1 subagent at work`, and you can already send the next prompt. What the agent
says meanwhile comes in above your prompt; what you type there stays as it is.

While subagents work, and for a minute after the last one, the agent may also
read and write files between turns. `:agent-undo` does not take those writes
back, as they belong to no turn. `:agent-cancel` puts an end to them until your
next prompt.

## Model, mode and commands

What there is to choose comes from the agent, and differs between agents. The
status line shows what is chosen, such as `Gemini Neon · High · Default`. A mode
other than the one the session started in has the colour of a warning, because
some modes let the agent do more without asking you.

Behind that stands how full the memory of the agent is and what the session has
cost, such as `34% full · 0.12 USD`, if the agent tells it.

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
history, also the prompts you sent: you can read, search and copy it, but not
change it. While the agent answers there is no prompt, so there is nothing to
type in. `:agent-send` sends nothing either. It writes its text into the prompt,
with the path and the lines, where you can read and change it before `:w`. Used
while the agent answers, it waits for the next prompt.

`:agent` from a file puts one line at the top of the prompt, so that you can say
"this file": `Open in the editor: src/main.odin:12`. The number is the line of
your cursor. Only the name is sent; the agent reads the file itself. Coming from
another file or line changes that line. Delete it and that file is not named
again in this prompt.

The agent works with the files on the disk. If other files have unsaved changes,
`:w` names them and asks first (`:w!` does not ask). Files that the agent reads
through tzt come with your unsaved changes; the conversation says so.

A picture in Markdown sends the file along: `![the error](shot.png)`. This works
for pictures, sound and text files, with a path from the directory of the
conversation, a whole one, or one from `~/`. If the agent cannot take the file
itself, or it is too large, it gets the path. The conversation says which. In a
code block (` ``` `) such a line is only text.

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

An agent can also ask what you want, as a form. `Ctrl-g p` opens it in the same
way. `Enter` on a choice takes it, and once more drops it; lines with `[ ]` can
be taken together. `Enter` on a line with `>` opens a line to type in. Only
`Enter` on `Send the answers` sends them. If something is missing or does not
fit, nothing is sent, the reason stands above the answer, and the cursor goes
there. `Decline to answer` says no to the whole form.

A form is not the place for a password or a key: the agent gets what you type.

For such things an agent can ask you to open a page. `Ctrl-g p` shows the whole
address, the host it leads to, and what is odd about it. Only `Enter` on
`Open it in the browser` opens it. tzt itself never loads it.

Some characters are invisible or change the order of others. In what an agent
says about its tools, such characters are spelled out, for example `<U+202E>`.

**tzt can only ask about what the agent asks about.** An agent is a program with
your rights. What it does without asking, tzt cannot stop.

## Files

An agent can read and write files through tzt, if it chooses to. Then

- only files in the directory of the conversation count, and in those of
  `agent-directory`, wherever links lead, and nothing in `.git`;
- a file with unsaved changes in tzt is not written;
- a write to a file or directory whose name starts with a dot (`.envrc`,
  `.vscode/tasks.json`) is asked about first, as it may make other programs run
  something.

`:agent-cancel` refuses what is still waiting; at most the one write that is
being done right then gets through. An agent that does not take its answers gets
no more files until it does, and at most 1000 requests wait.

## Commands

An agent can have tzt run a command for it. You are asked about each one, and
`Ctrl-g p` shows the whole command, where it runs, and what it is given in its
environment. A name there that can change which programs run is marked. The
command starts only in the directories of the conversation, but once it runs it
can do all that you can.

A line such as `* terminal 2: make test` says that it runs. `Enter` on it shows
what it writes, as plain text: nothing in it can move your cursor or change your
screen. `:agent-cancel` there stops only the command, and in the conversation it
stops the answer with its commands. A command that goes on after the answer is
named in the status line. All of them end with the conversation. What a command
has left running in the background when it ended by itself goes on, as in a
shell.

A command has no terminal, so one that wants to ask for a password fails.

## Login

`:agent-login` starts a way to log in that the agent offers. Some need a terminal.
Then tzt shows the command first, and `Enter` on the last line lends it your
terminal until it ends. `Ctrl-c` stops it. When it went well the agent is started
anew and goes on with the same session, if it can.

`:agent-account` shows what the agent says about your account. tzt writes that
down nowhere.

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
- the directories of `agent-directory`, and all else outside of the repository;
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
next `:w` starts the program anew. If the agent can go on with its session, it
does, and the conversation says so. If not, it does not know what was said
before.

tzt itself keeps no conversation after it ends; an agent that does is asked for
it in the list. `:w name` saves one as an ordinary file and ends the agent.
