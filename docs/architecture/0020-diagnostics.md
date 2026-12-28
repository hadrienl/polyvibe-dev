# 0020 — Diagnostics: a log that cannot leak, and an export the user reads first

- Status: accepted
- Date: 2026-09-24
- Issue: [#19](https://github.com/hadrienl/vibe-manager/issues/19)
- Supersedes: ADR 0003's `AgentDiagnostic.redact(path:)`, replaced by `RedactedPath`

## Context

Until #19, the application wrote nothing about itself. The terminal host had one `Logger` with three
fixed messages, and `AgentDiagnostic` was only shown on screen. A user whose sessions did not come
back after a crash had nothing to send, and nobody had anything to read.

A log in this application has an unusual problem: almost everything it handles is private. Session
names, prompts, notes, folder names, terminal output, the environment given to an agent (proxy
variables may carry credentials) — any of them in a log file is a leak waiting for a bug report.
The ticket makes it an acceptance criterion: no prompt, token or secret in the logs by default.

## Decisions

### Safe by type, not by care

`DiagnosticEvent` has no place for free text.

- Its name is a `StaticString`, and so is every field name: they can only be literals of the
  source.
- A field's value is a `DiagnosticValue`: a count, a size, a duration, a flag, a code (`errno`,
  `OSStatus`, exit status, signal), a `DiagnosticToken`, a `SessionPseudonym`, a `RedactedPath` or
  a `DiagnosticVersion`. There is no `String` case.
- A `DiagnosticToken` is built from a `StaticString` literal, or from the raw value of an
  enumeration declared `DiagnosticTokenConvertible`. `AgentProviderID`, which could be read back
  from an old store, names only the providers this build knows and says `other` for the rest.
- An error is logged by its type and its code, never by `localizedDescription`, which carries
  paths and sometimes command output.

A prompt cannot be logged by accident: it does not compile. Debug events, enabled by
`defaults write eu.hadrien.VibeManager DiagnosticsVerbose -bool YES`, are made of the same types:
verbose is not indiscreet.

### Sessions by pseudonym, paths by hash

A session is `s-` and the first 8 hexadecimal characters of an HMAC-SHA256 of its identifier, keyed
by 32 random bytes in `Logs/.salt` (`0600`), created once and never exported. The log and an export
correlate with each other; neither leads back to the store without the salt. The host reads the
same salt, so a session reads the same in `app.jsonl` and `host.jsonl`.

A path becomes a `RedactedPath`: the home folder is `~`, and each component under it is `…` and the
first four hexadecimal characters of its SHA-256, except a short list of tool folders (`.local`,
`bin`, `.npm-global`, `Library`…). The folders tools are installed in (`/usr/local/bin`,
`/opt/homebrew/bin`, `/Applications/Xcode.app`…) stay readable, because a binary not found is
diagnosed by where it was looked for. Anything else is hashed whole.

### Local, bounded, and in two places

`~/Library/Logs/Vibe Manager/` holds `app.jsonl` and `host.jsonl`; an isolated copy writes to
`<VIBE_DATA_DIRECTORY>/Logs/`, and gives the host that folder in its launch arguments
(`--log-directory`) rather than letting it guess. One JSON object per line, written in append from
one serial queue: a caller never waits for the disk. Files are `0600` in a `0700` folder, flushed to
disk only for `error` and `fault`.

A file rotates past 5 MB, or once its first line is a week old, into `<name>.1.jsonl`, which is
removed once its last line is a week old: never more than 10 MB per process, never older than two
weeks. A line that cannot be written — a full disk — is counted, and the count is written as
`diagnostics.linesDropped` once writing works again. Logging never fails or slows the action it
describes.

Every event also goes to the unified log, subsystem `eu.hadrien.VibeManager`, one category per
module, for Console.app and Instruments. It is marked `.public`: its content is safe by
construction.

### What is logged is a closed list

Lifecycle (launch with version, macOS, architecture and signature; the verdict on the previous run;
the quit route; the deadline reached), sessions (created, launched, adopted, exited with state, code
and duration, refused, switched, archived, handed off), the host on both sides (launched, connected,
refused, verification failed, fallback in the application, client attached and detached, idle exit,
stop requested, output truncated), agent detection (provider, state, source, version, duration),
`git` (the verb only, code, duration, timeout, the repository redacted — at `debug` unless it
failed), the store (write failure by `errno`, corruption, restoration, migration, permissions
repaired), notes (read or write failure by `errno`). Adding an event is a pull request that goes
through the same types.

### The export is read before it is saved

Help → Export Diagnostics…, also in Settings and on a store that could not be read. A sheet shows
**the exact text** the archive will hold, file after file, in a read-only view that can be searched,
and says in one sentence what is not in it: what the terminals showed, prompts, notes, the names of
sessions and folders. Save… opens a save panel on `Vibe Manager Diagnostics <date>.zip`. There is
no upload, no mail link, no automatic crash report.

