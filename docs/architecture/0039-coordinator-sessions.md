# 0039 — Coordinator sessions

- Status: accepted; amended by [#523](https://github.com/hadrienl/vibe-manager/issues/523): a child
  runs its coordinator's agent unless the user asks for another; and by
  [#690](https://github.com/hadrienl/polyvibe-dev/issues/690): what a wake-up costs; and by
  [#725](https://github.com/hadrienl/polyvibe-dev/issues/725): a child without artifacts
- Date: 2026-10-10
- Issue: [#352](https://github.com/hadrienl/vibe-manager/issues/352)

## Context

A user who hands an agent a set of tasks — "handle every ticket of milestone V2" — ends up running
the sessions by hand: one per ticket, each in its own worktree, started in the right order, watched
for the one that waits on a permission. #352 asks for a session that does that work: it creates
child sessions, chooses their agent, orders the work, and is the user's one point of contact.

## Decisions

### Any session can coordinate, once the user turns it on

`WorkSession.coordination` (`SessionCoordination`) says whether the user turned coordination on for
a session (`.coordinator`) or whether it is one of a coordinator's children (`.child(of:)`).
Everything else is the same session: the same terminal, conversation, sidebar row and commands. A
child is a session the user can open, write to, rename, close.

Coordination is not a kind of session chosen once at creation. A first version had a switch in the
new session's More Options, which a first test missed: asked to "start two sessions", an ordinary
session had no way to, and its agent ran subagents of its own instead. Instead, a “Coordinate”
chip sits in the composer — of the new session's draft and of every conversation — for the
sessions of an agent that takes tools and instructions at launch (Claude Code, Codex, and the
endpoints that run them). It turns coordination on or off at any time
(`SetSessionCoordinating`):

- Every session but a child is given the `vibe-sessions` server at launch, whether coordination is
  on or not. Its tools refuse while it is off, telling the agent to ask the user to turn the chip
  on. An agent asked to start sessions asks for it instead of improvising.
- Turned on while the agent runs, nothing restarts: the tools serve at once, the user's next
  message from the composer starts with a line saying so (`CoordinatorInstructions.turnedOn`), and
  the first answer of a tool carries the instructions. Turned on while it does not, its next launch
  gives them. Turned off, the next message says so, and the children already running go on.
- The user decides: an agent never creates sessions in a session the user did not turn it on for.
  The instructions cost context only there.
- There is no third level: a child is never given the server, and the tools refuse a child.

A session with children stays shown as their coordinator once turned off: it folds them and sums
them up, and its children stay under it.

`sessions.json` goes to schema 10, the v9 shape with one optional field, read field by field: a role
written by a later build, or a child said to be its own, reads as an ordinary session rather than as
a store that cannot be opened. A child whose coordinator is archived or gone is an ordinary session
again; the field is kept, so unarchiving the coordinator gives it back its children. (Schema 11 adds the history of statuses: ADR 0043.)

### The tools: a second server on the web view's channel

The coordinator's agent is given `vibe-sessions` beside `vibe-browser` (ADR 0023). The channel, the
bridge and the ancestry check are shared: the bridge is the same binary given
`--browser-bridge <socket> --server vibe-sessions`, and names its server in its hello
(`AgentToolServerDefinition`). A bridge that names none is the web view's, as every bridge was
before, so an agent left running in the terminal host keeps working. Each server lets in the
sessions it serves: the coordination server, the processes of every session but a child, whatever
the setting that gives agents the web view; its tools then check that coordination is on. With the application closed, the bridge still lists a
server's tools and says why a call fails.

| Tool | What it does |
|---|---|
| `agents_list` | The agents usable on this Mac, their models, which one is the caller's own, and how many children run against the limit |
| `session_create` | A child, through `CreateSession` and the same publication as the sheet's, started or left in To Do, on the caller's agent unless another is named |
| `sessions_list` | The caller's children: state, task status, request waited on, ticket, branch, pull requests |
| `session_read` | A child's state, its activity summary, and the last entries of its conversation, at most 12 000 characters |
| `session_send` | A message typed into a child as its composer would |
| `session_set_status` | todo, doing, waiting, done; moving a stopped child to doing starts it; done is refused while an obligation concerning the child is open (#796) |
| `session_close` | Stops a child's agent; refused while an obligation concerning the child is open, unless `acknowledge_pending` (#796) |
| `obligation_record` | Keeps a commitment of the coordinator, a commit to carry from one child to another among them (#796) |
| `obligations_list` | The coordinator's commitments, the validations and the evidence of integration (#796) |
| `obligation_update` | Ties a user's validation to the SHA of the installed build, or closes a commitment with its evidence (#796) |
| `wake_after` | Asks to be written to after 1 to 240 minutes; one wake-up at a time |
| `notify_user` | Marks the coordinator as calling the user, with a notification when the application is in the background |

A child of another coordinator, an ordinary session and an archived child are answered exactly as an
identifier that names nothing (`CoordinationPolicy`). Claude Code is started with
`--allowedTools mcp__vibe-sessions`, as for the web view: the application guards its own tools.

### The application creates nothing in Git

As ADR 0012 decided, the application makes no branch and no worktree. The coordinator creates the
child's worktree with its own tools and gives `session_create` the folder. What the application
does is refuse a folder another running session works in, compared once resolved, at creation and
when a stopped child is started.

### A permission is never answered by the coordinator

No tool answers a request. `session_send` is refused while the child waits for the user, or shows a
panel of its CLI: a key typed into a dialog could answer it. A child's request reaches the user
through the palette (#40) as any other, and the coordinator is told about it, to relay it. Answering
a child's clarifying question in the user's place was left out of this version.

### Woken by the application, without polling

An MCP call cannot wait for hours: Codex ends one after `tool_timeout_sec`, 60 s by default. The
coordinator ends its turn instead, and the application writes to it (`CoordinationInbox`) when a
child finishes a turn, waits for the user, stops, or is moved by the user, and when a wake-up it
asked for is due. Events are gathered for 3 s and typed as one message, marked `[Vibe Manager]`,
through the same encoding as the composer (`SessionLauncher.typeMessage`), queued as the agent
queues a message while it works. Nothing is typed while the coordinator waits for the user or shows
a panel; it waits. A coordinator whose agent is not running is told nothing: `sessions_list` says
the present state when it starts again. Wake-ups are kept in `Coordination/wakes.json`, so one due
while the application was closed is told at the next launch. A merged pull request is not something
the application sees: the coordinator asks to be woken, and checks with `gh` or `glab`.

### Who did what

A coordinator's message to a child, and the mission it creates it with, begin with
`[Coordinator “<name>”]`: they read so in the child's terminal and conversation. Each action —
created, messaged, moved, started, stopped — is kept in `Coordination/<child>.trace.json`, at most
200 entries, and shown in the child's inspector.

### The instructions

A session coordination is on for is told what it is at every launch, on top of its agent's own
system prompt:
`--append-system-prompt` for Claude Code, `-c developer_instructions=…` for Codex
(`AgentInstructing`), which replaces any the user's configuration holds, for that launch only. The
text (`CoordinatorInstructions`) asks for a plan the user approves once, a worktree per child, no
polling, no merge, and relays rather than answers. It is shipped with the application and not
editable: the user's wishes go in the session's prompt or a template. Every other session only
reads the server's short description, given at `initialize`: when to prefer these tools to
subagents of its own, and that they wait for the chip.

### In the sidebar

`SessionHierarchy` lists each child right under its coordinator, in the coordinator's column and
group, whatever its own task status or folder; its own status is on its row. A search that finds a
child shows its coordinator. A coordinator folds its children (`WorkspaceLayout.collapsedCoordinators`)
and sums them up on its row: how many, how many run, how many wait for the user, or that it calls
the user. The children are rows of the same `List`, set in, not a nested disclosure: selection,
⌘-click and drags stay the list's (#96, #279).

The inspector gains a section, `coordination`: a coordinator's children, or a child's coordinator
and its trace.

### Limits

At most `CoordinationPreferences.maximumRunningChildren` children of one coordinator run at once, 3
by default, 1 to 10, in Settings › Coordination. Closing or archiving a coordinator with children
running asks whether they stop too.

## Consequences

- A coordinator spends no token while it waits; the cost of a wake-up is one turn — a turn that
  reads the coordinator's whole context again (see the amendment of #690).
- The coordinator relies on its agent's own forge tools; nothing in the application knows a forge.
- A process of the same user that writes into a coordinator's activity log can make it be told a
  false event (ADR 0022). What it is told is never acted on by the application: only the
  coordinator's agent reads it, as data.
- Left out, and possible later without undoing anything: a budget in tokens or time, an agent
  imposed or excluded in the settings, descriptions of what each agent is good at, archiving by the
  coordinator, answering clarifying questions in the user's place.

## Amendment — a child runs its coordinator's agent (#523)

A coordinator on the default account started its children on a second account of the user's
(#478), whose name looked like the project's, and only said so in one line of its plan. The
children stopped at a question of the CLI that account's folder had not answered yet.

The coordinator no longer chooses its children's agent. `session_create` gives a child the
coordinator's own agent when none is named, and `agents_list` marks that agent as the default and
every other as the user's to ask for: the other CLI, another account, an endpoint. Seen from a
second account, the default account is one of those others. The instructions say the same. The user
still chooses another agent, through the coordinator.

It stays a rule the coordinator is told, not one the application enforces. Explicit requests have
to keep working, and a field the coordinator filled in to say the user asked would prove nothing.

## Amendment — what a wake-up costs (#690)

Measured over seven coordinators and their children, a coordinator spent more than half of its
tokens in the turns the application woke it for: about three model calls per wake-up, each reading
a context of 212 000 tokens at the median, and written anew at twice the price when the wake-up came
after the provider had let go of its cache. Three things change; none of the rules above does.

**The end of a turn is told with what the child said.** `CoordinationInbox.message` follows the
line of a `.turnEnded` event with the child's last message (`CoordinationDigest.lastAgentMessage`:
one line, 2 000 characters, control characters named) and the pull requests it mentioned, read when
the message is written (`CoordinationEventDetail`). The event itself stays without data, so the
same news told twice is still told once. At most 8 000 characters of last messages go in one
message; past that an event is told on its line alone. The message is that of the turn that
ended: what the child was asked since is left out. A report cut at 600 characters was read again
four times in ten, a call that costs far more than the rest of the report. The end of a turn that
said nothing, of a child that works again, is not told (`CoordinationInbox.told`): an agent just
started is seen at rest before its first turn. Only a turn known to have said nothing is left
out — its conversation was read —, never one that could not be read. The next turn's prompt is
the first dated around the end, five seconds before it at most, that the agent had not answered
by then: the CLI submits a prompt it kept within milliseconds of a turn's end, before the
application hears of it. Words older than the agent's start in this run are told for no turn. The coordinator no longer needs a
`session_read` — a call of its own, and up to 12 000 characters kept in its context — to learn
what an event is about. What a child wrote stays data, as the instructions already say.

**The application compacts a coordinator** (`CoordinationCompaction`, Settings › Coordination, on
by default). It types the command of the agent's CLI (`AgentCompacting`: Claude Code's
`/compact`, with what a coordinator must keep) as it types any message of its own, so never into a
dialog nor while the agent works. Two moments:

- *before it is told anything*, when its context is 150 000 tokens or more: the events wait for
  the compaction, which pays for itself in two or three wake-ups;
- *at rest*, 45 minutes after its last answer, when its context is 120 000 tokens or more and a
  child still runs or a wake-up is due: what is compacted is read from the cache, and the wake-up
  that comes after the hour writes a short context. Not below: some 60 000 tokens are left after
  a compaction, which then costs more than it spares — measured on contexts of 83 000 and 88 000.

A compaction is done once the CLI wrote it in its transcript (`ContextWindowUsage.lastCompaction`),
and waited for five minutes at most; the next events then say the context was compacted, and that
`sessions_list` gives the children's state. Never twice within ten minutes, the CLI's own
compactions counted. The context is the one the usage tracking reads (ADR 0019): with tracking
off, nothing is compacted. Codex and the endpoints are left out: the hour is Claude Code's cache,
and what theirs is was not measured.

**The instructions ask for a small context.** A coordinator coordinates and its children work: it
reads no source file, log or screenshot itself, reads a child only when its last message is not
enough, gives routine work a cheaper model, and waits for a pull request with a background command
of its agent that ends when the state changes, where there is one, rather than with wake-ups at a
fixed pace.

Considered and left out: a `wake_after` that runs a command in the application and wakes the
coordinator only when its output changes. The application would run a command an agent chose
outside the permissions of its CLI, while `vibe-sessions` is allowed without asking.

Each message told is logged with the coordinator's context (`coordination.delivered`), and each
compaction (`coordination.compactionAsked`, `coordination.compacted`), so that the cost of a
wake-up can be followed. The coordinator's own share of what its family costs is what its Usage
popover already shows (#606).

## Amendment — a child without artifacts (#725)

A session starts with some 50 000 tokens of context, read again at every call, against 35 000
for a subagent. Measured on sixty sessions: Polyvibe's own tool servers weigh nothing there —
they are deferred, only their names are sent —, a quarter is the definition of one built-in tool
of Claude Code, `Artifact` (13 000 tokens), and a fifth is the list of the user's skills. Taking
tool servers away from children, the idea #690 left open, would spare nothing.

**A child is started without `Artifact` unless its coordinator asks for it.** `session_create`
takes `artifacts`, false by default: a coordinator passes true when publishing a page is the
child's mission, and publishes itself what a child reports otherwise — its instructions say so.
The choice is kept with the session (`WorkSession.withoutArtifacts`), so that a restart or a
resume starts the agent the same way, and `sessions_list` tells it. Claude Code leaves the tool
out with `--disallowedTools` (`AgentArtifactLimiting`); an agent without such a tool is started
as it was. Settings › Coordination › Let every child publish artifacts gives the tool to every
child, whatever its coordinator asked: it is read at each launch, not kept with the session, so
that it reaches a child already created at its next start. The tool is what is taken away, not
a right: a child may still publish through a tool server the user gave it.

Not done: starting children without their skills (`--disable-slash-commands` spares as much,
but takes away the project's own skills, and the CLI filters none at launch), and leaving out
the other built-in tools a child seldom uses, some 5 000 tokens.

## Amendment — commitments outlive the conversation (#796)

A fix validated on a phone from one child's build was never carried into the pull request of the
child that owned it: the transfer lived only in the coordinator's conversation, and was lost
across quota stops, restarts and a change of agent. The pull request merged green, its
regression test having stayed behind with the fix.

**A coordinator's commitments are kept by the application, not by its conversation.**
`obligation_record` keeps one per coordinator in `obligations.json`, beside `wakes.json`: what
must happen, the child it falls to and, for a transfer, the source child and its commit.
`obligation_update` ties a user's validation to the SHA of the build they installed, and closes
the commitment only with evidence of its integration, written by the coordinator — a SHA alone
would not do, since a cherry-pick or a squash changes it.

**The open commitments are given back at each launch**, after the coordinator's instructions
(`ProvideAgentTools`): a start, a restart after a quota, a resume, a switch of agent. The
coordinator is not trusted to remember to ask for them; a register that cannot be read is said,
not taken for an empty one. A compaction keeps them in what it summarizes, and the first message
after it points to `obligations_list`.

**A child is not moved to Done while a commitment concerning it is open**, as source or
destination; `session_close` refuses too, unless `acknowledge_pending` says the coordinator
pauses the child knowingly. A register that cannot be read must not lock the coordinator out of
its children: both tools then say so, and `acknowledge_pending` lets them through.

Not done: the application does not read the forge to check an integration itself (it knows no
forge, see Consequences), and commitments are not yet shown in the sidebar.

## Note — a coordinator links to a session

Told « go and see such a session », the user had to find it in the sidebar. A coordinator now
writes `[its name](polyvibe://session/<id>)`; its instructions say so, and `session_create` and
`sessions_list` give the address.

The address is a `SessionLink`, one more route of `LinkRouting`: a click in the conversation, or
in the terminal, shows the session as Open Quickly does, an archived one included, and beeps when
it is gone. The conversation gives it a background, as a button's. The iPhone companion pushes
the session's conversation.

**The scheme is not registered with macOS.** No page and no other application can use the address,
and it is never handed outside. Any agent may write one: all it does, on the user's click, is
change the session on screen.

SwiftTerm finds no such address in plain text, so `AccessibleTerminalView` looks for it itself. A
CLI that does not know the terminal draws OSC 8 links prints the address in full beside the name.
`FORCE_HYPERLINK` would change that, but the commands the agent runs would inherit it and write
escape sequences in output the agent reads.

## Note — an aside is not a child (#677)

An aside (ADR 0051) is a conversation of the session, not a session: it has no record, no row and no
role, and is never given the `vibe-sessions` server.
