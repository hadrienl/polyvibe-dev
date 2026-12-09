# 0052 — Importing the conversations of the agents' own CLIs

- Status: accepted
- Date: 2026-12-07
- Issue: [#693](https://github.com/hadrienl/polyvibe-dev/issues/693)

## Context

Someone switching to Polyvibe has work under way in Claude Code or Codex, started in a terminal.
A first launch opened on an empty window: each session had to be made again by hand, and its
conversation found and resumed by its identifier.

## Decisions

### Offered first, then the tour

At a first launch — no session stored, the tour (ADR 0038) not started, not suppressed — the
conversations are looked for in the background. The tour waits meanwhile (`isTourHeldBack`). If
some are found, a sheet lists them; once it is closed, sessions made or not, the tour starts. If
none is found, the sheet never shows. File › Import Conversations… opens it at any time.

### What is offered

`ConversationImportScanner` (`VibeAgents`) reads the folders `AgentTranscriptLocator` knows, the
extra accounts' too (#478). A conversation is offered when:

- it was written to in the last 14 days;
- it holds a message the user wrote: not a headless run (`entrypoint` `sdk-*`, `codex exec`), not
  a sub-agent's transcript, not the CLI's plumbing alone;
- its folder still exists;
- no session holds it, or came from it (`WorkSession.conversationIdentifiers`).

Only the start and the end of each file are read (128 and 256 KiB): where and how it began, its
title (`ai-title`, `custom-title`, Codex's `session_index.jsonl`, else its first prompt), and its
last message. Nothing in the agents' folders is ever written.

agy is left out: its CLI cannot copy a conversation, and resuming it in place would change it in
the tool it was started in.

### Open in a terminal

The kernel's process list (`proc_listallpids`, `KERN_PROCARGS2`, `PROC_PIDVNODEPATHINFO`) says which
Claude Code and Codex processes run outside Polyvibe; those started by Polyvibe or its terminal
host are left out by their ancestry. A conversation named on such a command line, or else the one
written to last in such a process's folder, is marked open elsewhere and left unticked: taken up
here as well, it would go on in two places. No process is started. Linux reads the same in `/proc`;
Windows knows another process by the file it runs alone, so marks nothing there (ADR 0047).

### The original stays as it was

A session made from a conversation stores its identifier twice: `resumeIdentifier`, and
`copiedFromIdentifier`, kept for good. While the two are the same, every resume is a copy
(`AgentResumeRequest.copy`):

- Claude Code: `--resume <id> --fork-session --session-id <new>`; the capture stores `<new>` once
  the CLI has written it, as for a new conversation.
- Codex: `codex fork <id>`; the new rollout's identifier is captured as a new conversation's.
- agy refuses a copy (`resumeUnsupported`) rather than resume in place.

Once the copy has its own identifier, the session resumes it as any other. A launch that ends
before the copy is written leaves the session on the original, which the next launch copies
again: the original is never resumed in place. The user can leave Polyvibe and find each
conversation in its CLI exactly as it was; what was said in Polyvibe is in the copy only.

### The sessions made

Closed, started (they have run, elsewhere: what they are owed is their conversation, not a first
prompt), in Waiting, named after the conversation's title, in its folder, with the agent and
account that wrote it.