The archive holds `summary.txt` (version, signature, settings), `agents.txt` (each agent's last
detection: state, version, redacted directory, authentication as a token — the export never asks the
agent again), `store.txt` (schema, counts by status, sizes, backup, damaged copies), `runtime.txt`
(the runtime document's phase, the previous verdict, the host's identity and each session's state by
pseudonym), the log lines of the last 7 days, and the system's crash reports of the last 30 days
with every path redacted — escaped, spaced or on another volume — and the user's short name replaced.

Building the files is a pure function of `DiagnosticSnapshot`, which can only hold the types above.
The archive is a ZIP written in memory (deflated with the Compression framework, CRC-32 computed
here): no tool is run.

### Windows and Linux: Windows' errors, and a detailed log (#905)

Added on 2026-12-27, after a crash on Windows that nothing had recorded.

- The export is offered there too. The window's question says what it holds and leaves out, then
  asks where to save it; there is no preview, the file is read once saved. On Windows it adds
  `crashes/windows-errors.txt`: from the Application log, the crashes and hangs of Polyvibe of the
  last 30 days, reduced to named fields (module, version, exception code, offset). A path, an
  account or the computer's name is never copied, and a value of another shape is `<left out>`.
- Settings › Privacy › Detailed log, off by default, keeps the `debug` events as well, under the
  same key, `DiagnosticsVerbose`. It takes effect at once in the application,
  and lasts until turned off. Its events are of the category `interface`: the commands of the
  menus, what is sent (that it was, never what), the questions and notifications shown, the menus
  and the conversation drawn, the session shown, the panel open over it, and each session's status,
  agent, activity and number of requests; with them, the quota an account gave, as a percentage.
- A command, a question shown, a notification, the menus or the conversation drawn is said twice,
  `began` then `ended`: a crash in between leaves `began` alone at the end of the file. What a
  command goes on doing afterwards, as a task, is not covered by it. What is sent or answered is said
  once, before it is.
- While it is on, a line is handed to the system before the action goes on, where the log otherwise
  never makes a caller wait: a process that stops dead loses nothing. The bounds do not change:
  5 MB, one rotation, a week.
- The types are the same: a menu item is logged by a word of the source, and `other` when it has
  none. Nothing is sent by the application.

### Windows: a file of a crash (#905)

Added on 2026-12-28. The module and the offset Windows records did not tell the cause of that crash:
the calls that led to it do.

- While the detailed log is on, and then only, a crash may leave a minidump in `CrashDumps`, in the data
  folder, which the user alone reads. Three at most, the last ones; turning the log off deletes them.
- It is not written by the process that falls, whose memory cannot be trusted any more, but by
  another, in one of two ways. Windows' own report goes on after either.
  - `PolyvibeCrash.exe` is started with the setting and waits. The application's last exception
    filter wakes it, and holds the process until the file is written. The helper ends the process
    after eight seconds if writing takes longer: it holds all its threads meanwhile. It ends with the
    application, or with the setting.
  - `PolyvibeCrash.dll` is registered with Windows Error Reporting
    (`WerRegisterRuntimeExceptionModule`, and the list `RuntimeExceptionHelperModules` of the user's
    own registry, without an administrator), which loads it in `WerFault.exe`. It serves the ends
    that reach no filter (a fail-fast; a full stack may not either), and writes nothing when the first has.
- The second alone was not enough: on GitHub's machines Windows Error Reporting took 3 crashes of
  Polyvibe out of 14, and none of 10 of a program unrelated to it. For the ends that reach no filter,
  no file therefore does not mean no crash. Microsoft does not document that the user's list is enough
  either. On real crashes of WinUI, the job “Interface proof” requires a file of the first way each
  time, and measures the second, which took 3 of those 14 with the user's list alone.
- It holds the threads and their stacks, the registers, the modules and their versions. Not the heap,
  the environment or the command line, nor the folders of the modules. Windows blanks in the stacks
  what the calls do not need (`MiniDumpFilterMemory`), which is no promise: **the file may hold
  fragments of a session**, and the setting says so. It is therefore no part of the export, whose
  question says it when there is one. The user finds it with “Show Crash Files”, and gives it or not.
- `Polyvibe.pdb` gives the names of the application's own functions. It is kept with each build of the
  workflows (`symbols-windows`, `Polyvibe-windows-symbols`), not in the package.

## Consequences

- A bug report can carry an export without the user having to trust anything they did not read.
- A new event costs a line, and a new kind of value costs a review: the types are the policy.
- The canary scenario of #19 (sessions whose name, prompt, notes, folder, proxy variable and terminal
  output all carry `VIBE-CANARY-<uuid>`) reads `app.jsonl`, `host.jsonl` and the export, in clear and
  in base64, and fails on the slightest occurrence.
- `RedactedPath` hashes are short on purpose: they tell two folders apart in one export, they are
  not meant to resist a dictionary of the user's own folder names, which the salt-less hash does not
  claim to.

## Rejected alternatives

- **A string log with a redaction pass.** Every redaction list misses the next field someone adds.
- **Sending crash reports.** Not in V1, and never without the user choosing to.
- **Reading `auth status` again at export time.** The export would then run the agent's CLI, which
  may print an account or an organisation, at the one moment the user expects a read-only action.
