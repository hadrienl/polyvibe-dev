# 0026 — Answering agents from the palette

- Status: accepted
- Date: 2026-09-26
- Issue: [#40](https://github.com/hadrienl/vibe-manager/issues/40)

## Context

An agent in a background session that stops for a permission, a question or a plan waits until
someone opens its session. #45 already knows it waits (ADR 0022): its hooks report the request,
and keep its payload. What was missing is the request itself — what it asks, whose it is — and a
way to answer it without leaving the session in front.

## Decisions

### Answering is typing into the session's terminal

The answer is written into the terminal of the request's own session, keystroke by keystroke,
exactly as the user would type it (`AnswerAgentRequest`). No hook decides, no API is called: what
the terminal shows stays true, and the answer reads in it afterwards. A `PermissionRequest` hook
that waited for Vibe Manager and answered in JSON was rejected: it would hold the agent — and the
dialog of the session in front — while it waits, turn the rule that a hook never decides upside
down, change Codex's approved hooks for every user, and cover neither questions nor plans.

The terminal is looked up by session when the keys are written, and written to directly, not
through its pane: the pane's keystrokes are read as the user's.

### A key is sent only once the dialog is drawn

Measured on Claude Code 2.1.282 in a pseudo-terminal: at `PreToolUse`, the dialog of
`AskUserQuestion` is not drawn yet — a digit sent then landed in the prompt, and the Return that
followed took the highlighted option, the wrong one. At `PermissionRequest` the dialog is drawn: a
digit sent within the millisecond answered it. Only `PermissionRequest` arms a request; one
announced by `PreToolUse` is shown, its buttons waiting.

Return never picks an option by itself: a digit does — Return only takes an option once the
screen shows it highlighted, as for a server's confirmation or the folder's trust. Refusing is Escape, whatever the options: the digit
of "No" guessed one place off would allow. Escape also ends the agent's turn — and, for Claude
Code, drops the other requests its sub-agents were waiting on — which the Refuse button says.

| CLI | Permission | Always | Refuse | Questions | Plan |
|---|---|---|---|---|---|
| Claude Code 2.1.282 | `1` | `2`, only with `permission_suggestions` | Escape | a digit per question; the one after the options, pasted text and Return; `1` submits several | `1` / `2`; Escape rejects |
| Codex 0.157.1 | `y` | `p` (a command prefix), `a` (a patch's files) | Escape | in the terminal | — |

A server's confirmation, for Claude Code, is Return on `Accept` or Escape, both read on screen.

Questions with several choices tick a box per digit; the right arrow leaves them. Several
questions, or one of several choices, end on a review whose `1. Submit answers` sends them.

Keys typed ahead of a question were seen lost: the first question taken, the next still asked,
while the card said all were answered. Before the first key of each question, and before the
review's `1`, the screen is read again — for a second at most — until it shows that question: the
tabs above it (`←  ☒ … ☐ …  ✔ Submit  →`) ticked up to it, its options drawn, none of its boxes
ticked. Otherwise nothing more is typed and the request still waits: it is finished in the
terminal. A first question answered there already, or a box ticked there, leaves the answer from
outside untyped.

### Answered before the dialog is drawn (#830)

A hook reports its request a moment before the agent draws its dialog. An answer whose key is read
off the screen waits for it: the screen is read every 100 ms, thirty times and three seconds at most, and nothing is typed
until the dialog offers the answer. It is then read again once the log is read to its end. The answer
is given up, as if the dialog had never offered it, when the session's requests change meanwhile —
one settled, added or altered: the dialog drawn next may be another's — when the limit is over, or
once another dialog has stayed the same for half a second. Claude Code's refusal of a permission is
Escape, read off no screen: it does not wait.

An answer not typed opens its session, as before; not after a wait during which the user went to
another session, or stayed in another application: they are told, and keep the keyboard.

Claude Code 2.1.351 draws those tabs with no box — `Ask  Color ✔   Pets   Size   Submit`, a tick
after the header of each question answered, wrapped whole onto more lines by a narrow terminal —
and both readings are kept. Read as boxes only, a second question was never seen drawn: the first
was answered, the rest left asked. One question of several choices has no tab and no review
there: the right arrow points at the `Submit` under its boxes, and Return sends them, once the
screen shows `Submit` pointed at and the boxes ticked to be the answer's. Its "Chat about this" is
gone, and "Type something." reads "Type something else".

### A queue per session

Claude Code reports every pending permission as it is created — two sub-agents asking together
send two `PermissionRequest` before either is answered — and draws their dialogs one at a time, in
that order. Each session keeps a queue; only its first request is answered from outside.

`PermissionRequest` carries no call identifier. A request is known by the log line that carried it,
and a tool that finishes settles it only if it matches: same tool, same agent (`agent_id`), same
command, file or address. The hook of a finishing tool now keeps those fields
(`Payload.fields`), read from the first 16 KiB, where they sit before the tool's output. A tool that
settles the second request, or one that cannot be told apart, puts the first in doubt, and so do
two requests arriving in the same second: each hook is a shell of its own, and nothing orders their
lines. In doubt, the session is answered in its terminal until a single request is left — that one
is the dialog on screen. A sub-agent's dialog outlives the end of the main turn, and the prompt a
background task sends.

### Codex's dialog is read off the screen before any key (#283)

Codex reports a permission before its automatic review, which may settle it with no dialog; its
notification then quotes the start of a command, a file's name or a server's, which two requests
can share. Its dialog, though, shows all of what it asks — the command whole however long, one
`Destination:` per path a patch writes to, the host (`approval_overlay.rs`, captured from 0.159.2)
— and a request that a dialog drawn may be is offered in the palette. Every answer to Codex, a
refusal included, is typed only once the screen names its request and no other of the queue. A
command is read line for line; between two lines, only blanks may differ — a wrapped line may break
inside a word. Two reports of dialogs not drawn yet are two requests, never one: Codex reports each
call once. An MCP tool's form shows its arguments shortened and cut, but names its server and its
tool (`Allow the <server> MCP server to run tool "<tool>"?`): it names a request only when no other
request of the queue is a call of the same tool — two such calls look alike, and are answered in
the terminal. Its `Allow` is the digit `1`; Escape cancels it. A request taken away on a guess may
be the dialog drawn: a patch of the same files is then not told from it, and is answered in the
terminal.

The queue must hold every request whose dialog may be drawn. Codex waits for its
`PermissionRequest` hook before drawing, and the hook has written its line by then: an answer reads
the screen, then waits until the log is read up to its end — up to a limit past which nothing is
typed — and only then compares the two. Two requests for the same command both waiting, the screen
cannot tell them apart; the folder a command runs in is neither shown nor reported. They are
answered in the terminal. When Codex leaves out the top of a dialog too tall for its terminal,
nothing is read either.

### A server's confirmation, read off Claude Code's screen

An MCP server's form with no field to fill in — `requested_schema` without properties, which the
`Elicitation` hook now keeps whole — is only accepted or declined: Claude Code draws its server's
words, then `❯ Accept    Decline`, no option numbered. The hook comes before the dialog is drawn,
and no digit picks an option: Return accepts only once the screen shows this server's words — and
nothing else — above the two choices, `Accept` pointed at. Escape cancels it, read on screen as
well: before the dialog, it would stop the turn. A form with fields is filled in the terminal. In
the conversation, the card goes under the server's call that runs.

### Questions set aside, an update passed over

Claude Code draws "Chat about this" past a rule under a question's options. Its digit, read off
the screen, declines every question at once and gives the prompt back while the agent's turn goes
on (2.1.296): the conversation's composer, closed before when several questions waited, sends that
digit alone. Its message then goes as any prompt — typed, not pasted, which Claude Code would show
its model as text the user did not write — once the prompt is back; another dialog drawn meanwhile,
and nothing is typed, the draft kept.

Codex can offer to update itself as it starts, before any hook speaks: the request guessed for a
silent start is read off the screen once it is made, and an `Update available` with `Update now`,
`Skip` and `Skip until next version` becomes an update offered. `2` skips it, `3` until the next
version (0.159.2); updating, which runs a script, is left to the terminal. A request no call of the
conversation holds is shown above its composer.

The same reading may find no dialog at all: Codex resumed at its prompt says nothing until its
first turn, its hooks silent past the ten seconds. Its prompt drawn at the foot of the screen — `›`
followed by no option's number, no panel's hint below — takes the guess away: nothing waits on the
user.

Claude Code asks whether to trust the folder it starts in, before any hook speaks (2.1.300):
`Accessing workspace:`, the folder, then `❯ No, exit` and `Yes, I trust this folder`, no digit —
a digit does nothing there. Read off the screen, it becomes the folder's trust, answered from the
conversation: the down arrow, then Return, once the screen shows the same folder; already pointed
at, Return alone. Return takes whatever is pointed at: it is typed only once the screen, read
again, shows the arrow moved — otherwise it would exit. Exiting is left to the terminal. 2.1.355
titles it `Trust this folder?`, words its warning anew and draws a long folder behind a `│`: both
titles are read, the warning is not.

A dialog of a start worded as none known, but with an option pointed at and ending on the hint of
its keys, `enter to confirm · esc to …`, is still one: the card of the guess is shown, to be answered in the terminal, rather than an empty
conversation.

It asks the same way about the files a `CLAUDE.md` or a rule imports from outside the folder:
`External imports:`, the files, then `❯ No, disable external imports` and `Yes, allow external
imports`, no digit, `esc to disable` under them. Until it was read, the guess of a start saw no
dialog there and showed nothing, the session left empty. Read off the screen, it becomes a request
that lists the files, answered from the conversation: the down arrow, then Return — typed once the
screen, read again, shows the arrow moved — allows them; Escape disables them. Both only while the
screen shows the same files, however the terminal wraps them.

One dialog of a start may follow another: in a folder not trusted yet, the imports are asked about
once the trust is given. A dialog read off the screen and answered, the hooks still silent, the
guess of a start is made again after the same ten seconds, and the screen read again. A guess no
screen confirmed is not made twice: hooks that never speak would be guessed at for ever.

### What would be allowed is what is shown

A permission whose payload was cut at the hook's limit can only be refused from outside. Text an
agent wrote is shown with its control characters, escape sequences, direction changes and
invisible characters named (`DisplaySafeText`), never interpreted.

### Codex's questions come from its rollout

`request_user_input` has a `PreToolUse`, but a new Codex hook would have to be approved again by
every user. The rollout already says it — a `function_call` named `request_user_input`, then its
`function_call_output` — and reading it needs no approval. The rollout is the one created for the
working directory once the session started, as the identifier capture finds it. Nothing says when
the question is drawn, so it is shown and answered in the terminal.

### The palette, and what signals a request

The palette sits over the foot of the sidebar, in its column: it cannot cover the session in front,
whose own requests stay in its terminal. It lists every column's requests, oldest first, and folds
into a count (`WorkspaceLayout.isRequestPaletteCollapsed`). ⌥⌘P gives it the keyboard.

A request arriving while the application is in the background is notified. The notification says
the kind of request by default, the command or question if the user asks for it, and nothing on a
lock screen. A permission can be allowed or refused from it: Allow requires unlocking first, and is
offered only for a request armed and shown in full. The Dock counts every pending request.

## Consequences

- The keymaps are the CLIs' conventions, not an interface. Fixtures pin them; a CLI that changes a
  key makes the palette type a key its dialog ignores, or one it reads differently — which is why a
  refusal is Escape and no option is picked with Return.
- Two Codex sessions started in the same folder in the same seconds could show each other's
  question. It is only shown, never answered.
- A process of the same user that writes a false line into a log can make a false card appear
  (ADR 0022). Answering it types a digit or Escape into that session's terminal, nothing more.
