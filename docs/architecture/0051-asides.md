# Asides: a throwaway fork of the conversation for each question

Date: 2026-12-03 · Ticket: #677

## Context

A form the agent shows can ask for a choice the user has no context for. Asking in the conversation
makes the form go away, and the agent has to be asked to show it again. The user needs to talk the
question over beside the session: with everything the session knows, and nothing going back to it.

## Decisions

### One native fork per question

Each question starts one process that forks the session's conversation, answers and leaves:
`claude -p --resume <id> --fork-session --no-session-persistence`, `codex exec fork --ephemeral
<id>`. The fork reads the conversation as it is at that moment, so each question sees what the
session did since; it writes none, and the session's agent learns nothing of it. Checked with
Claude Code 2.1.334 and Codex 0.173.0: the conversation's file keeps its digest, and no file is
added.

A second agent in a terminal, given a copy of the logs to read, was considered first. It knew the
conversation only as far as it read the copy, had to be told apart from the session's agent by
hooks and transcript discovery, and left its own transcript behind.

What the fork does not hold is in the prompt (`AsidePrompt`): what the agent waits on the user for
— a question not answered yet is left out of a resumed conversation —, the passage quoted, and the
aside's own exchanges so far. So are the instructions: a fork keeps the system prompt of the
conversation it comes from, and ignores an appended one.

### Answered on the least expensive model

A fork shares nothing of the session's prompt cache: each question reads the whole conversation
anew, at the full price of whatever model answers. On a long session with a large model one short
question cost several dollars. An aside is therefore answered on the agent's least expensive model
unless the user chose otherwise, agent by agent, in the agent's page of the Settings
(`AsidePreferences`): the least expensive, the session's own, or one of its catalogue.

The least expensive is the provider's to tell (`AsideProviding.leastExpensiveAsideModelID`), among
the models that read as long a conversation as the session's: a fork is the whole of it.

- Claude Code: the `haiku` alias, which reads as much as the larger models. The aside loads no
  settings, so an alias set in their `env` is not followed; where the account has no such model —
  a cloud provider, a restricted organisation — the aside says so in the CLI's words, and the
  Settings choose another.
- Codex: of the models its cache lists to the user, with a context window at least the session
  model's, the one whose input the price list (#574) prices lowest.

Where nothing tells, the session's model answers. Only the session's own model keeps the session's
effort: a level of one model may mean nothing to another.

Claude Code tells a background task the session left unfinished in a turn of its own, before the
answer, ended by a `result` that says nothing (`origin.kind` `task-notification`): the reader
skips it rather than take it for the end.

### What an aside may do is held by the CLI

An aside explains; it changes nothing. Instructions alone would not hold it to that.

- Claude Code: reading, searching, and writing in the aside's folder; no shell; anything else is
  refused (`dontAsk`), and the user's settings, hooks and tool servers are not loaded.
- Codex: its sandbox with the aside's folder as the only place to write, without the network; the
  user's configuration, rules, hooks, apps and plugins are not loaded.

The folder, `Asides/<session>` in the data folder, is kept after the aside is erased, since the web
view still shows what it holds, and goes with the session once archived.

Only an agent that can do both — fork without a trace, and be held to reading — implements
`AsideProviding`: Claude Code and Codex, their other accounts included. With Antigravity and the
endpoints the button is disabled and says why, rather than fall back on part of the context.

### A tool of the session, shown as its notes are

An aside is not a session: no row, no record, no coordination (ADR 0039). `AsideModel` holds one
`AsideConversation` by session, in memory alone.

It is shown as the notes are (#578): a popover under its toolbar button, or a floating window, where
the user keeps it. Both share `SessionWidgetPresentation` and `SessionWidgetPanelController`. A
popover closes at any click outside, so hiding never erases; the trash does, as do closing or
archiving the session and quitting. What comes late for an erased question is dropped.

The popover is resized from its edges and keeps its size. Dragged by its header, or by its toolbar
button, it becomes the floating window, which follows the pointer until it is let go. The
simulators' list is shown the same way. Closed by its own button or ⌘W, the window goes back to being
the popover, for next time; the toolbar's button only hides it.

The session's conversation stays mounted with its own model: its form, choices and draft are never
touched.

### The session's web view, under its own name

The aside drives the session's web view, and is told apart from the agent: see the amendment of
ADR 0023.

## Consequences

- Each question pays for reading the conversation again; the CLIs' prompt caches bear most of it.
- An aside's tokens are not counted in the session's usage, which is read from transcripts.
- A CLI that changes how it forks breaks asides alone: the failure is said in its own words.
