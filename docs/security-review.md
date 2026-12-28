# Security review

What the application runs, with what, for how long, and how it stops it. Written for #19 and kept up
to date: a change that adds a way to start a process, reads a new secret-bearing file or widens an
environment updates this document in the same pull request.

`ProcessLaunchInventoryTests` enforces the first table. It fails when `Process(`, `posix_spawn(`,
`system(`, `popen(`, `fork(`, `exec*(` or `CreateProcessW(` appears in a production source other than the four
launchers listed below (`BoundedProcess+Windows` and `PseudoConsole` included), and the `execv` of `ControllingTerminal`, which only turns a process one
of them started into the shell it was started for.

## Process launch inventory

| Launcher | What it starts | argv | Environment | Timeout | Stopped by |
|---|---|---|---|---|---|
| `PseudoTerminal` (`VibeTerminal`) | An agent, or a login shell, in a terminal | `TerminalSpec.arguments`, an array; the provider puts `--` before the prompt | `TerminalSpec.environment`: `AgentEnvironmentPolicy` allowlist plus what the provider declares; never an `*_API_KEY` | None: a session lasts as long as the user wants it | `SIGTERM` to the session's group, 3 s, then `SIGKILL` to the group. A side terminal (#43) is hung up on first — `SIGHUP` to its shell and to every group whose controlling terminal it is (`KERN_PROC_TTY`), 1 s — and those groups are swept with the shell's. `ChildProcessGroupGuard` kills the group from `atexit`. |
| `ControllingTerminal` (`VibeTerminal`) | Not a launch: the application's own binary, started by `PseudoTerminal` with `--terminal-exec <path> <argv0> <arguments…>` for a side terminal's shell, takes its terminal with `TIOCSCTTY` and `execv`s the shell in the same process (ADR 0030) | The shell's, passed through unchanged | The shell's, from `posix_spawn` | As the shell | As the shell: it is the shell once `execv` returns; a failed `execv` exits 127 |
| `ExecutableTerminalHostLauncher` (`TerminalHost.swift`) | The terminal host: the application's own binary with `--terminal-host <directory>` | Fixed | `HOME USER LOGNAME TMPDIR PATH LANG SHELL` | None: the host leaves by itself when it has no session and no client for 5 s | `stopAll`, then `goodbye(keepRunning: false)`. A client that vanishes without `goodbye` makes the host stop everything (ADR 0017). |
| `SpawnedFullDiskAccessProbe` (`CurrentFullDiskAccess.swift`) | The application's own binary with `--probe-full-disk-access`, answering for itself to TCC: it opens the TCC database's path, reads nothing, and exits `0` or `1` (#76) | Fixed | `HOME USER LOGNAME TMPDIR PATH` | 10 s, then `SIGKILL` | Exits by itself at once; reaped with `waitpid` |
| Sparkle (`VibeUpdates`, a binary framework) | When an update is installed (#92, ADR 0033): its `Autoupdate` helper and `Updater.app`, from the framework in the bundle, which replace the bundle once the application has quit and relaunch it | Sparkle's | Sparkle's | None: they end once the bundle is replaced | Themselves. Nothing is started before the user chose Install and Relaunch, or quit with an update downloaded |
| WinSparkle's installer, on Windows (`polyvibe_program_run`, `CWinSparkle`, #515, ADR 0047) | The next version's installer, whose signature WinSparkle has checked, as the last thing the application does | Fixed, plus the path of the running program | The application's | None: it must outlive the application, out of its job where the job allows | Itself, once the program is replaced. Nothing is started before the user accepted the version |
| `polyvibe_crash_files_start` (`CCrashFiles`, #905, ADR 0020), on Windows, only while the user has turned the detailed log on | `PolyvibeCrash.exe`, beside the application, which waits for it to stop dead and then writes a minidump in `CrashDumps`, in the data folder. It sends nothing | Three handles and an address, in hexadecimal. The handles are the only ones it inherits: the application's process (to read it, and to end it once it has stopped dead and writing takes more than 8 s) and two events | The application's | None: it waits as long as the application runs | Itself, once the application ends or the setting is turned off |
| `AppImageFile` (`DetachedProcess`, #515) | On Linux after an update, `/bin/sh` with a fixed script that waits for the application to end, 30 s at most, then becomes the AppImage | The application's process number and the AppImage's path, as arguments and never in the script | The application's, less what the AppImage's runtime sets | 30 s, then it is Polyvibe | Itself |
| `CompanionLink` (`VibeCompanionLink`, #347) | The mobile companion's agent, `Contents/Helpers/Polyvibe Companion.app`, the only bundle holding the iCloud and push entitlements; in every build of the maintainer's team, releases included (#397), and started only once the user turns on Settings › iPhone Companion. Through Launch Services (`NSWorkspace.openApplication`, a new instance), not spawned: it is the application CloudKit's pushes are delivered to | `--link <socket> --state <directory>`, fixed | Launch Services' | None: it leaves when the link's socket closes, after writing the Mac offline (10 s at most) | The application closing the socket at quit. The socket, in the host's private directory, only serves a peer signed by the same team as `eu.hadrien.VibeManager.CompanionAgent`, and the agent only talks to `eu.hadrien.VibeManager`. Started again at most 3 times if it leaves while the application runs. Its direct channel admits only the iPhones whose iroh endpoint the user's private iCloud database lists (#398). It hands the application the Allow or Deny chosen in a phone's notification (#401): an `answer` record of that same private database, given only to the very request it names, while it still waits, within 10 minutes |
| `StreamingProcess` (`VibeProcess`, #480) | A device bridge, `Contents/MacOS/sim-bridge <UDID>`, `emu-bridge <gRPC port>` or `adb-bridge <serial> <scrcpy server>` (#526), through `DeviceBridge` (`VibeDevices`): the application for a simulator in a web view tab, the companion agent for the phone's mirror. `sim-bridge` loads CoreSimulator and SimulatorKit, Xcode's private frameworks, from their installed paths — SimulatorKit from the Xcode `DEVELOPER_DIR` names, which the application sets to what `xcode-select -p` answered (`DeviceCatalog`, below) when the user set none, else `/Applications/Xcode.app`; the bridge starts no process to find it (A3); `emu-bridge` talks to the emulator's gRPC on `127.0.0.1`; `adb-bridge` talks to the user's adb server on `127.0.0.1` (`ANDROID_ADB_SERVER_PORT`, else 5037) and starts nothing itself: through adb it pushes `Contents/Resources/scrcpy-server` (scrcpy 5.0.1, Apache 2.0, its SHA-256 checked by the build) to the phone's `/data/local/tmp`, runs it with `app_process` as the phone's `shell` user, and opens its two sockets; the server deletes its file once started and leaves when its sockets close | The device: a UDID, a port, or a serial and the server's path | `HOME USER LOGNAME TMPDIR PATH DEVELOPER_DIR ANDROID_ADB_SERVER_PORT` (`DEVELOPER_DIR` from `xcode-select -p` when the user's environment has none), plus `EMU_TOKEN` when the emulator's `pid_<pid>.ini` holds a `grpc.token` | None: a bridge lasts as long as its tab or the phone's stream | Its input closed — a bridge leaves at the end of its input — then `SIGTERM` to its group, 1 s, then `SIGKILL`; registered with `ChildProcessGroupGuard` until reaped. Launched as `BoundedProcess` launches, standard error on `/dev/null` |
| `StreamingProcess` (`VibeProcess`, #677) | An aside's agent, through `CommandLineAsideAnswerer` (`VibeAgents`), one per question: `claude -p --resume <id> --fork-session --no-session-persistence --setting-sources "" --settings {"disableAllHooks":true} --permission-mode dontAsk --tools Read,Grep,Glob,Write,Edit,WebSearch --strict-mcp-config …`, or `codex exec fork --ephemeral --ignore-user-config --ignore-rules … <id> -` with the hooks, apps and plugins disabled | The conversation's identifier, the model and the effort; the prompt on its standard input, never in argv | The agent's launch plan: `AgentEnvironmentPolicy`, the account's folder included | None: it lasts as long as its answer, until the user stops or erases the aside, or closes the session | As a bridge, above, with its standard error on a pipe of its own; it can write in `Asides/<session>` (`0700`) of the data folder alone, and speaks for its session to the web view while it runs (ADR 0051, 0023) |
| `BoundedProcess` (`VibeProcess`) | Everything else, below | An array | Explicit, required by the type | Required by the type | `SIGTERM` to the group, a grace period, then `SIGKILL` to the group; whatever the command left in its group once it has exited is stopped the same way |

Every `BoundedProcess` command runs with `POSIX_SPAWN_SETPGROUP` (a group of its own, no new
session: these commands have no terminal and must not acquire one), `POSIX_SPAWN_CLOEXEC_DEFAULT`
(no descriptor but the three it is given), default signal dispositions and an empty signal mask,
standard input on `/dev/null` unless the caller hands it one, and at most 1 MiB kept from each output stream unless the caller
asks for another bound. It is registered with `ChildProcessGroupGuard` while it may run.

Linux launches the same way, `POSIX_SPAWN_CLOEXEC_DEFAULT` excepted: it has none, and
`posix_spawn_file_actions_addclosefrom_np(3)` closes every other descriptor instead. A pipe there
cannot refuse `SIGPIPE`: the application ignores it once it first writes to a child, and every child
gets the default back. Windows has no process group (#485): `BoundedProcess+Windows.swift` creates
the child suspended with `CreateProcessW`, puts it in a Job Object of its own with
`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, and only then resumes it; it inherits its three handles and no
other (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`), gets no window and exactly the environment given.
Stopping it is `TerminateJobObject`, at once, the whole tree with it: Windows has no `SIGTERM` for a
process without a window. `ChildProcessGroupGuard` holds the only handle to each job, so the tree
goes when its command is reaped, and with the application, even one that crashes.

A terminal on Windows (#501, ADR 0047) is started by `PseudoConsole.swift` in the same way —
suspended, in a kill-on-close Job Object registered with `ChildProcessGroupGuard`, then resumed —
attached to a pseudo console (ConPTY) instead of three handles, with `bInheritHandles` false: the
console's own ends are duplicated into its host by `CreatePseudoConsole`. Stopping it closes the
console first, the hang-up of a console (`CTRL_CLOSE_EVENT`), then after the grace period
`TerminateJobObject`. A batch file goes through `cmd.exe` as `BoundedProcess` sends it, below.

The terminal host on Windows (#502, ADR 0047) is started by `WindowsDetachedProcess`
(`NamedPipe.swift`): the application's own executable, `CreateProcessW` with
`DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB`, `bInheritHandles`
false, the system's few variables as its environment. It is the one child deliberately left out of
a kill-on-close job, since it must outlive the application; it leaves by itself when idle, as on the
Mac, and the agents it starts are each in the Job Object of their pseudo console, which it holds.

A batch file — npm installs `claude.cmd` and `codex.cmd` — is never handed to `CreateProcessW`,
which would run it through `cmd.exe` with the C runtime's quoting, which `cmd.exe` does not read: an
argument holding `&` or `|` would run a command (CVE-2024-24576, "BatBadBut"). `BoundedProcess`
starts the system's `cmd.exe` itself with `/e:ON /v:OFF /d /c` and a line `BatchFileCommandLine`
writes (#487): the script and every argument not made only of letters, digits and `#$*+-./:?@\_`
quoted, `"` doubled, `%` neutralised by `%cd:~,%`; an argument holding a carriage return, a line feed
or a nul fails the launch instead of reaching `cmd.exe`. `BatchFileCommandLineTests` sends `&`,
`|`, `^`, `%PATH%`, `"`, `!`, `<`, `>` and spaces through a shim npm wrote, to node, on Windows.

| Caller of `BoundedProcess` | Command | Environment | Timeout | Output kept |
|---|---|---|---|---|
| `AgentAvailabilityProbe`, through `SystemProcessProbe` | `<agent> --version` | `AgentEnvironmentPolicy` | 5 s, retried once at 10 s | 64 KiB |
| `AgentAvailabilityProbe`, through `SystemProcessProbe` | `claude auth status --json`, `codex login status` | `AgentEnvironmentPolicy` | 5 s, retried once at 10 s | 64 KiB |
| `FileSystemExecutableLocator`, through `SystemProcessProbe` | `$SHELL -l -c "command -v -- '<binary>'"`, the binary name single quoted, and the only command ever interpolated into shell text | `AgentEnvironmentPolicy` | 3 s, retried once at 10 s | 64 KiB |
| `ProcessGitCommandRunner` | `git -c core.fsmonitor=false -c core.hooksPath=/dev/null <verb> …`, verbs: `status --ignore-submodules=dirty`, `config --includes --get-regexp` (before a `status`), `rev-parse`, `symbolic-ref`, `reflog`, `for-each-ref`, `merge-base`, `rev-list`, `remote get-url`, `diff --no-ext-diff --no-textconv` between two commits | `HOME PATH USER LOGNAME TMPDIR SSH_AUTH_SOCK`, English locale, `GIT_TERMINAL_PROMPT=0`, `GIT_OPTIONAL_LOCKS=0`, `GIT_PAGER=cat`, `GIT_NO_LAZY_FETCH=1`; for `status`, `GIT_CONFIG_*` switching off the repository's filter drivers, aliases, Git LFS extensions and named hooks | 30 s for the inspector, 120 s otherwise | 64 MiB; beyond that the command is reported as failed, never parsed cut |
| `GitExecutable` | `/usr/bin/xcode-select -p` | As `git` | 5 s | 4 KiB |
| `DeviceCatalog` (`VibeDevices`, #480) | `/usr/bin/xcode-select -p`, once known kept, when `DEVELOPER_DIR` is not set: before listing simulators and opening a bridge | As the bridges, without `EMU_TOKEN` | 5 s | 4 KiB |
| `CodexAppServerProcess` (#45) | `codex app-server -c hooks.<Event>=[…]…`, fed `initialize` and one call — `hooks/list`, or `config/batchWrite` of the approval of our hooks alone — on its standard input, kept open until the answer comes | The agent's launch plan: `AgentEnvironmentPolicy`, `CODEX_HOME` included | 5 s | 1 MiB |
| `AccountQuotaProbe` (#599), through `CodexAppServerProcess` | `codex app-server`, fed `initialize` and `account/rateLimits/read` on its standard input, kept open until the answer comes. Codex asks its server with its own sign-in: no token is read by the application | The account's launch plan: `AgentEnvironmentPolicy`, `CODEX_HOME` of the account included; started in an empty folder of the temporary directory | 20 s: codex-cli 0.171 answers only once its refresh of the models has given up, five seconds in | 1 MiB; decoded into `CodexQuotaResult`, two windows and a plan |
| `AccountQuotaProbe` (#599) | `claude -p /usage --output-format stream-json --verbose --no-session-persistence --allowed-tools "" --strict-mcp-config --settings {"disableAllHooks":true}`: a local command, answered without the model (`num_turns` 0, cost 0), no transcript written, no hook or MCP server started; standard input on `/dev/null`, or the CLI would read it | The account's launch plan, `CLAUDE_CONFIG_DIR` of the account included; empty folder | 20 s | 1 MiB; only the `usage_report` line is decoded, into `ClaudeQuotaLine`: kinds, shares, resets, a model's display name |
| `AccountQuotaProbe` (#599) | `agy -p /usage --output-format json`: a local command, 0 token, 0 turn | The agent's launch plan; empty folder | 20 s | 1 MiB; decoded into `AntigravityQuotaAnswer`: group names, bucket ids, shares left, resets |
| `DeviceCatalog` (`VibeDevices`, #480) | `/usr/bin/xcrun simctl list devices booted -j`, and `simctl shutdown <UDID>` when the user stops a simulator from its tab | As the bridges, without `EMU_TOKEN` | 20 s for the list, 60 s for a shutdown. Agent/companion listings share a simulator snapshot refreshed in the background (5 s freshness); a cold snapshot waits at most 200 ms. A failed probe retains the last successful snapshot. The Mac picker probes independently. | 8 MiB |
| `DeviceCatalog` (`VibeDevices`, #526) | The user's `adb` — `$ANDROID_HOME`, `$ANDROID_SDK_ROOT`, Android Studio's `~/Library/Android/sdk`, then Homebrew's, the first executable — with `devices -l` to list the phones, every second while the Mac or companion device picker is open, and `start-server` as a phone's bridge starts. Either starts adb's server if it is not running; the server detaches itself (`setsid`), so it outlives the command's group, as when Android Studio starts it | As the bridges, without `EMU_TOKEN` | 20 s | 1 MiB |
| `PiperSpeechSynthesizer` (`VibeDesktopSpeech`, #511), on Linux only, once the user has downloaded it from Settings › Voice | `/usr/bin/python3.12` (or 3.13, 3.14, or the same name in `/usr/local/bin`, then in the absolute folders of `PATH`) `-I -S -X utf8 -c <fixed script> <Piper's folder> …`: once to check that it runs, once to unpack its packages with the standard library, then `piper_tts --model … --output-raw` for each passage read, the text on its standard input, never in argv. Its packages and voices are pinned by address, size and SHA-256 (`PiperRelease`), checked before they are unpacked | `PATH=/usr/bin:/bin`, `LANG`, `HOME` set to Piper's folder; nothing of the user's | 20 s to check, 5 min to unpack, 2 min a passage | 1 MiB to unpack, 64 MiB of sound a passage |

`Process` is not used anywhere in production code. It gives no control over the process group,
passes every descriptor the application has not marked close-on-exec, and only ever signals the one
pid, so a `git` that started a helper or a login shell whose profile started one left it running.

## Conversation command launchers

Local Markdown links ending in `.command` offer a Run button. After the user confirms the
script's displayed path, the conversation sends `! open -- '<path>'` through the existing agent
shell mode. The path is single quoted, with embedded quotes escaped; all terminal control
characters and line breaks are rejected. Only relative paths and local `file:` URLs qualify,
never a remote host or web URL.
The session resolves relative paths in its working directory and retains its usual shell-command
history. This intentionally executes a user-confirmed script; unlike ordinary URL links and
attachment previews, it does not claim the file is safe to open as a document. The application
does not spawn another process directly, and macOS owns the lifetime of the launched script.

## What was checked

### Antigravity (#538)

`agy --version` uses the existing bounded probe. `agy models` uses the same runner with a 15 s
timeout and 64 KiB output bound, with concurrent requests coalesced and results cached. Both
receive the provider's allowlisted environment; proxy and certificate variables are the only
additions. No API keys, credential files or keychain queries are introduced by Polyvibe.

Interactive `agy` runs in the existing PTY/terminal host, with argv as an array. Its initial prompt
is the value of `--prompt-interactive`; native resume is an explicitly validated conversation UUID.
Remote control and permission bypass are never enabled. The user's approval preference is read for
each launch and resume, and has three states. **As Set in the CLI**, the default and what a
configuration with no choice saved gets, imposes nothing: no `--mode`, no `--sandbox`, and no
approval key in `--settings`, so the CLI's own configuration decides (agy's default is Auto). Manual
explicitly overrides global automatic defaults with `agentMode: ""` and
`toolPermission: "request-review"`. Automatic uses native `--mode auto`,
`--sandbox` and `toolPermission: "proceed-in-sandbox"`; commands outside the sandbox still go
through the CLI's own review. Existing allow/ask/deny rules apply in either mode. Settings are
merged with the activity override into one JSON object, never interpolated through a shell and
never written into the user's CLI configuration. No `--dangerously-skip-permissions` is used.

An endpoint driven by `agy` gets the gateway's loopback URL (`…/s/<token>`) and the session's
random token in `AGY_LLM_GATEWAY_URL` / `AGY_LLM_GATEWAY_API_KEY`, in the process environment like
Codex's `VIBE_ENDPOINT_TOKEN`, never on the command line; the endpoint's own key stays in the
keychain, read by the gateway. Inherited `AGY_LLM_GATEWAY_*`, `GOOGLE_GEMINI_*`, `GEMINI_API_KEY`,
`GOOGLE_API_KEY` and `AGY_ADC_AUTH` are removed so the session cannot reach another model or
account. Such a session is always Manual. The gateway's new Chat Completions reader accepts inline
`data:` images only and never fetches a URL a request names.

Session-only `--settings` supplies an inline status command. It uses `/bin/sh`, `head`, `cat`,
`plutil`, `awk` and `printf`, reads at most 4 MiB, drains stdin and extracts only the validated conversation
UUID, allowlisted agent state, two boolean flags (confirmation pending/background work) and, since
#599, the `quota` buckets' remaining fraction and reset time, stripped to `A-Za-z0-9._:;=@+-` and
cut to eight buckets and 512 bytes so that no value can end the JSON string it is written in.
Nothing from the state payload is evaluated as code. The existing enabled user status command is
shell-quoted as a positional parameter and run with the same input and output, as the CLI already
does. No global or project configuration is written. A malformed/unreadable settings file is not
modified. The existing activity log's private directory and permissions apply; no new log type
or socket is introduced. The application reads only the UUID-derived CLI transcript, confirming
its existence before persisting an identifier; it does not open the CLI's conversation database.

Since #541 a command's permission is answered from the card. The request is read off the screen
alone — agy reports none — and everything in it is the agent's: it is shown, never interpreted.
Keys are only digits the dialog draws, typed only while two readings of the screen still show the
same command, line for line, and "always" only for the prefix that was read. A screen showing the
dialog's title more than once, or not after a truly blank row, is not read, so a command cannot
forge the title through a wrapped line; a folded command may only be refused. The persistent option
is agy's own: it writes to agy's `settings.json`, as in the terminal; Polyvibe writes nothing.

- **No shell with user data.** Arguments are arrays from the provider to `posix_spawn`. The one
  shell command line is the login shell lookup above, whose only parameter is the binary name of a
  provider, single quoted.
- **The prompt goes after `--`**, so a prompt that starts with `-` is never read as an option.
  Model identifiers are validated against a pattern before they reach argv.
- **Environments are allowlists.** The application's environment is never passed on whole. No
  variable ending in `_API_KEY`, `_TOKEN` or `_SECRET` is forwarded unless a provider declares it,
  and neither built-in provider does. Both declare the proxy and certificate variables
  (`HTTPS_PROXY`…), which may carry credentials: they reach the agent and its probes, and nothing
  else — the diagnostics log and export never read an environment (the canary scenario puts one
  in `HTTPS_PROXY` to prove it).
- **Files are owner only.** The session store, its backup, the quarantined `*.corrupt-*.json`
  copies, `runtime.json`, notes, templates, usage and logs are written `0600`, through a temporary
  file and a rename; their folders are created `0700`.
- **The terminal host's peer is verified** by the kernel's audit token against the application's
  designated requirement (ADR 0017), and its socket lives in a `0700` folder of the per-user
  temporary directory.
- **`SO_NOSIGPIPE`** on the host socket, and `SIGPIPE` ignored in the host.

## Findings and decisions

| # | Finding | Risk | Decision |
|---|---|---|---|
| A1 | `git status` ran without `core.fsmonitor=false` | A repository the user only **displays** in the inspector could run a command from its own `.git/config`: the usual way a hostile repository runs code in whoever looks at it | **Fixed.** Every command is prefixed with `-c core.fsmonitor=false -c core.hooksPath=/dev/null`, and `diff` gets `--no-ext-diff --no-textconv`. `core.hooksPath` covers the folder of hooks, not the hooks Git 2.54 lets a configuration declare by name: no command run takes an optional lock, so none fires them, and a `status` disables them (A17). The user's global configuration is still read for the rest (`safe.directory`, identity). `HostileRepositoryTests` proves a repository with both set runs nothing. |
| A2 | Probes, `git` and `xcode-select` were started with `Process()`: no group, no guard, only the pid killed on timeout | A login shell whose profile starts a daemon, or a `git` that starts a helper, left grandchildren behind | **Fixed** by `BoundedProcess`. |
| A3 | `xcode-select -p` was waited for **without a timeout**, with the whole inherited environment | The application could hang when looking for `git` | **Fixed**: `BoundedProcess`, 5 s, environment allowlist. |
| A4 | A data folder that **already existed** was never brought back to `0700` | A store created by an early build, or restored from a Time Machine backup, could be readable by the other accounts of the Mac | **Fixed**: at launch, `DataDirectoryPermissions` tightens the data folder, `Notes/`, `Usage/` and `Logs/`, and the files directly inside them. The quarantined `*.corrupt-*.json` copies were already written `0600`; a test now proves it for a damaged store that was `0644`. |
| A5 | The initial prompt is passed in argv | Visible to `ps` for **the same user** | **Accepted and documented.** Passing it on standard input would change the CLI's mode (non interactive), and a process of the same user can already read `sessions.json` and `/dev/ttys*` (ADR 0017). See [operations](operations.md#known-limits). |
| A6 | Without a Team ID, the host's peer requirement is the bundle identifier alone | An ad hoc binary of the same user carrying that identifier could talk to the host | **Acceptable in development** (ADR 0017), **refused for a release**: `Scripts/release.sh` stops if `codesign -d -r-` does not name the team (`certificate leaf[subject.OU]`), and `Scripts/clean-install-check.sh` proves the notarized host refuses a binary signed ad hoc under the application's identifier. |
| A7 | The host inherited launchd's soft limit of 256 descriptors | About twenty sessions plus their probes reached `EMFILE`, in the middle of serving the others | **Fixed**: the host raises its soft limit to `min(hard, 4096)` when it starts, and refuses a 65th running session with `TerminalError.tooManySessions`. |
| A8 | `mock-agent.sh` ships in the Release bundle | None: it is sealed by the signature and only enabled by `VIBE_ENABLE_MOCK_AGENT`, which only the user can set | **Kept**: it is what lets the smoke test run against the notarized build. `release.sh` checks it is there and sealed. |
| A9 | A session stopped on purpose only had its group signalled while its leader ran: an agent that exited on `SIGTERM` left a child that ignores it in the group | An orphan with no terminal and nobody to see it | **Fixed**: once the leader has exited, whatever is left in its group is killed (`PTYTerminalSession.sweepGroup`). |
| A10 | A terminal host killed while the application runs closed its terminals with a hang-up, which an agent may ignore | Agents running unseen until the next launch | **Fixed**: the application stops every group the host ran for it at once, after checking each is still the one it recorded (ADR 0011's rule), and the session ends saying the host stopped. |
| A11 | The web view's channel (#69) lets an agent click, type and run JavaScript in pages the user may be signed in to | An agent acting as the user on a forge, a mailbox, a bank | **Decided in ADR 0023**: acting is free only on this Mac (`localhost`, loopback, `file:`), asked everywhere else, and each "Always Allow" is per site, listed and removable in Settings. A connection is accepted only from a process that descends from a session's agent (pid and start time checked at every link), for that session alone; no secret is put in an agent's environment or command line. `BrowserPolicyTests`, `BrowserChannelAuthorizerTests` and `BrowserChannelTests` (a real child process accepted, a stranger refused) prove it. |
| A12 | Claude Code is started with `--allowedTools mcp__vibe-browser` | Claude no longer asks before a web view tool | **Accepted**: Polyvibe asks before anything is done as the user, and a second question on the same call adds nothing. The user's other tools keep their own rules. |
| A14 | The application replaces itself with what a feed on the Internet offers (#92) | A compromised feed, Pages site or GitHub account delivering a malicious build to every copy | **Decided in ADR 0033**: an archive is installed only if its EdDSA signature verifies with the key the application carries **and** the application inside is signed with the same Developer ID — checked before anything is extracted. The private key is a secret of the protected `release` environment and a copy offline, never in the repository nor in the feed's workflow, which holds no secret. Feed and archives over HTTPS only. `release.sh` checks each archive against the application's own key, and the designated requirement against `Configuration/DesignatedRequirement.txt`. Copies built from source, or isolated, never update themselves. Rotation of a lost key is in [operations](operations.md#rotating-the-update-key). |
| A16 | A page an agent opened or acted on counted as the agent's for two to three seconds only; a scripted click on another application's address opened it; downloads carried only WebKit's own quarantine mark (#241) | A page steered by a prompt injection waits a few seconds, then saves a `.command` or a `.pkg` to Downloads, or opens another application, unasked | **Fixed**: the tab is the agent's from its opening by the agent, the agent's first action on it, or its opening by a page of the agent's, until the user clicks the main button in the page or types text into it — no deadline, and kept between launches. Every download is decided where its destination is chosen, whether to ask fixed when it starts, and refused if its tab is closed before the answer; every downloaded file is marked as a web download by Polyvibe, with its name cleaned of bidirectional overrides. Another application's address is always asked (#289), naming the frame's site: one that reaches another computer (`smb:`, `vnc:`…) says so, and outside the agent's tabs the question only comes after a press of the user's — a scripted one is refused; a press allows one question, and a refused scheme is not asked again on that page (ADR 0023). `BrowserAgentEffectsTests` prove each case. **Residual**: in the user's tab, an address reaching another computer is asked even without a click, so a page can ask again after each refusal; a window a page of the agent's opened stays asked, but a click of the user's in the agent's own tab hands that tab back for good, until the agent acts on it again. |
| A17 | `git status` ran the `clean` or `process` command of a filter driver the repository defines in its own `.git/config` (or a file it includes, its `config.worktree`, or a submodule's), for every file whose stat data changed — directly, or through a filter the user installed globally that reads the repository's configuration (Git LFS's `lfs.extension.*`, the `alias.<name>` Git falls back on for a missing `git <name>`). A partial clone fetched a missing object through the `remote.*.uploadpack` or `core.sshCommand` it names, from a `status` detecting a rename or a `diff` between two commits | Opening a folder brought as an archive ran its command, with no action of the user | **Fixed** (#243): before each `status`, and again before the next — nothing is remembered — `git config`, which runs nothing, lists what the `local` and `worktree` scopes define (includes followed); through `GIT_CONFIG_*`, their drivers get empty commands and `required=false` (the empty name `filter=` gives included), their aliases and Git LFS extensions are emptied, and the hooks they declare by name (`hook.<name>.command`, which `core.hooksPath` does not reach) are disabled. The user's own global and system filters are kept, and so is a local definition identical to them. `--ignore-submodules=dirty` keeps Git out of submodules. When the list cannot be read, `status` is not run. Every command gets `GIT_NO_LAZY_FETCH=1`: a missing object is an error, never a fetch. `HostileRepositoryTests` proves each case. |
| A13 | A new session's ticket addresses are loaded in its web view, where the user is signed in, to read their titles (#89) | A crafted address loading a page on the user's behalf; another page's title passed off as the ticket's | **Decided in ADR 0031**: only an address an enabled resolver's pattern recognises is loaded, the way a click would load it; nothing is ever handed to a shell or a command. A title is read only once the page's own address is recognised again by the same resolver as the same ticket, with a 2xx answer: a sign-in page or a redirection to another ticket gives none. No token is stored: the session is the web view's. `TicketPageReadingTests` prove the redirections, and `TicketTitlesTests` that nothing is read when the feature is off. |
| A15 | An agent — misled by a page it read, or a script in its terminal — could read any site the user is signed in to in the web view, load it out of sight, learn its private addresses and titles without reading it, and carry it elsewhere by navigating; a script could add an "Always Allow" with `defaults write` (#239) | A private ticket, repository or mailbox read and sent to another site without the user ever being asked | **Fixed for the web view's tools and channel, ADR 0023**: reading a site away from this Mac is asked once per site and session, a refusal holds for the session — both shown in the web view's trace, where the user takes one back (#288) — a capture asks for its frames' sites too; no title, and addresses cut to their site, until a site may be read, whatever tool answers; a tab the agent drives comes to the front before it loads a site away from this Mac, redirections included, and the row of a session that is not on screen says so (#288); the sites always allowed are an item of the login keychain that the application makes and reads only when it trusts the application alone, the former list in the user defaults erased. Every descendant of the agent is still accepted on the channel, by choice. **Not a boundary against the user's own shell**, which an agent has: see the residual risks. `BrowserPolicyTests`, `BrowserWorkspaceToolsTests` (questions, refusals, frames, redirections, nothing leaked) and `BrowserGrantStoreTests` / `KeychainBrowserGrantVaultTests` (a site written with `defaults write`, or an item made first by `security add-generic-password -A`, allows nothing) prove it. |
| A18 | « Open in Browser » (the tab's menu, the address bar, the failure page, Web › Open Page in Browser) handed the tab's address to macOS as it was (#245) | An agent opens `file:///…/x.command` with `tab_open` — or `index.html`, a symbolic link or a Finder alias to a script, which a cloned repository can carry — and the user clicks « Open in Browser »: Terminal runs it | **Fixed**: those buttons go through `LinkRouting.externalRoute(for:)`, like every other link — a page to the browser, a mail address to Mail, nothing else — and are greyed otherwise. A `file:` page is judged by what it is: links and aliases are followed, and the file they lead to must be HTML, SVG, PDF or a web archive, never a folder or a package. A page is then opened by `ExternalOpening` **with the default browser, named explicitly**, never with whatever application macOS has for the file. `Scripts/check-external-opens.sh`, run by `ci.sh`, wants every other way out of the application — an `open(` in a file that uses `NSWorkspace`, `openApplication`, `openURL(`, `LSOpen…`, `/usr/bin/open` — to say why it is safe in a `// Opens outside:` comment, or to be listed as `// Unsafe open, to fix in #…:`. It is a heuristic on the text, not a proof: code written to hide an open gets past it. `LinkRoutingTests` (links, aliases, folders, packages, `vnc:`/`smb:`/`afp:`, upper-case schemes) and `AppModelLinkTests` prove nothing that would run is handed over. |
| A19 | The CI workflow used actions by movable tag (`actions/checkout@v4`, `actions/upload-artifact@v4`) (#245) | A tag moved by whoever controls the action runs other code in the job. The runner is hosted by GitHub and ephemeral, and the release runs in its own protected environment, so the job holds no signing secret | **Fixed**: every `uses:` of every workflow is pinned to a commit, its tag in a comment; Dependabot (`.github/dependabot.yml`) proposes the updates. |
| A20 | The iPhone companion reads the Mac's files beside a `file:` page a tab shows (#467), the Mac's own pages (`localhost`, its network) through the Mac, and creates folders on the Mac (#473) | Any device of the user's iCloud account is admitted (no pairing is confirmed on the Mac yet, #455): it could read `~/Library` beside a page opened there — browsers' profiles and cookies, iCloud Drive — or a key through a hard link in the page's folder, create a folder in `~/Library/LaunchAgents` or `~/.config`, or ask for a reply too large for the link to the companion's agent, which then quit and cut every phone | **Fixed** (v1.1.1): a file is read only in the folder of a page a tab shows, never at the top of the disk, in a temporary folder, in the home folder or right under it, nor anywhere in `~/Library`; never a hidden file or folder, a link out of the folder, nor a file with another hard link — checked on the opened file (`F_GETPATH`, `fstat`). A file or a page is sent up to 12 MB, read no further, `413` beyond, and a message of the phone carries 12 MB of files at most: in base64, with JSON escaping each `/`, that is what a frame holds at worst, wrapped for the link too; a frame longer than the link takes is dropped rather than written. A folder is created by its name alone, never in a hidden folder or in `~/Library`, links resolved; creating and listing run off the main actor. `CompanionWebMirrorTests` and `CompanionRemoteFolderTests` prove each case. |
| A21 | An aside (#677) runs the session's agent outside its terminal, where no one answers what it asks | An agent misled by what it reads changing the project, or acting with the user's permanent permissions | **Held by the CLI, ADR 0051**: Claude Code has no shell, loads no user setting, hook or tool server, writes in the aside's folder alone and is refused the rest; Codex writes there alone, without the network. `vibe-sessions` is never given. In the web view it is asked the agent's questions under its own name, and loses its access the moment it ends or is erased. **Accepted**: a grant the user gave a site holds for the aside too, and Codex can read, not write, outside the project. `AsideCommandTests`, `BrowserAsideTests` and `AsidePromptTests` prove the command lines, the attribution and the revocation. |
| A22 | The iPhone companion writes files of its choosing to the Mac's disk ahead of the message that names them (#698) | A phone naming a path out of the companion's folder, filling the disk with large or countless small files, opening connection after connection to multiply its allowance, or leaving files nobody claims; a message naming another phone's file | **Held** (ADR 0040, amendment #698): a transfer is written in a folder the Mac names, under `Companion/Incoming`; the phone's identifier is only a key, its file name is reduced to one name of that folder — no `/`, `.`, `..`, hidden file, control or invisible formatting character, nor more than 255 bytes. Whole and partial files counted together, each transfer as at least a 4 KB block: 500 MB and 32 transfers per phone, counted by its iroh endpoint across its connections; 1 GB for every phone together; and never less than 2 GB left free on the disk. A chunk out of order or of the wrong size ends its transfer, and a phone more than twice its window ahead of its acknowledgements has its chunks refused. Files are deleted when the phone cancels, leaves or says hello again, when the companion's agent goes, after 10 minutes without a word of their connection (swept every minute), when their message is not sent, and at launch. A message only claims its own connection's transfers, whole, and is refused otherwise. `RemoteTransferTests` and `CompanionTransferTests` prove each case. |

## Residual risks

- **What Git reads that the application never asks for.** The network (`core.sshCommand`,
  `remote.*.uploadpack`, credential helpers) is never reached: nothing is fetched, pushed or
  cloned, and a partial clone's missing object is not fetched either (A17). Editors, pagers (no
  terminal, `GIT_PAGER=cat`) and signatures (no format used shows one) belong to commands the
  application does not run. A driver the user configured globally still runs: it is theirs, and
  what it could read from the repository — aliases, Git LFS extensions — is emptied (A17). A
  global filter that reads other repository settings of its own would still reach them.
- **What a same-user process can do.** Read the store, the terminals and argv; connect to nothing
  it cannot already reach. The application does not defend against its own user.
- **Agents' own permissions.** What Claude Code or Codex are allowed to do inside a session is their
  configuration, not the application's.
- **Full Disk Access reaches everything a session runs** (#245). The terminal host answers to macOS
  for the processes it starts (ADR 0010), so the agents and whatever they start — a repository's
  scripts, a dependency's install script — read what the access opens: Mail, Messages, the rest of
  `~/Library`. Settings › Privacy and the Full Disk Access step say so. Not done: a host without
  the access, for the sessions that do not need it.
- **What an agent reads in the web view, once allowed.** Since #239, reading a site away from this
  Mac is asked once per site and session, and titles are withheld until then. Once the user allows
  a site, the session's agent — or a script in its terminal, which speaks for it — can read it for
  the rest of the session and, misled by a page, carry what it read to another site by navigating
  there. The question says so; outgoing navigations are not filtered (ADR 0023).
- **The web view against the user's own shell.** The questions of #239 guard the web view's tools
  and channel. A program running with the user's shell — which an agent with a terminal is — can
  read the web view's cookies, which WebKit keeps readable by the user's processes in
  `~/Library/WebKit/<bundle id>/WebsiteDataStore/<store>/Cookies/Cookies.binarycookies`, and send
  them itself; read the tabs' addresses and titles in `Browser/<session>.json`; and delete the
  keychain item of the sites always allowed to make one that names the application alone, which the
  keychain cannot tell from the application's own (ADR 0023). The data protection keychain would
  need an entitlement, and so a provisioning profile, this application does not have.
- **The microphone is the terminals' too** (#315). Once the user has given Polyvibe the
  microphone for a page of the web view, a process of a session's terminal — an agent, a script it
  runs — can record without a question, since macOS holds the application responsible for it, as
  with any terminal application. A page the agent drives gets it only once the user allowed it
  (ADR 0023); macOS's indicator shows whenever it is on.
- **The history of side terminals is on disk** (#43, ADR 0030). What a side terminal showed —
  possibly a token a command printed — is written to `Terminals/<session>/*.scrollback`, `0600` in
  `0700` folders excluded from backups, bounded to 4 MiB per terminal, never read by the
  diagnostics beyond its total size, and erased when the setting is turned off. A process of your
  user can read it, as it can read the terminal itself. The agent's terminal is never written.
- **The web view's trace and tabs.** `Browser/*.json` are `0600` in a `0700` folder; a process of
  the same user can read or rewrite them. A typed value is kept cut short, and never for a password,
  card or one-time-code field.

## Dictation in the iPhone companion (#701)

The companion's composer has a microphone. The microphone is opened only between the user's tap and
the second tap, the conversation being left, the application going to the background, or the
microphone being taken away — a call, a headset disconnected, the audio reconfigured — and iOS asks
for it the first time (`NSMicrophoneUsageDescription`). It records from the phone's microphone or a
Bluetooth headset's. The audio session's previous category is restored once it closes.
`NSSpeechRecognitionUsageDescription` is declared too, in case iOS asks for speech recognition
before `DictationTranscriber` runs; the application itself only asks for the microphone. What it hears
goes to iOS's own speech recognition, `SpeechAnalyzer` with `DictationTranscriber`, which runs on the
phone: the application records nothing to disk and sends no audio, to the Mac or anywhere else. The
language's model is installed by iOS (`AssetInventory`), not by the application, and cancelling the
dictation cancels its download; the locales the application reserved for earlier dictations are
released. Only the text recognized reaches the draft, where the user reads it and sends it, or not,
with the send button: a dictation never sends anything by itself.

## Conversation handover snapshots (#539)

Choosing **New conversation with history** copies the session's available native Claude Code and
Codex JSONL logs (including endpoint harnesses and Claude and Codex sub-agents) to
`Handovers/<session UUID>/<snapshot UUID>` beside the session store. Each export creates an
owner-only directory and 0600 copies and index; raw tool output and messages may contain secrets.
The UI discloses local retention and sensitive content before confirmation. No upload is added;
the chosen target agent receives a short prompt containing the index path and may read the copies
through its normal tools and permissions. A target unable to read outside its sandbox must ask
for access through its own usual permission flow.

Sources are discovered through the existing transcript locator. Invalid path-like resume IDs
are rejected; non-regular source files, including symlinks, refuse the copy: each is opened with
`O_NOFOLLOW` and checked with `fstat` before it is cloned from that descriptor (`fclonefileat`),
or, where the volume cannot clone, streamed in 64 KiB chunks bounded to its size at open. The
source is never changed or linked. The copy is made only after the old agent has stopped, into a
folder reserved under `Handovers/` and checked to be the exporter's own. Failure removes the
incomplete snapshot; a switch that fails after the copy removes the whole snapshot, which no agent
will read. The index labels unavailable conversations, and the prompt labels the logs as history,
instructs progressive reading and warns about incomplete trailing records. Copied logs are not
executed by the app.

Snapshots persist independently of CLI logs and later switches. They are not diagnostics, are not
synced to the companion, and are not placed in repositories. Removing
`Handovers/<session UUID>` removes that session's copies; no automatic retention period is imposed.

## Account quotas and exchange rates (#599)

The quota of each account is asked to its own CLI (see the inventory above): with the account's
own sign-in, the CLI reaching its provider as it does for a turn. The application reads no token,
no keychain item and no cookie; the OAuth endpoints a CLI uses for its quota and the browser's
cookies were rejected for that reason. Each answer is decoded into types that declare only
shares, windows, dates, a plan and the names of groups and models — the text of an answer, an
account identifier, credits and the arguments the CLI echoes are never decoded. One exception:
when Claude Code's report leaves its limits out — a subscription whose session is spent — the
lines of its text that name a window (`Current session: 100% used · resets …`) are matched by a
bounded pattern; the rest of the text, which describes the sessions, is skipped. What is read is
kept in memory only, never written to disk, and nothing is asked while usage tracking is off. An
account is asked at most once in 30 s: when the Quotas popover or a session's Usage popover
opens, every minute while one stays open, and every ten minutes in the background while the
application is in front, only for the accounts used in the last day.

Costs in another currency than the dollar are converted at the European Central Bank's reference
rates, `https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml`, fetched like the model
prices: a plain `GET` of a public file, ephemeral session, no cookie, no cache, `User-Agent:
VibeManager`, `Accept-Language: en`, at most 256 KiB, at most once a day and only while tracking
is on and another currency is chosen. The XML is parsed without resolving external entities; a
document without the day, without the dollar or with fewer than ten currencies is refused and the
last good rates stay. They are kept in `Prices/exchange-rates.json`, beside the prices, with a copy
shipped with the application.


### Large pasted initial prompts (#671)

Initial-prompt insertions of at least 1,000 UTF-16 units are saved as exact UTF-8 text in a unique
`VibeManagerDrops/<UUID>/prompt.txt` staging folder (directory mode 0700, file mode 0600). They use
the existing draft attachment ownership and durable session-drop copy path. Failed writes remove
the staging folder and do not insert the text. The text is not logged. Like other session drops,
the agent can read it; the attachment is deleted under the existing draft/session lifecycle rules.

For an existing conversation, the same threshold routes normal message insertions directly to
`SessionDropStore.save` in the session's durable folder. The composer waits for saving before
allowing Send, and forwards failures to AppKit. Shell commands and structured-question answers
are not converted to files.

Bulk insertions also count the existing text minus the replaced selection. When their combined
size reaches 1,000 UTF-16 units, the inserted text becomes an attachment and the existing field
stays unchanged. Single-character typing and deletion remain ordinary edits.

## Windows and Linux: data, access and secrets (#488)

What the Mac keeps owner only, and in its keychain, the other two keep as follows (ADR 0047). No
process is started for it, no secret reaches a file, an argument, an environment variable or a log.

- **Secrets.** The endpoints' secrets and the sites always allowed in the web view go to Windows'
  Credential Manager — generic credentials, encrypted by Windows with the user's logon, kept on
  this computer (`CRED_PERSIST_LOCAL_MACHINE`, never roaming) — and on Linux to the Secret Service
  through libsecret, in the default collection, the login keyring the session unlocks. A value is
  passed to the system in memory and read back from it; the copy made to hand a credential to
  `CredWriteW` is wiped after the call, and libsecret's answer is freed with
  `secret_password_free`, which wipes it. A failure is reported with its code alone (Win32 error,
  `GError` code), never its message. Where no Secret Service answers — a session without D-Bus, a
  desktop without a keyring — the stores keep the secrets in memory until the application quits
  and say so to the user (`SecretKeeping.thisSessionOnly`), rather than write them anywhere. The
  CI proves on Linux, against GNOME Keyring, that a secret written by one process is read by
  another after the daemon was stopped, and that neither the keyring on disk nor the data folder
  holds it in clear; on Windows, that another process reads it and the data folder never holds it,
  in UTF-8 or UTF-16.
- **Access.** Linux keeps the Mac's `0700` and `0600`. On Windows, where there are no modes,
  `DataDirectoryPermissions` gives the application's folders, and the files directly in them, a
  protected access list with one entry, the current user's full control, inherited by what is
  created inside later: neither the parent's entries for the system and the administrators, nor any
  other account's, remain. It is applied at launch, as the Mac tightens its folders. A symbolic link
  or a junction is never followed. Replacing a store keeps the destination's list (`ReplaceFileW`).
  A file or folder created inside a repaired folder inherits its one entry; it reads as owner only
  without being repaired again, so that the launch's repair counts only what it had to change.

| # | Finding | Risk | Decision |
|---|---|---|---|
| W1 | Neither Windows' Credential Manager nor the Secret Service has the Mac's access list naming this application alone (#488) | A program of the user's reads the endpoints' secrets, or adds a site to those always allowed in the web view, without the user being asked | **Accepted, as on the Mac against the user's own shell**: such a program already reads the web view's cookies and the data folder (Residual risks). The Mac's check of the item's access list has no counterpart, so the item found is read as it is. |
| W2 | On Windows, a folder the application creates before the launch's repair inherits `%LOCALAPPDATA%`'s list, and a store sets no mode of its own on a file (#488) | The system and the administrators can read a store written before the first repair — not other users, whom `%LOCALAPPDATA%` already refuses | **Accepted**: the data folder is repaired at each launch before anything is read from it, and what is created later inherits its list. |
| W3 | With no Secret Service on Linux, a secret is lost when the application quits (#488) | The user enters the secret again at each launch | **Decided**: said where secrets are entered; a file in clear would be readable by every program of the user's and by any backup. |
| W4 | A value longer than a credential is kept in parts on Windows: a write that fails half way, or a read during a write, could join parts of two values (independent review of #488) | A secret, or the list of sites always allowed, read back corrupt or silently different | **Fixed**: the first part carries the value's length and CRC-32; a value that does not match them is refused as unreadable rather than returned. |
| W5 | On Windows, a folder a store creates during a session — on the first launch, everything — keeps the list it inherits until the next launch's repair (independent review of #488) | Under `%LOCALAPPDATA%`, the system and the administrators only, as W2; a data folder elsewhere would inherit wider lists until then, but the application has none elsewhere | **Accepted for now**: the data folder is always under `%LOCALAPPDATA%`. If the port lets the user move it, the stores must restrict each folder they create (`WindowsOwnerOnlyAccess`). |
| W6 | On Linux, whether a Secret Service answers is asked with a synchronous D-Bus call the first time a secret store is made (independent review of #488) | A bus whose service activation hangs holds the calling thread up to D-Bus's timeout, about 25 s; the main thread, at launch, would freeze the interface | **Left to the composition of the port (#490 and the interface tickets)**: make the stores off the main thread. |

Not verified by the CI, and left to a real machine: a secret read back after the computer
restarts, on Windows and on Linux, and KWallet's Secret Service (KDE Frameworks 5.97 and later),
which the CI does not run.

## Windows signatures (#514)

The release job will hold one more secret, `SIGNPATH_API_TOKEN`, in the `release` environment beside
the Mac's: it may ask for a signature, never approve one, which a person does on SignPath. No private
key is on a runner: SignPath signs what it takes from GitHub's artifacts. Only the `sign-windows`
action and SignPath's own, pinned to a commit, receive the token; pull requests run the same steps
without it. [Code signing](code-signing.md) has the order of the steps.

## What the Windows installer downloads and runs (#514)

`installer.iss` starts three programs that are not Polyvibe's, as the user and never elevated:
Microsoft's installers of the Windows App Runtime and of WebView2, only when the component is missing,
and Windows' own PowerShell, which reads a signature.

| # | Point | Decision |
|---|---|---|
| I1 | A file replaced on its way or at its source | HTTPS, then the runtime's SHA-256, written in the installer, or for WebView2 a signature Windows finds valid whose subject is Microsoft Corporation. A file that fails, or cannot be read, is deleted and never run. |
| I2 | WebView2's check accepts any program Microsoft signed, not this one alone | **Accepted**: the address is Microsoft's, over HTTPS, and its file changes with its versions, so no hash can name it. |
| I3 | The file could be changed between its check and its run | **Accepted**: it is in a folder of the user's own, made for this installation; what could write there already runs as the user. |
| I4 | A Microsoft installer that never ends holds ours: Inno Setup's `Exec` has no time limit | **Accepted**, as before #514. No file of Polyvibe has been touched by then. |
