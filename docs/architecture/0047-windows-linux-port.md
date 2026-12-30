# Windows and Linux port

Status: accepted, being carried out in #481.

## Decision

Vibe Manager runs on Windows and on Linux from the same Swift code base. SwiftUI exists on neither,
so the views are rewritten; everything below them is shared.

- **Toolchain:** Swift 6.4.2 on both. Swift 6.2 cannot build swift-crypto against Visual Studio 18
  on the Windows runner (`STL1000`). `swift build --build-system native` on both: the new build
  system fails to `Touch` resource bundles on Windows, and one build system for both keeps their
  failures comparable.
- **Platforms:** Windows 10 1809 at least, the first with ConPTY; x64 first. Linux: Ubuntu 24.04 at
  least (GTK 4.14, WebKitGTK 6.0), x86_64 first, GNOME and KDE, Wayland and X11. Neither Flatpak
  nor Snap: their sandbox gets in the way of the shells, git and agents run in projects.
- **Manifest:** outside macOS, `Package.swift` declares only the modules already ported, and no
  external dependency unless a ported module needs it. The Mac's manifest does not change.
- **Interface:** SwiftCrossUI, with its WinUI backend on Windows and its GTK 4 backend on Linux,
  subject to the go/no-go of #491. If it fails: WinUI 3 driven directly from Swift on Windows,
  adwaita-swift or GTK directly on Linux. Either way the shared core stays.
- **Rejected:** .NET, which would share nothing with the Mac and double every change to the core.

## Consequences

The Mac's behaviour does not change. Code for both other platforms sits behind
`#if !canImport(Darwin)`, code for one of them behind `#if os(Windows)` or `#if os(Linux)`, or it
implements an existing port of `VibeApplication`. `.github/workflows/windows.yml` and
`.github/workflows/linux.yml` report each module, and a module becomes required with the ticket
that ports it. Later tickets of #481 record their own choices here, including any test skipped on
one platform and why.

## Localization (#483)

Foundation has no `LocalizedStringResource`, no `String.LocalizationValue` and no
`String(localized:)` outside Apple's platforms, and no string catalogs either. The code keeps
writing them as on the Mac.

- **The API:** `VibeLocalizationCompat`, declared outside macOS only, provides the same types and
  initialisers behind `#if !canImport(Darwin)`. Each module's `Localization.swift` re-exports it
  (`@_exported import`) for its files and its clients, and names its own catalog with `.module`,
  which is `.target("<module>")` there. A text keeps its arguments apart, and its key is built as
  Foundation builds it: `%@`, `%lld`, `%llu`, `%d`, `%lf`…, and `%%` for a `%` once it has any
  argument.
- **The catalogs:** `Scripts/compile-xcstrings.py` compiles each `Localizable.xcstrings` into one
  JSON file per language, `<Target>.<language>.json`, a key mapped to its text or to its plural
  variants. They are read on first use from the executable's resources folder, which is the
  executable's own folder outside any bundle: the build's bin path for the tests, the installed
  application's folder later (#513).
- **What it reads:** the language of the system — `GetUserPreferredUILanguages` on Windows;
  `LANGUAGE`, then `LC_ALL`, `LC_MESSAGES`, `LANG` on Linux — matched to the languages compiled,
  English otherwise, chosen once at launch as on the Mac. A key absent from that language reads in
  English, then as its default value or key. A plural variant is chosen by the first integer
  argument, with the CLDR rules of the 17 languages; numbers are grouped in the locale.
- **Tests:** a test target is declared outside macOS only once it builds there, since `swift test`
  builds every one declared. The CI builds `VibeManagerKitPackageTests` alone, compiles the
  catalogs next to it, and runs `VibeLocalizationCompatTests`, on Linux once with
  `LANG=fr_FR.UTF-8` and once with `LANG=en_US.UTF-8`.

## Processes (#485)

`VibeProcess` keeps its API on all three platforms; only the launch and what the kernel is asked
differ.

- **Linux:** the Mac's code, `posix_spawn` and process groups, with `Glibc`. Two flags have no
  equivalent there: `POSIX_SPAWN_CLOEXEC_DEFAULT` is replaced by
  `posix_spawn_file_actions_addclosefrom_np(3)`, and `F_SETNOSIGPIPE` by ignoring `SIGPIPE` in the
  whole application, once, the first time it writes to a child; every child gets the default back
  (`POSIX_SPAWN_SETSIGDEF`). The terminal's `forkpty` (#502) must reset it too. `PR_SET_PDEATHSIG`
  is not used: the Mac does not stop its children when the application crashes either, only at
  `atexit`. Parents and start times come from `/proc/<pid>/stat`, CPU time from its `utime` and
  `stime`, memory from `Private_Clean` and `Private_Dirty` of `/proc/self/smaps_rollup`.
- **Threads:** outside Apple's platforms, libdispatch keeps a global queue to about one thread per
  core and adds one only slowly when they block. A command blocks three — its wait, its reader, its
  writer — which held one another up for seconds in CI. On Linux and Windows each blocking piece of
  work gets a `Thread` of its own; the Mac keeps its global queues.
- **Windows:** `CreateProcessW` rather than `Foundation.Process`, which can neither keep a child from
  running before it is in a job nor restrict the handles it inherits. A child is created suspended,
  put in a Job Object of its own with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, registered with
  `ChildProcessGroupGuard`, then resumed. The job stands for the process group: stopping a command is
  `TerminateJobObject`, at once, without the grace period, since Windows has no `SIGTERM` for a
  process without a window; the guard holds the only handle to each job, so closing it — when the
  command is reaped, at `atexit`, or when the application crashes — kills whatever is left in it.
  A streaming child's leftovers go when it is reaped, where the Mac leaves them to their group, and
  no process may break away from its job: a daemon a command starts does not outlive it. A stopped
  child reports `.exited(1)`, never `.signalled`. The process handle stays open until the child is
  unregistered, so that its number cannot go to another child whose job would then be closed.
  Inherited handles are restricted to the three given (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`), the
  child gets no window (`CREATE_NO_WINDOW`), and the arguments are quoted the way the C runtime
  reads them back. Parents come from a Toolhelp snapshot, start and CPU times from
  `GetProcessTimes`, memory from `PrivateUsage`. `pid_t` is declared there as an `Int32`.
- **Tests:** `BoundedProcessTests` and `StreamingProcessTests` run on the Mac and Linux;
  `WindowsProcessTests` checks the same behaviour with `cmd`, `find`, `ping` and PowerShell, which
  stands for `sh` there; `SIGKILL` and inherited descriptors have no equivalent test on Windows.
  The CI runs `swift test --filter VibeProcessTests` on both, the Linux container with `--init`:
  without an init that reaps them, the killed grandchildren stay zombies, which `kill(-group, 0)`
  still counts.

## VibeApplication (#484)

What `VibeApplication` asked of Apple's frameworks, it asks elsewhere outside the Mac; its logic
stays shared.

- **Hashes:** swift-crypto's `Crypto` (5.1.2, pinned exactly) where `CryptoKit` is missing: the
  same API, the same SHA-256 and HMAC. The manifest declares it outside macOS only, and its pins sit
  in `Package.resolved` beside the Mac's. The Mac keeps a pin it does not need only while the file's
  `originHash`, the SHA-256 of `Package.swift`, matches; otherwise it resolves again and drops it.
  A change to `Package.swift` therefore updates that hash and keeps the pins of Windows and Linux,
  whose CI resolves with `--force-resolved-versions` and fails without them.
  `VibeApplicationPortableTests` holds a session's pseudonym, a path's hashed component and the
  hooks' fingerprint to literal values, and runs on the three platforms.
- **File types:** neither Windows nor Linux has UniformTypeIdentifiers. `FileTypeTable` writes down
  what the Mac's types answer for the extensions and media types the application meets: the kind a
  conversation shows, a page, a document, something that launches. An extension it does not list is
  data, as on the Mac. It also refuses what only Windows or Linux would run (`.bat`, `.ps1`, `.lnk`,
  `.hta`, `.scr`, `.reg`, `.desktop`, `.AppImage`, `.deb`…). Windows runs by extension and has more
  of them than any list, so there a file is previewed only when the table lists it as harmless, and
  never when its name ends in a dot or a space, which Windows drops (`run.exe.` opens `run.exe`).
  Linux runs by permission: an executable file is refused whatever its name. It is compiled on
  the Mac too, where the same test holds each row to what `LinkRouting`, `AttachmentOpening` and
  `MessageAttachment` answer through UTType.
- **Processes:** `SystemProcessLivenessProbe` reads `/proc` on Linux where the Mac asks `sysctl`:
  a start time is the boot time (`btime`) plus the clock ticks of `/proc/<pid>/stat`, the image
  `/proc/<pid>/exe`, a shell's job groups those of its session. On Windows, `OpenProcess` with
  `GetExitCodeProcess`, `GetProcessTimes` and `QueryFullProcessImageNameW`; Windows has neither
  signals nor process groups, so a group is stopped through the process that leads it, and has no
  job groups. Two answers are less firm than the Mac's, and both err on the side that leaves a
  process alone or asks before resuming: on Linux `btime` moves when the clock is stepped, so a
  start time recorded before a step of more than a second reads as another process's; on Windows,
  Fast Startup hibernates rather than restarts, so the boot time may not change across a shutdown.
  `ProcessArguments` reads `/proc/<pid>/cmdline` on Linux; on Windows only the process's
  own, from `GetCommandLineW`: another's lives in that process's memory, which the Mac's callers
  (the terminal's inspector, coordination) will need read when they are ported. On Linux the files
  that may reach 4096 bytes (`/proc/<pid>/cmdline`, `/proc/<pid>/environ`, `/proc/stat`,
  `/proc/cpuinfo`) are read by `ProcFile`, or by `ProcFileSystem` in `VibeProcess`, never by
  Foundation: from Swift 6.4.0 to 6.4.3 it gives a wrong length for them and reads past its own
  memory, which can stop the application (#850).
- **Opening outside:** on Windows and Linux `ExternalOpening.open` hands the plan it already allowed
  to an `ExternalOpener` port, installed by the application as it starts, which opens a page in the
  default browser named explicitly, as the Mac does: `ShellExecuteW` on
  Windows, `xdg-open` on Linux through `BoundedProcess`, one argument, never a shell. Neither
  implementation is here: the Linux one needs `VibeProcess` (#485), which `VibeApplication` does not
  depend on, and both are installed by the composition outside the Mac, which comes with the
  interface. Until one is installed, nothing opens.
- **Without effect:** signposts run their body and record nothing; a chosen file needs no
  security scope.
- **What swift-corelibs-foundation lacks:** durations through `Duration.UnitsFormatStyle` where the
  Mac has `DateComponentsFormatter` (same units, translated by ICU; the wording may differ slightly,
  « 7 h et 20 min » for « 7 h 20 min »), lists through `.list(type: .and)` for `ListFormatter`,
  `XMLParser` from `FoundationXML` (no longer used since #513), `abbreviatingWithTildeInPath` written for `NSString`, a JSON
  boolean told by its `char` type rather than `CFBooleanGetTypeID`, and a byte search in Swift where
  Windows has no `memmem`.
- **Windows' compiler:** the runner's Visual Studio 18 STL asks for Clang 22, and Swift 6.4.2 has
  Clang 21: BoringSSL's C++ in swift-crypto stops on `STL1000`. The CI builds with
  `-Xcc -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH`, which the STL offers for this; a build on a
  Windows machine needs the same flag until a Swift with Clang 22.

## VibeGit (#486)

Only the observer of the file system was Apple's; Git itself runs as on the Mac, through
`BoundedProcess`, an array of arguments and never a shell.

- **Watching:** `FileChangeObservers.native` gives FSEvents on the Mac, `WindowsFileChangeObserver`
  on Windows and `InotifyFileChangeObserver` on Linux, which the composition outside the Mac will
  install (#491 onwards). Both read their events on a `Thread` of their own and gather them in
  `FileChangeBatch`, which says them as FSEvents does: within the same 0.3 s, the first event after
  a quiet spell at once (`NoDefer`), moved roots, then a rescan, then the paths. Nothing is
  excluded, as with FSEvents, and links are not followed below the folders asked for.
- **Windows:** one `ReadDirectoryChangesW` per folder asked for, recursive, overlapped, a thread
  waiting on up to 63 of them and on the event that stops it. A full buffer
  (`ERROR_NOTIFY_ENUM_DIR`, or nothing returned) is a rescan. Paths are reported with backslashes.
  A folder renamed while watched is found gone at the next look, every 2 s: its handle follows
  it and says nothing. Its parents cannot be renamed while it is open, as Windows rules.
- **Linux:** inotify is not recursive: a watch per folder, added on `IN_CREATE` or `IN_MOVED_TO` of
  a folder, with what that folder already holds reported as changed, and dropped with it.
  `IN_Q_OVERFLOW` is a rescan, and the watches are brought back in line with the folders. When the
  user's watches run out (`ENOSPC`, `max_user_watches`) or inotify cannot be opened (`EMFILE`), the
  observer compares the trees every 2 s instead (`DirectorySnapshot`) and records
  `watch.pollingFallback` in the diagnostic log. The tests reach that limit through a limit given to
  the observer, not by changing the runner's kernel settings.
- **Roots:** FSEvents' `RootChanged` is said when a folder asked for is moved or deleted. Windows and
  Linux then look for it every 2 s and say it again when it is back; whether FSEvents does is not
  tested on the Mac.
- **Git:** the Mac keeps its three candidates and its check of the Command Line Tools. Linux and
  Windows look for `git` (`git.exe`) in the absolute folders of the `PATH`, then
  `/usr/bin` and `/usr/local/bin`, or `C:\Program Files\Git\cmd`; a relative folder of the `PATH`
  is skipped, so that no `git` planted in a repository runs. Windows keeps the variables Git for
  Windows needs (`SystemRoot`, `USERPROFILE`, `APPDATA`, `TEMP`…) without regard to their case.
  A launch that fails is told in the system's words (`FormatMessageW`). “Git is not installed on
  this Mac.” reads “…on this computer.” there.
- **Paths:** the absolute paths Git prints (`rev-parse`) are read with backslashes on Windows, and
  `CanonicalPath` there makes a path absolute, with backslashes and long names: Git writes
  `C:/Users/runneradmin`, the temporary folder `C:\Users\RUNNER~1`. A folder Git may not enter is
  found by opening it, Windows having no execute permission. The paths of `git status` stay
  relative to the repository, with Git's slashes, as on the Mac.
- **Tests:** `VibeGitTests` runs on the three platforms, the Linux container with `--init`. On
  Windows a name with a quote, a tab or a new line cannot exist, and the test of a folder closed
  by its permissions is skipped there and when the tests run as root, as in the Linux container.
  The sandbox writes its paths with forward slashes on Windows, so that the hostile repositories'
  hooks and filters are reached by the shell Git for Windows runs them with.

## Agents (#487)

`VibeAgents` finds, probes and reads Claude Code and Codex on all three platforms; the Mac's
behaviour does not change.

- **Paths:** `AgentPath` says what an absolute path is where the application runs: `/…` on the
  Mac and Linux; on Windows a drive's root (`C:\`, `C:/`) or a share (`\\server\share`), never
  `C:folder` or `\folder`. Every check that used to be `hasPrefix("/")` — a transcript's `cwd`, a
  file a tool wrote, `CLAUDE_CONFIG_DIR` and `CODEX_HOME`, a working directory — goes through it,
  so a Windows transcript is read on Windows. The home is `HOME` on the Mac and Linux, and
  `USERPROFILE` on Windows, which node's `os.homedir()` reads; `~\` is expanded there as `~/`.
- **Finding the CLI:** on Windows, `PATH` (written `Path`) is split on `;`, a variable's name is
  read without regard to case, and a binary is looked for under each extension of `PATHEXT` this
  application can start (`.com`, `.exe`, `.bat`, `.cmd`), in `PATHEXT`'s order: npm's
  extensionless and PowerShell shims beside `claude.cmd` are never run. The candidate folders are
  npm's global folder `%APPDATA%\npm`, the native installer's `~\.local\bin`, nvm-windows'
  `%NVM_SYMLINK%`, node's folder, Scoop, Volta and WinGet; a folder naming a missing variable is
  skipped rather than read as relative. Windows has no login shell to ask: the registry has the
  user's environment. Linux takes the Mac's folders, Homebrew's prefix there, and
  the Mac's login shell; without `SHELL`, which a session started by a display manager may not
  set, the account's shell from the user database. As on the Mac, the CLI is looked for with
  `-l -c`, and the agent's environment taken with `-l -i`: an nvm loaded from `~/.bashrc` only,
  which a non-interactive bash leaves at its first line, is not found — no more than, on the Mac,
  one loaded from `~/.zshrc` only. Searching with `-i` would change the Mac; it is left to a ticket
  of its own.
- **Finding the CLI, as its installers leave it (#880):** the first beta missed Codex on a real PC.
  Windows gives a program its environment once: an application open before an installer ran, or
  opened by one, keeps the old `Path`. `AgentSearchEnvironment` joins the registry's to it (the
  machine's, then the user's, their `%VARIABLE%` replaced) at each detection and at each launch, so
  that `codex.cmd` also finds its node. It takes the installers' own variables there too
  (`PNPM_HOME`, `VOLTA_HOME`…), nothing else. After the candidate folders and the `Path`, which
  keep their priority, come the folders of `fallbackDirectories`:

  | Installer | What it leaves | Found through |
  |---|---|---|
  | npm | `%APPDATA%\npm\codex.cmd`, run by node | candidate folder |
  | OpenAI's `install.ps1` | `%LOCALAPPDATA%\Programs\OpenAI\Codex\bin\codex.exe`, a junction | fallback |
  | Anthropic's `install.ps1` | `~\.local\bin\claude.exe`, in no `Path` | candidate folder |
  | WinGet | a link in `WinGet\Links` | candidate folder |
  | WinGet, where links are refused | the package's folder in the `Path`; Codex is only `codex-x86_64-pc-windows-msvc.exe` there | `alternateBinaryNames`, `WinGet\Packages\…_*` |
  | Codex's desktop application (Store) | its own copy, `%LOCALAPPDATA%\OpenAI\Codex\bin\<build>\codex.exe`, in no `Path` | fallback, the newest first |
  | Bun, Scoop, Volta, pnpm, fnm, nvm-windows, Yarn, mise, Chocolatey | a shim in a folder of theirs | candidate folder or fallback |
  | WSL | a Linux program | not supported, and said |

  The desktop application's original, under `Program Files\WindowsApps`, is never looked for, and an
  execution alias of the Store is left aside: it may open a window instead of answering. An
  agent found ready is looked for again once its file is gone: the application may drop the folder of
  its previous build. Outside the
  Mac, a copy that fails lets the search go on to the next one, five at most, and a script that found
  no node is asked again with the login shell's `PATH`: Codex under nvm on Linux was found, then
  refused for want of a version. The version probe waits 10 s, then 30 s, on Windows.
- **An agent not found (#880):** the new session's form says why (the first copy that failed and what
  it answered, WSL, the desktop application alone) and offers to choose the program, kept in the
  preferences and never second-guessed. The agent's page of the settings lists the folders searched
  and copies a report, paths redacted. `app.jsonl` notes each file left aside and its error code;
  `RedactedPath` reads Windows' paths, which it used to hash whole. The Mac's windows are unchanged.
- **Batch files:** `CreateProcessW` runs a `.cmd` through `cmd.exe` with the C runtime's quoting,
  which `cmd.exe` does not read (CVE-2024-24576). `BoundedProcess` never hands it one: it starts
  the system's `cmd.exe` (`GetSystemDirectoryW`) with `/e:ON /v:OFF /d /c "…"`, the script quoted,
  each argument quoted unless it is plainly safe, `"` doubled, `%` followed by `%cd:~,%` so that
  nothing expands, which is what Rust's standard library writes since. A carriage return, a line
  feed or a nul cannot cross `cmd.exe`: such an argument fails the launch with
  `ERROR_INVALID_PARAMETER` rather than being cut. A line longer than the 8191 characters
  `cmd.exe` reads fails it with `ERROR_FILENAME_EXCED_RANGE`, and a script whose path is not
  absolute, which `cmd.exe` would look for in the child's folder, the project, with
  `ERROR_INVALID_PARAMETER`. The terminal's launch (#501) must go through
  `BatchFileCommandLine` too, and a long or multi-line prompt to a `.cmd` must be typed or piped,
  never passed as an argument.
- **Environment:** the agents' allow list adds what a Windows program needs to start — node fails
  without `SystemRoot`, npm looks for its folder in `APPDATA`, a batch file needs `ComSpec` and
  `PATHEXT`, and without `PSModulePath` each PowerShell an agent opened searched every module of
  GitHub's machine, 12 to 22 s instead of 0.2 (#497; started from PowerShell 7, the application
  hands on that one's modules, as a terminal does) — and on Linux the session's display and bus (`DISPLAY`, `WAYLAND_DISPLAY`,
  `XDG_RUNTIME_DIR`, `DBUS_SESSION_BUS_ADDRESS`). On Windows a key is matched without regard to
  case, so `Path` is kept and an override of `PATH` replaces it.
- **Following a file:** a transcript, a log of appended lines or agy's database is followed on
  the Mac by a `vnode` source on the file or its folder. On Linux the same `FileWatcher` uses
  inotify, every watcher sharing one instance (`InotifyHub`): Linux allows a user 128 instances by
  default, and VibeGit's tree observer (#486) needs one of its own. It is not VibeGit's
  `InotifyFileChangeObserver`: that one watches a whole tree, folder by folder, from a thread of its
  own, with a fallback when watches run out; this one wakes a reader for one inode and lets it read.
  They share only `inotify_init1` and `inotify_add_watch`; a module both could depend on would be
  VibeProcess, which holds processes and nothing else, so each module keeps its own. Linux gives a freed inode
  to the next file at once: a transcript removed, then written again with the same first bytes,
  reads as an append; one replaced while it exists is read again. On Windows no
  source is armed yet; appended lines are opened by their UTF-16 name, shared for deletion, and a
  file is known replaced by its index on the volume (`GetFileInformationByHandle`), `st_ino` being
  0 there. A conversation's reader (`TranscriptLineReader`) has no such index from Foundation, and
  knows a replaced file by its size and last bytes only: the readers look again every second, or from every half second for appended
  lines, as on the Mac when a source cannot be armed.
- **Without effect elsewhere:** the mock avatar, drawn with Core Graphics, exists on the Mac only
  until the avatars are ported (#510); agy's failure details, read from its SQLite database, read
  as unavailable outside the Mac, where Swift has no `SQLite3` module. A handover snapshot is a
  copy (no `fclonefileat`); on Windows, which has no `O_NOFOLLOW`, a link or anything but a file
  is refused before it is opened. The mock agent is `mock-agent.ps1`, run by Windows PowerShell,
  on Windows. agy's status command reads its JSON with the Mac's `/usr/bin/plutil`: outside the Mac,
  where there is none or swift-corelibs-foundation's, it logs no fields, so agy's activity and quota stay unknown there until it is rewritten. The diagnostics
  still say « on this Mac » everywhere: their words are for the window's tickets.
- **Transcripts:** Claude Code and Codex write the same JSON lines everywhere; only the paths
  inside differ. Claude Code names a project's folder by replacing every character but an ASCII
  letter or digit with `-` (`C:\Users\me\vibe project.é` → `C--Users-me-vibe-project--`); the
  application never builds that name, it looks for `<session>.jsonl` in every folder. The fixtures
  are stub-model recordings: the published `claude` 2.1.337 and `codex` 0.174.0, installed by npm
  on GitHub's `windows-latest` (Windows Server 2025) and `ubuntu-24.04` runners, not signed in, run against
  `Scripts/ci/stub-model-api.py`, a stub of their model APIs on 127.0.0.1, with no account and no
  secret. What the model answered is the stub's; the files, their folders and the lines the tools
  wrote around it are theirs. No authenticated session, and no real model, has been recorded:
  what a real model's turns add (reasoning, other tools) is checked by the Mac's fixtures only.
- **Tests:** `VibeAgentsTests` runs on the three platforms; on Windows less the tests listed, with
  their reasons, in `Scripts/ci/windows-skipped-agents-tests.txt`: most write Mac paths as data
  (`/Users/test/…`, no absolute path there), the others run `/bin/sh` (the hooks, #505), ask a
  login shell or wait for a file watcher. Outside the Mac, less the two tests that run a launch
  through `VibeTerminal`'s supervisor, back with #501; agy's SQLite and status-command tests, which
  need the Mac's `SQLite3` and `plutil`; and on Linux, then on Windows too (#490), seven Codex rollout
  tests that set a file's birth time, which neither lets a program set. `InstalledAgentDiscoveryTests` finds the
  `claude` and `codex` the CI installed — in nvm's node on Linux, from the environment a desktop's
  menu hands an application; by `npm install -g` on Windows, `%APPDATA%\npm` taken out of `Path` —
  and reads their version through their `.cmd`. `RealInstallationTests` does it after each real
  installer in turn (`Scripts/ci/agent-installations-windows.ps1`). `BatchFileCommandLineTests` sends hostile arguments
  through a shim npm itself wrote, to node.

## Endpoints gateway (#489)

`VibeEndpoints`, the local gateway between the agents and the model endpoints, runs on all three
platforms; its HTTP parser, its translations and its streaming are shared. The Mac's behaviour does
not change: it keeps `Network.framework`.

- **Listener:** `GatewayHTTPServer` takes its connections from a `GatewayListener` (start, stop)
  and reads and writes them through a `GatewayChannel` (receive, send, finish, cancel, and a
  failure signal that cancels the turn). The Mac's is `NetworkGatewayListener`, the code it had.
  Windows and Linux share `SocketGatewayListener`: Winsock and BSD sockets differ in a dozen calls
  only (`GatewaySocket`), so the ticket's `WinsockGatewayListener` and `PosixGatewayListener` are one
  type rather than two copies.
- **Loopback only:** the socket is bound to `127.0.0.1`, never to every interface, and not
  inherited by child processes: `SOCK_CLOEXEC`, and `FD_CLOEXEC` on each accepted socket, since
  `accept4` is not in Swift's Glibc module; `WSA_FLAG_NO_HANDLE_INHERIT`, and
  `HANDLE_FLAG_INHERIT` cleared on each accepted socket. On Windows `SO_EXCLUSIVEADDRUSE`: with
  `SO_REUSEADDR`, which means something else there, another program could bind the same port and
  take the connections. On Linux `SO_REUSEADDR`, as `allowLocalEndpointReuse` on the Mac: the port
  can be listened on again while the connections it served are in `TIME_WAIT`; Linux never lets two
  sockets listen on one port with it.
- **Threads:** one thread accepts, polling every 50 ms (`poll`, `WSAPoll`) so that `stop()` closes
  the socket from that thread, never under a blocked `accept`, and returns once it is closed: the
  port is free when `stop()` returns. Each connection gets a thread of its own, which runs its
  reads and writes in order with blocking calls (libdispatch adds threads only slowly when they
  block, as in « Processes »); a harness that reads slowly holds that thread, which slows the
  reading of the endpoint, as on the Mac.
- **Bounds, beyond the Mac's:** at most 256 connections at once, a further one closed as soon as
  accepted; a request is dropped once it has taken 120 s to arrive, or a read
  waited that long (`SO_RCVTIMEO`), so a client that trickles bytes does not keep its thread; an
  `accept` that fails — descriptors run out — waits a tick before the next, rather than spin; writes have no time
  limit, as on the Mac. On every platform, the Mac included, the bytes buffered before a request
  parses are capped at 72 MiB (64 MiB of body and its framing) and answered 413: chunk extensions
  without end grew the buffer without bound before.
- **End of a connection:** the answer ends with `shutdown` of the sending side, then up to a
  second, and up to 1 MiB, of the harness's bytes are read and dropped before closing: a socket
  closed with unread bytes resets the connection, which may drop the end of the answer. A write
  that fails — the harness gone — cancels the turn, as the Mac's connection does when it fails;
  a harness that closes while the gateway waits for the endpoint is seen at the next write, on the
  Mac as elsewhere. `TCP_NODELAY` is set on accepted sockets: a stream is made of small writes.
- **The service:** `gateway.lock` is held with `flock` on the Mac and Linux and `LockFileEx` on
  Windows (`GatewayLock`), the process number comes from `ProcessInfo`, and `routes.json` replaces
  its previous version by `MoveFileExW` on Windows (tried again a few times when a reader or an
  antivirus holds a file a moment), where swift-corelibs-foundation does not
  implement `replaceItemAt` at all, and by `rename` on Linux, where it replaces only a file that
  exists (#487 had seen only the latter).
  On Windows the gateway's folder keeps the ACL it inherits from the user's profile; the
  owner-only ACL of the data folder is #488's.
- **Tests:** `VibeEndpointsTests` runs on the three platforms, none skipped. `GatewayListenerTests`
  checks on each one, through the real listener: a stream answered whole; each piece of an answer
  received before the next is written; JSON booleans read as booleans and small integers as
  numbers, which outside Apple's platforms is told by `NSNumber.objCType`, there being no
  `CFBoolean`; a connection by every
  other IPv4 address of the machine refused with a reset (`cannotConnectToHost`, not a timeout a
  firewall could explain), and on the Mac one to `::1` (swift-corelibs-foundation's URLSession
  refuses a bracketed address as a bad URL; there `::1` is left to the real curl below). On Windows, whose firewall drops what reaches a closed
  port rather than reset it, such a connection times out on the runner; there a timeout counts only
  while a listener of the same process on every interface answers by the same address; the port listened on again at once after `stop()`,
  having served a connection (on the Mac, after `Network.framework` has cancelled its listener);
  two listeners never on one port; a harness gone cancelling its turn. The CI then builds
  `vibe-gateway` (`vibe-gateway.exe`) and runs `Scripts/ci/gateway-smoke.py`: the gateway started
  for real in front of `stub-model-api.py` as a Responses endpoint, the system's `curl`
  receiving the Messages stream it translates, curl refused (exit 7) by the runner's other address
  — or, on Windows, timed out (28) while a listener on every interface answers there — and by
  `::1`, and the gateway killed then started again on the same port at once.

## Persistence (#488)

`VibePersistence` keeps its stores, their formats and their names on the three platforms; only the
system calls under them, and where the secrets go, differ.

- **Where:** the data folder keeps the name the Mac gives it, the application's first identifier,
  `com.hadrienl.VibeManager`, which the Mac keeps through renames so as not to lose a session.
  The ticket wrote `VibeManager` and `vibe-manager`; one name on the three platforms keeps one
  layout, lets a user carry the folder from a Mac, and needs no code: Foundation's
  `applicationSupportDirectory` is `%LOCALAPPDATA%` on Windows (local, not roaming: the sessions
  name this computer's paths) and `$XDG_DATA_HOME`, `~/.local/share` by default, on Linux. The
  diagnostics go to `Logs` in the data folder on Windows, and to the same name in
  `$XDG_STATE_HOME`, `~/.local/state` by default, on Linux; the Mac keeps
  `~/Library/Logs/Vibe Manager`. Nothing in `VibePersistence` writes a cache.
- **Format:** the files are the Mac's, byte for byte.
  `Tests/VibePersistenceTests/Fixtures/mac-sessions.json` was written on a Mac by `FileSessionRepository`, and is read back on Windows and Linux.
- **Writing:** a store still writes a temporary file and puts it in place. swift-corelibs-foundation
  does not implement `replaceItemAt` on Windows (it stops the process), and the C runtime's
  `rename` refuses an existing destination: `PlatformFiles` uses `ReplaceFileW` there, which keeps
  the destination's access list, then `MoveFileExW` with `MOVEFILE_REPLACE_EXISTING` and
  `MOVEFILE_WRITE_THROUGH` if a reader holds the file without sharing its deletion. The session
  store's backup is a copy on Windows, which has no `link`. On Linux, where
  swift-corelibs-foundation's `replaceItemAt` only replaces a file that exists (found by #487), it
  is `rename`, atomic there too.
- **Locks and appends:** the archive rules' lock is `LockFileEx` on Windows, `flock` elsewhere. The
  diagnostics log is one file per process: on Windows a handle opened for appending alone
  (`FILE_APPEND_DATA`), which writes at the end whatever its position, so no lock is needed. A log
  rotates by age from the date of its first line outside the Mac: Linux's `stat` has no birth date,
  and Windows gives a file created moments after another was renamed away the creation date of the
  one that went (file system tunneling). The agents' activity logs are followed by polling every
  100 ms outside the Mac, where libdispatch has no file system sources; inotify may replace it with
  the file watching of the port. A file's identity is its index (`GetFileInformationByHandle`) on
  Windows, where `stat` gives no inode, and its inode elsewhere: on Linux, a log started again is
  created beside the old one and renamed over it, since a file created after another was deleted
  often gets the same inode there, and a reader would take it for the old one. The follower opens
  a log sharing reading, writing and deletion: **the hooks of #503 must open the log the same
  way**, or its rotation fails while they hold it.
- **Zip archives:** Foundation compresses nothing outside Apple's platforms. A theme's archive is
  inflated by `RawInflate`, raw DEFLATE in Swift that writes no byte past the size the entry
  declares, and whose tests on the Mac hold it to Compression's result; the Mac keeps Compression.
  The diagnostics and theme archives are compressed by `RawDeflate`, one block of DEFLATE's fixed
  codes, less tight than zlib; the Mac keeps `NSData.compressed`, and its tests read
  `RawDeflate`'s output back with Compression. A compression that fails stores the file.
- **Owner only:** Linux keeps `0700` and `0600`. Windows has no modes: `DataDirectoryPermissions`
  gives the application's folders, and the files directly in them, a protected access list of one
  entry, the current user's full control, inherited by what is created inside later. It is applied
  where the Mac's composition applies it, at launch; until then a new folder inherits
  `%LOCALAPPDATA%`'s list (the user, the system, the administrators), and a store writes no mode of
  its own there. A test checks the modes only where there are modes, and the Windows list
  separately.
- **Secrets:** the endpoints' secrets and the sites always allowed in the web view go to Windows'
  Credential Manager (generic credentials, `CRED_PERSIST_LOCAL_MACHINE`, under the Mac's service
  and account as `<service>/<account>`) and to the Secret Service on Linux through libsecret
  (the default collection, the Mac's service and account as attributes). A credential holds at most
  2,560 bytes: a longer value is kept in parts, read back only if it matches the length and
  CRC-32 its first part records. libsecret is declared on Linux alone, as a system
  library found with `pkg-config libsecret-1`; the Mac and Windows never see it. Where no Secret
  Service answers, the stores keep their secrets in memory until the application quits and say so
  (`SecretKeeping.thisSessionOnly` and its notice, translated): never in a file. Neither system has
  the Mac's access list that names this application alone: any program of the user's may read
  these items, and write the sites, as it may write the web view's cookies (ADR 0023).
- **Without effect:** Full Disk Access is granted outside the Mac, which has no TCC; the code
  identity is `.unidentified`, and the launch event says the application is unsigned until the
  signing of #514. `AudioFileAlertSoundDecoder` is left out of the build outside the
  Mac, where `DesktopAlertSoundDecoder` (#508) reads the sounds behind the same port; pictures and fonts (`FileSystemProjectIconFinder`,
  `FileThemeImageStore`, `GoogleThemeFonts`) build on the three platforms since #509, behind
  `ImageCodec` and `ThemeFontLibrary`.
- **Tests:** `VibePersistenceTests` runs on the three platforms. Left out outside the Mac:
  `ProjectIconTests`, `FileThemeImageStoreTests`, `ThemeImportTests`, `GoogleThemeFontsTests`
  (AppKit, ImageIO, CoreText) and the audio decoder's suite (AVFoundation), the keychain suites
  (Security), and TCC's witnesses, which have no subject there. On Windows, the test of a store
  made unreadable by its mode, which no mode can do there; it runs on Linux, as a user who is not
  root. Zip archives are checked with `unzip` on the Mac and Linux and with the `tar` Windows ships.
  The Linux CI runs the secrets against GNOME Keyring unlocked in a D-Bus session of its own, then
  with no Secret Service, then writes a secret in one process, stops the daemon, checks the
  keyring and the data folder on disk for it in clear, and reads it back in another session. The
  Windows CI writes in one process and reads in another, then removes the tests' credentials.


## Interface proof (#491)

Before the interface is ported, a window with the shape of Polyvibe's main one was built with
SwiftCrossUI and launched for real on GitHub's runners. The go or no-go is the user's decision,
taken separately for Windows and for Linux; this section records what was measured, what could not
be, and a recommendation for each.

- **The window:** `App/VibeManagerWindows`, one executable, `Polyvibe`, whose backend follows the
  system: WinUIBackend on Windows, GtkBackend (GTK 4) on Linux — the ticket's « same executable »
  for Linux. A `NavigationSplitView` with 500 made-up sessions on the left; on the right a toolbar
  row, a `ScrollView` of 1,000 made-up messages and a `TextField`. The window opens at the Mac's
  1,180 × 760. SwiftCrossUI is pinned to a commit (`d624dcc`, 2026-11-29), which pins swift-winui
  0.2.2 and the Windows App Runtime 1.5 it was generated against.
- **Out of the Mac's build:** the package declares nothing on macOS, and no Xcode project or Mac
  workflow refers to it; the Mac's CI only formats its sources (`swift-format lint --recursive App`).
  On Windows the target is compiled in Swift 5 mode: swift-winui's generated events are mutable
  class properties, which Swift 6 refuses to read; Linux keeps Swift 6.
- **Measuring itself:** launched with `--measure <file>` (or `POLYVIBE_PROOF_MEASURE`), the window
  times its start from the process's creation (`/proc/self/stat`, `GetProcessTimes`) to its first
  frame drawn (the GTK frame clock's `after-paint`, WinUI's `CompositionTarget.Rendered`); scrolls
  its messages by program top to bottom and back, a step every 1/60 s held to its time, while every
  frame drawn is timed and any over 25 ms (one and a half periods at 60 Hz) counted as late; asks
  for four sizes in turn and times until the window has each; writes JSON and quits. Each step is handed to the main thread from another thread, at the
  lowest priority (GLib idle, `DispatcherQueue` low), so the wait before it runs is how long the
  main thread was busy laying out and drawing. `.github/workflows/interface-proof.yml` builds it in
  release, publishes it, launches it and screenshots it; a failed launch is a warning, not a red
  check, until the decision is taken. The build itself must pass.

### What SwiftCrossUI gives, and what it does not

- **No virtualisation.** `List`, `ForEach` and `ScrollView` create a native view for every row;
  there is no lazy stack. SwiftCrossUI lays every view out itself, in Swift, on the main thread, and
  lays the whole window out twice at every size change (its least size, then the size given). The
  start and the resizing below are that cost: 1,500 rows laid out.
- **`List` does not scroll by itself:** its least height is every row's, which made the first
  window taller than any screen and never finished laying out; it sits in a `ScrollView`, as
  SwiftCrossUI's own examples do.
- **Toolbar:** SwiftCrossUI has no `toolbar` on the desktop. On GTK a `GtkHeaderBar` can be set as
  the window's title bar through `inspectWindow`, with GTK's own buttons in it (the screenshots
  show one, `suggested-action`); SwiftCrossUI's views cannot be put in it, so its buttons are wired
  natively. WinUI's title bar was left as SwiftCrossUI sets it.
- **Adwaita's classes:** `navigation-sidebar` is set by GtkBackend on every `List`.
  `suggested-action` shows on a native button in the header bar. Added through `.inspect` to
  SwiftCrossUI's own `Button` and to a padded `VStack` (`card`), `suggested-action` and `card` have
  no visible effect in the screenshots: SwiftCrossUI gives each control CSS of its own. There is no
  libadwaita: GTK's built-in Adwaita theme draws everything.
- **Dark mode on GTK:** GtkBackend reads the colour scheme from the freedesktop portal only, and
  sets text colours itself. With the dark theme forced by `GTK_THEME=Adwaita:dark`, as on the
  runner, which has no portal, the window turns dark but the messages' text stays black. On a
  GNOME desktop whose portal says « dark » it should follow; that is not verified.
- **Accessibility:** SwiftCrossUI has no accessibility modifiers (labels, roles, hints); what a
  screen reader gets is what the native controls expose by themselves.

### Linux (GTK 4)

GitHub's `ubuntu-24.04` runner (x86_64), in the `swift:6.4.2-noble` container: GTK 4.14.5, GL
drawn in software (llvmpipe, no GPU), 100 % scale. Run [48093962431](https://github.com/hadrienl/polyvibe-dev/actions/runs/48093962431), two attempts of the same
code (artifact `proof-linux`: measures, logs, screenshots); each figure gives both, or their range.

| 500 sessions, 1,000 messages | X11 (Xvfb), light | X11, dark | Wayland (Weston headless) |
|---|---|---|---|
| Process start to first frame drawn | 9.72 / 7.24 s | 8.84 / 6.40 s | 8.70 / 6.14 s |
| Scrolling: frames per second | 58.0 / 58.0 | 59.3 / 59.3 | 38.9 / 38.9 |
| Frame interval, median / 95th percentile | 16.7 / 19.5 – 23.1 ms | 16.7 / 18.0 – 18.5 ms | 25.7 – 25.8 / 26.1 – 26.5 ms |
| Frames over 25 ms while scrolling | 5 / 4 of 233 | 3 / 2 of 238 | (Weston's pace) |
| Main thread held while scrolling, max | 57 / 54 ms | 23 / 22 ms | 5 / 6 ms |
| Time until a resize is reached | 2.1 – 4.3 s | 2.1 – 4.4 s | 1.9 – 4.1 s |

The same window with **100 messages** (and the same 500 sessions), X11: first frame 2.06 / 1.63 s
after the process's start, 59.5 frames per second while scrolling, 4 / 1 of 239 frames over 25 ms,
each resize 0.3 – 0.8 s. Start and resize grow with the number of rows; scrolling does not.

Weston's headless output repaints at its own pace, about 40 Hz, which caps the Wayland figure; it
is not a measure of the window. Under X11 the window kept to the frame clock while scrolling. A
fifth launch had its accessible tree walked over AT-SPI, as Orca does: 12,586 elements (500 list
items, 3,008 labels, 8 buttons, one text field), the messages' text readable; the window then
quit by itself at the end of its hold. No launch crashed. The published executable carries the
Swift runtime statically (`--static-swift-stdlib`; `ldd` lists no Swift library): it needs GTK 4
only.

Earlier runs ([48075115843](https://github.com/hadrienl/polyvibe-dev/actions/runs/48075115843), [48081244471](https://github.com/hadrienl/polyvibe-dev/actions/runs/48081244471), [48086113998](https://github.com/hadrienl/polyvibe-dev/actions/runs/48086113998)) used a first method that took
GTK's « first frame » before its layout and paint, paced steps with `Thread.sleep` and counted only
frames over 33 ms; an independent review found it optimistic, and these figures replace them.

### Windows (WinUI 3)

GitHub's `windows-latest` runner (Windows Server 2025, build 26100, x64; it reports itself as
« Windows Server 2019 » to Foundation), in its desktop session, screen 1,024 × 768 at 100 %, no GPU
(WinUI draws through WARP, in software). Windows App Runtime 1.5 (5001.373.1736.0) installed by the
installer the package carries. Run [48093962431](https://github.com/hadrienl/polyvibe-dev/actions/runs/48093962431), two attempts, artifact `proof-windows`. The
window is launched with a `PATH` holding only Windows's own folders, so every DLL it loads comes
from the published package.

| 500 sessions, 1,000 messages | Light | Dark |
|---|---|---|
| Process start to first frame | 6.23 / 3.33 s | 5.72 / 3.06 s |
| `main` to first frame | 4.36 / 2.19 s | 3.96 / 1.94 s |
| Scrolling: frames per second | 58.3 / 48.3 | 61.2 / 46.1 |
| Frame interval, median / 95th percentile | 15.9 – 16.0 / 30.5 – 31.7 ms | 15.8 – 16.2 / 16.9 – 31.7 ms |
| Frames over 25 ms while scrolling | 17 of 234 / 60 of 194 | 7 of 246 / 68 of 185 |
| Time until 900 × 600 or 760 × 520 is reached | 2.6 / 1.2 s | 2.6 / 1.2 s |

With **100 messages**: first frame 3.57 / 1.99 s after the process's start, 62.5 / 52.1 frames
per second while scrolling, 1 of 251 / 45 of 209 frames over 25 ms, each resize 0.9 / 0.4 s.

The two attempts disagree: the second started faster and scrolled worse, a late frame being one
drawn at the second vsync (about 32 ms). Without a GPU, on a shared runner, this cannot tell the
toolkit's cost from the machine's. Between the process's creation and `main` pass 1.1 – 1.9 s:
loading the 145 MiB executable, the Swift runtime and the Windows App Runtime's bootstrap. The
rest of the start, and every resize, is SwiftCrossUI laying the 1,500 rows out:
`AppWindow.ResizeClient` returns only once it has. The two sizes larger than the runner's screen
were held to 1,028 × 749 by Windows and are left out. Colours follow the system's light or dark
setting; WinUI's `AccentButtonStyle` was found in the application's resources and applied to the
main buttons.

**UI Automation, Narrator's first request, kills the window.** Walking the window's tree with a UI
Automation client (`FindAll` of its descendants, from PowerShell) failed with `E_UNEXPECTED`, and
the window died with `0xC0000005` (access violation) — moreSwift/swift-cross-ui#787, reproduced on
this window. That issue is open; its last analysis (2026-11-07) traces it to swift-winui starting
the Windows Runtime in the multi-threaded apartment (`WindowsAppRuntimeInitializer(threadingModel:
.multi)`, still so in swift-winui 0.2.2, the version pinned here), where UI Automation calls XAML
from worker threads; a single-threaded apartment fixed it in a plain swift-winui application, not
yet tried with SwiftCrossUI. Nothing was reported upstream from here: the issue already holds the
reproduction and its cause. Without that fix, Narrator cannot be used with the application, which
blocks #500. No run crashed without an automation client. **Since #756 the application starts
WinUI in the single-threaded apartment and no request of a client kills it** (« UI Automation
without killing the window (#756) », below).

### Not verified

- **Smoothness to the eye**, on a real screen with a GPU: the runners draw in software and have no
  one looking. The frame timings above are the nearest CI can come.
- **200 %**, and any scale but 100 %: the runners have one display at 100 %.
- **KDE Plasma**, and GNOME itself: the runs used Xvfb and Weston, with no desktop.
- **Narrator and Orca themselves**: what they ask first was asked by UI Automation and AT-SPI
  clients, not by the screen readers, which a runner cannot drive.
- **A real machine:** both executables ran on runners only. On Windows the package ran with a
  `PATH` that left Swift out, but the runner still had Swift and Visual C++ installed; on Linux the
  binary needs GTK 4 alone. Downloading and launching them on a real Windows 11 and a real
  distribution is the first thing to try.
- **GTK's dark mode through the portal**, as a GNOME or KDE desktop sets it.

### Recommendation

The ticket sets the same three thresholds for both platforms: a start under 3 s, smooth scrolling
over 1,000 messages, no crash without a screen reader. It does not say how much the window holds
at its start.

- **Start:** with everything loaded (500 sessions, 1,000 messages) it **fails on both platforms**:
  6.1 – 9.7 s on Linux, 3.1 – 6.2 s on Windows. The cost is SwiftCrossUI laying every row out, in
  Swift, with no virtualisation: with 100 messages it drops to 1.6 – 2.1 s on Linux and 2.0 – 3.6 s
  on Windows. Polyvibe's conversation could show its last messages and load older ones as one
  scrolls up (a bounded window of rows), which SwiftCrossUI allows today.
- **Scrolling:** on Linux under X11 the window keeps to the frame clock (at most 2 % of frames
  late). On Windows from 3 % to 35 % of frames were late, depending on the attempt, even with 100
  messages: not shown smooth, and not shown janky either on a runner without a GPU.
- **No crash without a screen reader:** passes on both. With one, Windows crashes (#787 above).

The ticket's no-go paths are adwaita-swift or GTK directly for Linux, and WinUI through swift-winui
directly for Windows; the latter shares the Narrator crash, whose cause is in swift-winui.

- **Linux — recommended: go, on condition** that the conversation is paged (a bounded number of
  rows in the window) and that #492 – #499 keep to what the section above lists: header bar and
  its buttons wired natively, no Adwaita class on SwiftCrossUI's controls, dark mode from the
  portal. With 100 messages the start is under 3 s on both attempts and scrolling is at the frame
  clock; AT-SPI exposes the window fully.
- **Windows — recommended: no decision on the runner's figures alone.** Paged, the start passes in
  one attempt of two and the scrolling is unproven, and Narrator crashes. Before #492 – #499 are
  built for Windows on SwiftCrossUI, launch the published executable on a real Windows 11 machine
  with a GPU (a few minutes, steps in PR #715) with `POLYVIBE_PROOF_MESSAGES=100 --measure`: if it
  starts under 3 s and scrolls without late frames, go on the paging condition with #500 blocked on
  #787's single-threaded-apartment fix; if not, no-go, and the swift-winui path needs that same fix.

This is a recommendation; the decision, for each platform, is the user's.

### Second proof: a real Windows 11 trial, then paging (#491)

The user ran the published window on a real Windows 11 machine (run 48127461763, 1,000 messages,
filmed): the layout broken at the first image (sidebar missing, content past the window's edges)
until the first resize; each resize, each character typed and each change of session held the
window for seconds; scrolling smooth. The second proof (PR #726) measures each of these, finds the
cause, and fixes what can be fixed in the application.

- **Measures written by themselves.** Every launch, with no option, writes
  `polyvibe-mesures.json` next to the executable, or in the temporary folder when that one takes
  no file, a second after each change and when the window closes, the previous launch's kept as
  `polyvibe-mesures-precedent.json`; the window shows its path, with a button that opens it in
  Explorer. It records the start, and for every character typed, session chosen, page of older
  messages, panel and new session, the time from the native event to the first idle task of the
  lowest priority once the update is committed; for every `WM_SIZE`, the time WinUI takes to
  handle it, SwiftCrossUI laying the window out inside; and, for the last of each kind, how many
  session and message rows SwiftCrossUI laid out (their `body` computed). It names the machine:
  processor, memory, display adapters, screen, scale, Windows edition — not the computer's name —
  so a runner (« Microsoft Hyper-V Video », no GPU) is never taken for a person's computer. The CI run (`--measure`) drives the same interactions:
  20 characters, 8 sessions, 3 pages, 4 panel toggles, 10 resize steps of 10 px, 2 new sessions.
- **The package** carries `LISEZMOI.txt`: how to start it, the double-click included. The Windows App
  Runtime 1.5 is installed at the first launch when its package is missing, silently
  (`WindowsAppRuntimeInstaller.exe --quiet`, no window, before WinUI starts): the runner has no
  runtime, and its first launch installed it in 5.9 – 7.6 s, exit code 0. swift-winui would
  otherwise run the same installer itself, in a console window. The installer goes through
  `BoundedProcess` (a Job Object, a five-minute timeout), the launcher
  `ProcessLaunchInventoryTests` requires for every child; it was `CreateProcessW` directly at first,
  which that test forbids since #501. (Since #514 the package no longer carries that installer: see
  "Packages (#513)".)

**Causes, measured** (Windows runner, run 48264648038, before; Linux runner, same run):

- **Every state change laid the whole window out.** The field's text and the selection were the
  window's own `@State`; SwiftCrossUI lays out again every view under the one whose state changed,
  with no lazy stack. A character typed cost as much as a session chosen and a resize step:
  1.69 – 1.72 s with 1,000 messages, 0.55 s with 100, on Windows; 1.36 – 1.39 s and 0.25 s on Linux.
  The cost follows the number of rows.
- **Holding a model in `@State` observes it.** With the selection moved to a model that only the
  detail observed, a change of session still laid 1,500 sidebar rows out: the window held the
  models in `@State`, so it observed them too (found with a SwiftCrossUI build that logs its
  bottom-up updates). The models are now made once, outside the views; the window holds them
  without observing them.
- **The first image (WinUIBackend).** SwiftCrossUI lays the sidebar out at WinUI's `SplitView`
  pane width, 320 by default, then sets the pane to the sidebar's least width, 280, while it
  commits, and lays out again only at the next resize. The runner reproduced the video at every
  launch (`screenshot-*-start.png`). Fixed by setting the pane width to 280 before the first
  layout. Asking for a window larger than the screen was not the cause (the broken image came
  back with a window that fit), but it held the window 10 – 11 s while Windows and SwiftCrossUI
  disagreed on its size: the window now opens at the Mac's size, made smaller where the work area
  is.
- **WinUIBackend's own `NavigationSplitView.inspect`** hands its action a `SplitView`, but the
  widget is the panel that holds it: the cast is a fatal error at launch. The proof inspects a
  stack around it.

**What changed in the window:** the field's text in its own composer; the selection and the
sessions in models the detail and the sidebar observe; the conversation paged — its last 50
messages, 50 more as it is scrolled to its top (or with « Messages précédents »), its place kept
by the height added, and the newest messages shown when a session opens; « New session » adds a
session at the top and opens it; Terminal and Browser open a panel that says the proof has
neither; Send adds the message at the end. Linux runs the same window code.

Two runs of the fixed window, 48287849236 and 48293654312, on two runner machines of the same kind:
the same unpaged window chose a session in 1.48 s on the first and 1.01 s on the second, so a
range below spans both. In the first, the driver had loaded three pages (200 messages) before it
resized and toggled the panel; from the second on it does so last, so those two lines come from
the second run alone, with 50 messages laid out.

| Windows runner (no GPU), 500 sessions | Before, 1,000 messages | After, paged | After, unpaged |
|---|---|---|---|
| A character typed | 1.69 – 1.71 s | 1 – 2 ms | 1 – 3 ms |
| A session chosen | 1.69 – 1.72 s | 53 – 84 ms | 1.01 – 1.48 s |
| A resize step (10 px), until the size is reached | 1.72 – 1.74 s | 0.36 s | 1.31 s |
| … of which WinUI handling `WM_SIZE` | — | 0.27 s | 1.02 s |
| Process start to first frame | 4.1 – 4.4 s | 1.9 – 2.7 s (8.2 – 10.1 s at the launch that installed the runtime) | 3.1 – 6.4 s |
| 50 older messages | — | 0.15 – 0.24 s | — |
| Panel shown or hidden | — | 0.06 s | 1.02 s |
| New session | — | 0.59 – 0.82 s | 1.51 – 2.23 s |
| Scrolling, frames over 25 ms | 2 – 7 of ~250 | 3 – 5 of ~250, then 47 – 55 of ~205 | 2 of 253, then 49 of 207 |

Paged, the rows laid out: none for a character; 300 message rows and no session row for a session
chosen; 300 message rows and 2,000 session rows (four passes over the 500) for a resize step;
1,508 session rows for a new session. With 50 sessions instead of 500, a resize step takes 0.09 s
(`WM_SIZE` 73 ms, 200 session rows): the sidebar is most of what a resize costs. Scrolling differs
between the two runs as much paged as unpaged: the runner, not the paging. Run 48264648038
(before), artifact `proof-windows`; Windows Server 2025 Datacenter, AMD EPYC 9V74, « Microsoft
Hyper-V Video », 1,024 × 768 at 100 %.

| Linux runner (X11, llvmpipe), 500 sessions | Before, 1,000 messages | After, paged | After, unpaged |
|---|---|---|---|
| A character typed | 1.36 – 1.39 s | 4 – 5 ms | 4 – 5 ms |
| A session chosen | 1.36 – 1.39 s | 0.10 – 0.18 s | 1.87 – 3.27 s |
| A resize step (10 px) | not measured (step under GTK's frame) | 0.90 – 0.95 s | 3.16 – 5.56 s |
| Process start to first frame | 6.4 – 7.2 s | 1.2 – 3.3 s | 6.2 – 12.1 s |

Under Wayland (Weston headless) a resize step went from 3.0 s to 0.83 – 0.86 s. Runs 48264648038,
48287849236 and 48293654312, artifact `proof-linux`; AMD EPYC 9V74, GTK 4.14, no GPU.

**What paging does not fix:**

- **A resize lays out every row of the window, several times.** SwiftCrossUI has no lazy stack
  and lays the window out at each size; with 500 sessions in the sidebar a resize step holds the
  window 0.36 s on the Windows runner (0.9 s on Linux's): a live resize still stutters. The
  sidebar's rows are most of it — 0.09 s with 50 sessions; a sidebar paged too, or a lazy list in
  SwiftCrossUI, would be needed. No upstream issue asks for a lazy stack.
- **Narrator:** the UI Automation walk still kills the window (`0xC0000005`), #787 — fixed in the
  application by #756, below.
- The two WinUIBackend defects above are worked around in the application; neither is reported
  upstream.

**Not verified:** every figure above comes from runners without a GPU. The real machine's are in
the `polyvibe-mesures.json` its launch writes; to the eye — the first image, a live resize, the
place kept when older messages load (one frame may show the top first) — is for the user to judge.

**Decision: go for Windows (2026-12-09).** The user tried run 48302757547's `Polyvibe-windows-x64`
on a real Windows 11 machine: « Tout est ok sauf le redimensionnement de fenêtre qui est encore un
peu lent ». SwiftCrossUI with its WinUI backend is kept for Windows. The resize, the one cost left,
is taken up apart, in a pull request of its own (a paged sidebar or a lazy list).

### The resize, after the go (#491)

The user's video (2 s, a phone filming the screen) shows a live resize on Windows 11: the frame
follows the mouse while the content is drawn a few times a second at an older size, grey and white
bands where it has not caught up.

**Causes, from SwiftCrossUI's code (d624dcc) and the measures:**

- **Every layout is forgotten at each commit.** `ViewGraphNode.commit` empties the node's cache, and
  a node reuses a layout only within one update. Each step of a resize therefore lays out every row
  of the window again, four passes over the 500 sessions, though a vertical scroll view proposes
  its content the same size whatever the window's: its width, any height. Upstream design, not a
  defect of the application.
- **On GTK, the paned gives the sidebar part of every resize** (`resize-start-child` true by
  default), so its width, and its rows' layout, changed at each step too. On the Mac and on WinUI
  (`openPaneLength`) the sidebar keeps its width.

**Fix, in the application, with SwiftCrossUI unmodified:** `LayoutMemo`, a view built only on the
public `View` requirements (and the `onResize` of SwiftCrossUI's `Backends` SPI), wraps the content
of the sidebar's and the conversation's scroll views. It keeps the content's layouts by proposal
from one update to the next, the last eight, and skips its commit when nothing was laid out since
the last one for the same proposal. It lays the content out again when its `version` changes (the
session ids; the session, first message shown and message count), when the colour scheme changes,
or when something inside changes size. The content is never committed from a probe's layout: when
the final pass is answered from one, the commit lays the content out again for the proposal
committed, so SwiftCrossUI's nodes stay where its own rules expect them. On GTK the paned now keeps the sidebar's width. A kept layout sees
neither a new content under the same `version` nor other environment values (font, window scale),
and a skipped commit skips what the content's commit applies from the environment (enabled state,
focus, a list's selection set from code):
right for the proof's fixed rows, and a rule to keep if the pattern goes into the product.

Measured in one run, 48377275261, on the same machines, with and without kept layouts
(`POLYVIBE_PROOF_LAYOUT_MEMO=off`); 500 sessions, conversation paged at 50 messages. The Windows
runner of this run (AMD EPYC 7763) is slower than those of the runs above: compare within the run.

| Runner, no GPU | Layouts not kept | Layouts kept |
|---|---|---|
| Windows, a 10 px step narrower, until the size is reached | 0.77 s | 0.11 s |
| … of which WinUI handling `WM_SIZE` | 0.63 s | 0.08 s |
| Windows, a 10 px step lower | 0.77 s | 0.03 s |
| Windows, rows laid out per step, narrower | 2,000 sessions, 300 messages | 0 sessions, 200 messages |
| Windows, rows laid out per step, lower | 2,000 sessions, 300 messages | none |
| Linux X11, a 10 px step narrower | 0.27 s | 0.07 s |
| Linux X11, a 10 px step lower | 0.25 s | 0.03 s |

Windows: Windows Server 2025 Datacenter, AMD EPYC 7763, « Microsoft Hyper-V Video », 1,024 × 768.
Linux: GTK 4.14, llvmpipe; under Wayland 0.06 s narrower, 0.03 s lower. The Linux run without kept
layouts keeps the paned change: before both, a step narrower took 0.9 s on these runners (above).
A character typed, a session chosen, older messages, a new session: unchanged within the run.

**What is left:** a step narrower still lays the conversation out again, its text wrapping at the
new width — 0.1 s for 50 messages on the runner, 1.6 s unpaged. Eight proposals are kept: with
four (run 48372513587), WinUI laid the conversation out again at every step, even lower — its
scroll bar has a width, so its content is asked more distinct proposals than under GTK.
Not verified: the real machine, where the user judges a live resize by eye.

## Core tests required (#490)

Every test target of the core — `VibeDomain`, `VibeApplication`, `VibeProcess`, `VibePersistence`,
`VibeGit`, `VibeAgents`, `VibeEndpoints` — builds and runs on Windows and Linux, and each workflow
has a required job for it; none is `continue-on-error`. `VibeDomainTests` and
`VibeApplicationTests` are declared outside the Mac from now on, and run, with
`VibeApplicationPortableTests`, in the job « VibeDomainTests, VibeApplicationTests », their text
read from the catalogs `Scripts/compile-xcstrings.py` compiles. The Linux job installs zsh: a path
dropped into a session is typed for it as for sh.

- **Stability, at the cause:** three tests that failed now and then were fixed where the fault
  was, never by a retry.
  - Codex's rollout discovery took only a file created at or after the launch. Linux dates a file
    with the kernel's coarse clock, up to a tick behind the one `Date()` reads, and Windows with
    the system time, updated every 15.6 ms: a rollout written right after the launch could read as
    older, and was never taken. Outside the Mac the floor is 50 ms earlier
    (`CodexRolloutSessionDiscovery.fileClockLag`); on the Mac it is unchanged. Of the eleven Codex rollout
    tests skipped on Windows for « depending on timing », the four that do not set a birth time
    run again there; the seven that do are skipped as on Linux, swift-corelibs-foundation not
    setting it on Windows either.
  - `FollowConversation` listed the folders, then asked whether a file was still awaited. A
    transcript the CLI wrote between the two was neither listed nor awaited any more, and was left
    to the safety pass, 60 s later. It asks first now; a test makes the file appear right after
    the listing. The test whose time limit was exceeded once on the Mac,
    `announcedFileLookedForOften`, adds its file while the follow looks, and the safety pass is the
    only wait that long in it: the same race, as far as its log tells.
  - `FileChangeObserverTests` bounded the observer's delay to 2 s, the criterion of #486, but
    counted the write itself, which an antivirus can hold, and the runner's freezes. The bound is
    now measured from the end of the write, by a wait that does not count a stall (`waited(until:)`).
- **Also found running them:** a `.inetloc` launches, and a `.zip`, `.tar` or `.gz` is previewed
  but never opened, outside the Mac as on it (`FileTypeTable`). The test helper that reads a text in
  a given language formats its numbers in that language, as on the Mac. The documents the tests
  compare byte for byte with the code's text (`docs/archive-rules.md`, `docs/schemas/*.json`) are
  checked out with line feeds everywhere (`.gitattributes`). A test that bounds a computation's
  cost counts the thread's processor time, not the wall's (`threadTime`).
- **Paths:** `LocalPath` (VibeDomain) says what an absolute path is where the application runs,
  as `AgentPath` did for the agents: `/…` on the Mac and Linux, a drive's root or a share on
  Windows, `~\` from the home there too. A session's folder, a template's and an account's, Open
  Quickly, the files of a patch and a worktree's `gitdir` go through it; `AgentPath` and
  `ConversationEntry` call it. On the Mac it is `hasPrefix("/")`, as before. The journal's
  recognition of paths in commands (`ResourceRecognizer`) and of a remote's address
  (`ResourceResolution`, which would read `C:\repo` as a host), the typing of dropped paths
  (`ShellPath`, POSIX shells) and slash commands are left as they are: they read what a shell
  writes, and the Windows terminal comes with #501. `WorktreeLocation.isInsideRepository` reads
  the template's own syntax, `{repo}/…`, the same everywhere. An endpoint session's settings file
  is replaced through `FileReplacement` (VibeApplication), the gateway's replacement moved there:
  `replaceItemAt` is a fatal error on Windows.
- **Ten green runs:** the ticket asked for ten consecutive green runs on `main`. `epic/winlinux`
  reaches `main` only when the user decides it, so the ten runs are of the Windows and Linux
  workflows on the head of the pull request (#716), each a re-run of the whole workflow, listed in
  the pull request. The first count stopped on no test: an Ubuntu mirror listed a package whose
  file it no longer served (« 404 Not Found »). Every Linux job now installs its packages through
  `Scripts/ci/apt-install.sh`, which fetches the index again and tries again, three times at most,
  when a package is missing, and stops at once on any other failure. `interface-proof.yml` (#491)
  still calls apt directly.
- **Duration:** every job of both workflows ends in less than 20 minutes without a cache of
  `.build`; none was added.
- **Tests skipped, and why.** Counted in `@Test` functions, a parameterised test once; a test that
  only leaves out some of its checks on a platform is not counted. Every one runs on the Mac.
  - Both platforms, by module:
    - `VibePersistenceTests` (64): the suites of sounds, pictures and fonts, whose code is left out
      draw their fixtures with AppKit and CoreGraphics, or whose code is left out of the build until
      #510 (`ProjectIconTests` 23, `ThemeImportTests` 15, `GoogleThemeFontsTests` 7,
      `FileThemeImageStoreTests` 4, the audio decoder 3; WIC's and gdk-pixbuf's codecs are tested
      by `DesktopThemeTests`, #509); the Mac
      keychain (`EndpointStoreTests/keychain`, `KeychainBrowserGrantVaultTests` 3), whose place the
      Credential Manager's and the Secret Service's suites take; TCC's witnesses (5), without a
      subject there; the cross-checks against Apple's Compression (2); the generator of the Mac's
      session fixture, off on the Mac too unless asked.
    - `VibeAgentsTests`: the two integration suites that launch through `VibeTerminal`'s supervisor
      (5, back with #501); agy's failures read from SQLite (10) and its status command, which needs
      the Mac's `plutil` (4); Codex's hook trust against a real `codex` (2), looked for in three
      POSIX folders where neither CI installs it; and the seven Codex rollout tests that order
      rollouts by a birth time they set, which neither Linux (statx) nor swift-corelibs-foundation
      on Windows lets a program set.
  - Windows only:
    - `VibeAgentsTests`, the list `Scripts/ci/windows-skipped-agents-tests.txt` with its reasons:
      95 tests, 89 after #490, one more with the merge of main (#720, below) and five with #501, from 111 before #490 (100 once the eleven Codex rollout tests left it). Mac paths as data (54, from 68: eleven of the launch plan's tests write
      their folders as Windows does, through `hostPath`, and run; three others ask a login shell and
      are counted there), `/bin/sh` run for real (27 with #501, the hooks take another form on Windows, tested by other suites, #505), a
      login shell (7), a file watcher not armed yet (2), a file's index after it is written
      again (1), the PowerShell mock agent (3), another process's folder (1, #720). Outside the list: the followers of appended lines,
      which wait for a source Windows does not arm yet (8), and the aside's answerer, whose CLI is a
      `/bin/sh` script (5).
    - `VibeProcessTests`: the POSIX suites, replaced by `WindowsProcessTests`; a signal, a
      descriptor and a process group (3) have no counterpart there.
    - `VibeDomainTests` and `VibeApplicationTests`, the list
      `Scripts/ci/windows-skipped-application-tests.txt` with its reasons: how Windows writes a
      folder (16: an account's folder, the sessions' grouping by folder, recent folders, Open
      Quickly's paths, a worktree's main repository), which the windows that show them decide
      (#493 and after); a patch's files as Codex's dialog prints them on the Mac (1, #518); the
      bound of one second on the archive rules' bench, which costs 2.4 s of processor time on
      Windows, Foundation's calendar being several times slower there (1, to be brought down
      where the rules are shown). Outside
      the list, the round trip of a dropped path through `/bin/sh` and `/bin/zsh`, which Windows
      has not (1). Tests whose paths are only data write them as Windows does, through `hostPath`.
    - `VibeApplicationPortableTests`: a symbolic link, which only an administrator or a developer
      may make, and the executable bit (2).
    - `VibePersistenceTests`: a store made unreadable by its mode, which no mode does there (1).
  - Linux only: none beyond the above. `VibePersistenceTests` and `VibeGitTests` run as a user who
    is not root, so that a mode refuses them.

## Merging main (#720)

`main` brought the import of conversations (#693, ADR 0052), whose list of the Claude Code and
Codex processes running outside Polyvibe asked the Mac's kernel (`proc_listallpids`,
`proc_pidinfo`): `VibeAgents` no longer built outside the Mac.

- **The list of running agents:** `DarwinRunningAgents` is now `SystemRunningAgents`. Which CLI a
  command line runs (`agent(of:)`) and whether it is a conversation someone types in
  (`isInteractive`) are shared by the three platforms, as is the rule that leaves out Polyvibe's own
  agents by their ancestry (`ProcessAncestry`). Only the reading of the processes differs.
  - **Mac:** unchanged.
  - **Linux:** the numbered folders of `/proc`, the arguments from `/proc/<pid>/cmdline`
    (`ProcessArguments`), the folder from the link `/proc/<pid>/cwd`, which the kernel lets only
    the process's owner follow (its ptrace check), as `proc_pidinfo` answers only for one's own
    processes on the Mac; a folder since removed, which the link names with ` (deleted)`, is none.
  - **Windows:** a process's arguments and its folder live in that process's own memory; reading
    them would mean reading that memory (`NtQueryInformationProcess`, then `ReadProcessMemory`),
    which this list does not do. The processes come from a Toolhelp snapshot, and those whose file
    is `claude.exe` or `codex.exe` are known by their full path (`QueryFullProcessImageNameW`), with
    no folder: `nil`, the honest answer. Without arguments nor folder, no conversation is marked open
    elsewhere on Windows; a headless `codex app-server` cannot be told from a conversation either,
    which changes nothing for the same reason. On Windows only, `agent(of:)` ignores the case and
    drops the `.exe`, and an ancestor's path is compared with Polyvibe's without regard to case or
    slashes.
- **Tests:** a test starts a `claude` that only waits, orphaned so that it is not one of the test's
  own, and finds it with its folder: on the Mac and Linux. Skipped on Windows, where the folder is
  not read (`Scripts/ci/windows-skipped-agents-tests.txt`, 90 tests from now on). The other tests
  `main` brought run on both platforms.

### After the first beta (December 2026)

A second merge, 34 pull requests of `main` against models that had since moved to
`VibePresentation`. What was decided there:

- **Open Quickly's tabs (#810, #811):** the search is shared, the rows are drawn by the Mac alone.
  `AppModelPlatform.quickOpenShowsTabs` says so: where it is false no tab is given to the palette,
  or the arrows would walk rows nobody sees, and no page is read for it. What the model asks of the
  tabs goes through `WebBrowsing` and `SessionWebBrowsing`.
- **The search in the page (#806):** WebKit's (`BrowserPageFind`, left out of the build elsewhere).
  Its commands are an extension of `AppModel` in `VibeUI`; the model keeps only who has the keyboard.
- **Following the end of a conversation (#699):** the rule went to CompanionCore, which Windows and
  Linux do not resolve. They have a copy; `ConversationScrollRuleTests` holds both to the same rule.
- **Paths written in a message (#786):** `WrittenPaths` follows the Markdown to `VibeMarkdown`. The
  folders it knows are the Mac's: on Windows a path from the root is left as text, and on Linux one
  under `/home` too, until the feature is ported.
- **Not offered yet:** the voice an agent speaks with (#778), whose server Windows and Linux neither
  give nor answer, and the switch that lets every child publish artifacts (#727), read at each launch
  but shown by no page of their settings.
- **A session's address (#833):** shown by the application from a terminal, the notes and the
  activity; in the conversation of Windows and Linux it does nothing yet, and is never handed to
  the system.
- **A coordinator's commitments (#796)** are given back at each launch on the three platforms: the
  tools that record them are shared.
- **A launch under way (#697, #826):** `launchesInFlight`, which `isRunning` counts, replaces the
  counter the launch files had; both said the same thing.

## Presentation (#492)

The models of the interface leave `VibeUI` for `VibePresentation`, which depends on
`VibeApplication`, `VibeDomain` and the agents' tools (`VibeAgentTools`) alone and imports
neither SwiftUI nor AppKit
(`Scripts/check-presentation-imports.sh`, run by `Scripts/ci.sh`, refuses any form of such an
import). It is declared on the three platforms; its build and `VibePresentationTests` are required
jobs of both workflows. The Mac's views use the same models as before.

- **In groups, by `git mv`:** a file moves as it is, with the access its views need opened to
  `package` (and a memberwise initialiser written out where another module builds the value); its
  strings move to the catalog of `VibePresentation`, those the views still say stay in `VibeUI`'s
  too. `VibeUI` re-exports `VibePresentation` (`Presentation.swift`), so that the views, the
  application and the tests that import `VibeUI` find a model where it was, and `main`, which keeps
  changing `VibeUI`, still merges into the epic. A test file that tests a moved model alone moves with it
  and imports `VibePresentation`; one that composes the workspace stays, with the suites it holds
  of a moved model (`QuickOpenPresentationTests`, `NotesInSummaryTests`): a file is not split.
- **First group:** the models that already depended on nothing of AppKit, SwiftUI or of another
  model left behind — the settings of accounts, backup accounts, coordination, endpoints, the
  mobile companion, templates, quota resume, updates, worktrees, and the wording of usage. The
  ticket's ports (`Clipboard`, `SystemOpening`, `Beeper`) come with the first model that needs one:
  none of these does.
- **Second group:** the models whose AppKit was one call — the Full Disk Access step (System
  Settings opened), quotas (whether the application is in front), usage (sleep and wake), the
  appearance palette (whether this Mac draws a symbol) — and the journal with its observed cells.
  Each takes that call as a parameter of its initialiser; `VibeUI` adds the initialiser the Mac
  always called, which passes AppKit's (`AppKitPresentation.swift`), so that the composition and
  the tests call it unchanged. Windows and Linux will pass theirs (#493). A piece of SwiftUI in a
  model's file (the palette's environment entry) and a model's value in a view's file
  (`SessionFamilyUsage`) change file.
  These single calls are closures, not the ticket's ports: `Clipboard`, `SystemOpening` and
  `Beeper` are shared by several models (notes, terminal, `AppModel`) and arrive with them.
- **Third group:** the wording of requests and of Open Quickly, and the Switch Agent sheet —
  `RequestPresentation`, `QuickOpenPresentation`, `AgentSwitchModel` — with the values they need
  from files of views: `PermissionWording` (out of `VibeConversationUI`, which now depends on
  `VibePresentation`), `ResourceNaming`, `AgentOption`, and `NotesInSummary`, out of the notes'
  model. None of them touched AppKit.
- **Fourth group:** alert sounds and avatars — `AlertSoundLibraryModel`, `AlertSoundPresentation`,
  `AvatarLibraryModel`, `AvatarPresentation`, `AvatarAnimator` — and a session's icon
  (`SessionIconLibrary`). VoiceOver's announcements are a parameter of the initialiser, as in the
  second group: `VibeUI` passes `Announcer`, which stays there (until the fifteenth group). The models that held `NSImage` are
  generic over the image and take the decoding of a PNG; `VibeUI` names `AvatarLibraryModel` and
  `SessionIconLibrary` for `NSImage`, so that the views, the composition and the tests use them
  unchanged. A problem of the avatars no longer depends on the image (`AvatarLibraryProblem`, which
  `AvatarLibraryModel.Problem` names). `NSSound`'s player (`SystemAlertSoundPlayer`) leaves the
  model's file and stays in `VibeUI`; the trackpad's protocol (`AlertRhythmPlaying`) joins that of
  the speaker in the model. Two calls of Darwin's Foundation stay the Mac's: a duration said as a
  `Measurement` (Windows and Linux say it with `Duration`), and the access to a file chosen in the
  sandbox (none to open there).
- **Fifth group:** the notes — `NotesModel` with its documents and the ticket lines it inserts
  (`NotesDocument+TicketLines`) — and the ticket titles (`TicketTitlesModel`). A document's text
  is a port, `NotesText`: on the Mac the editor's `NSTextStorage` (`AppKitNotesText`), in the
  notes' style, with their links found by `NSDataDetector` where they are shown; `VibeUI` still
  names it `storage` for the editor and the tests. `FileOpening`, the opening of what a note links
  to, is the ticket's `SystemOpening`: its protocol joins the model, `NSWorkspace`'s opener stays
  in `VibeUI`. The clipboard (the ticket's `Clipboard`, one call here), the ⌥ key read at a click
  and the Finder shown when no opener was given are parameters of the initialiser, as in the
  second group. The undo history (`UndoManager`, absent from the Foundation of Windows and Linux)
  stays the Mac's: the editors there will bring theirs.
- **Sixth group:** the conversation's model — `ConversationModel` and its extensions, with what
  it holds: `ComposerCommands`, `CalendarClock`, `LargePromptPolicy`, the dictation and the reading
  aloud (`DictationController`, `ReadAloudController`, whose views leave its file), out of
  `VibeConversationUI`. Values the model keeps but views declared move to files of their own:
  `ComposerCoordination`, `SelectionPlace`, `ParagraphBookmarkPosition` (which
  `ParagraphBookmarkLayout.Position` names), `MarkdownUnit`, the overview's tracker and the
  margin's preview, and the Markdown a bookmark is set in. What the model said through the views'
  wording — a bookmark's label and excerpt, the last answer as plain text — stays in
  `VibeConversationUI` as an extension of the model (`ConversationModel+Wording.swift`), and the
  units of a bookmarked block, measured as its text is drawn, are a parameter of the initialiser,
  which `VibeConversationUI` gives as before. `VibeConversationUI` does not re-export
  `VibePresentation`: its files and its tests import it, since a second re-export would make
  `VibeUI`'s names for the generic models (`AvatarLibraryModel`) ambiguous. The dictation's
  notices go to `OSLog` on the Mac, nowhere elsewhere. `CalendarClock` listens for the change of
  day and of time zone the Mac posts; Windows and Linux will have to post them (#493).
  `ConversationWorkspace` waits for the themes (`ConversationThemesModel`, SwiftUI and the fonts
  of AppKit).
- **Seventh group:** the conversations' workspace and their themes — `ConversationWorkspace`, out
  of `VibeUI`, and `ConversationThemesModel`, out of `VibeConversationUI`. The themes ask the
  platform whether a font family is installed and say that families were activated, and
  announce to VoiceOver, through closures; the workspace is given how to make a session's model
  (whose bookmarks are measured as their text is drawn) and how to release the Markdown parsed.
  Why a theme file was refused, said by the workshop's view, becomes the model's
  (`ConversationThemesModel.reason`), its strings with it. `VibeConversationUI` gives the Mac's
  closures through convenience initialisers that keep the former ones
  (`ConversationPresentation.swift`).
- **Eighth group:** the terminal pane's model — `TerminalPaneModel`, out of `VibeTerminalUI`,
  with whether a status still runs. Its only AppKit was the beep of a refused link: the
  initialiser takes it, and `VibeTerminalUI` gives the Mac's through convenience initialisers and
  `openOutside(_:)` that keep the former ones (`TerminalPanePresentation.swift`). The terminal's
  screen and views (`VibeTerminalScreen`, the surface) stay where they are.
- **Ninth group:** the launcher — `SessionLauncher`, out of `VibeUI`, with the protocol of the
  side terminals it tells (`SessionSideTerminals`) and the screens it reads back
  (`TerminalScreens`). Reading a history back as a screen takes a terminal emulator: the launcher
  is given one (`TerminalScreenReading`, and `TerminalScreenFollowing` for the follower that keeps
  its terminal between reads), and the beep of a refused link for the panes it makes.
  `VibeTerminalUI` gives SwiftTerm's (`TerminalScreenReading.swiftTerm`, `TerminalScreenFollower`),
  and `VibeUI` a convenience initialiser that keeps the former one.
- **Tenth group:** the side terminals — `SessionTerminals`, out of `VibeUI`, with their drawers
  and tabs. Their panes' beep for a refused link is given to them, as to the launcher's;
  `VibeUI` gives the Mac's through a convenience initialiser that keeps the former one.
- **Eleventh group:** `AppModel`'s screen reading — the follower it reads a panel or an agent at
  rest with, and the last lines it announces, are asked of the launcher's terminal emulator
  (`TerminalScreenReading` also gives `lastLines` and `follower`), no longer of SwiftTerm.
- **Twelfth group:** `AppModel`'s web view — it drives every session's web view through ports
  (`WebBrowsing`, `SessionWebBrowsing`, `WebTabDriving`), no longer through `BrowserWorkspace`,
  `SessionBrowser` and `BrowserTabModel`, which take them on in `VibeUI`. `browser`,
  `selectedBrowser` and `activeWebTab` keep their WebKit types for the Mac's views, as `VibeUI`
  extensions. Until those views move, a web view other than WebKit's would be driven by the model
  without being drawn: the Windows and Linux ones come with their own views.
- **Thirteenth group:** the tools an agent is given — the servers' definitions
  (`AgentToolServerDefinition`, the coordinator's `CoordinationToolCatalog`), what a tool gives
  back (`BrowserToolResult`, `BrowserToolRunning`) and `JSONValue` — out of `VibeBrowser`, into
  `VibeAgentTools`, which has no web view: `AppModel` runs the coordinator's tools without
  `VibeBrowser`. The web view's own server (`AgentToolServerDefinition.browser`, and the list of
  servers it is in) stays in `VibeBrowser`, with `JSONValue(any:)`, which reads WebKit's
  Objective-C objects through CoreFoundation; `VibeBrowser` re-exports `VibeAgentTools` for its
  clients. `VibeAgentTools` is ported to Windows and Linux.
- **Fourteenth group:** `AppModel`'s files without AppKit nor `VibeTerminalUI` — what it asked of
  `NSApp` (coming forward, showing an error, the notifications of coming to the front and leaving
  it, undoing the typing of the text being edited) goes through a port, `AppModelPlatform`, the
  Mac's (`.mac`) given by `VibeUI` by default; the badge's `NSImage` and the drop's
  `NSItemProvider` stay in `VibeUI`, as extensions.
- **Fifteenth group:** `Announcer` in `VibePresentation` — it keeps the last announcement and
  hands the text to `Announcer.speak`, with a priority of its own (`AnnouncementPriority`); the
  Mac's VoiceOver (`VoiceOverAnnouncer`, with the floating panel it speaks from) is installed by
  `AppEnvironment` at launch. `AppModel`'s files no longer import `VibeConversationUI`, but for
  the default value of `conversations:` that the tests rely on.
- **Sixteenth group:** a task status's words and symbol (`SessionTaskStatusPresentation`) in
  `VibePresentation`, which `AppModel` says in its announcements and its batches; its colour
  (`tint`, `nsTint`) stays in `VibeUI` as an extension, the views' alone. Its strings move to the
  catalog of `VibePresentation`, those `VibeUI` still says (Archive, Archived, Done) stay in
  its own too. `MomentPresentation` stays in `VibeConversationUI`: only its views read it, beside
  `MomentIcon` in the same file.
- **Seventeenth group:** the models that held AppKit for one system call. `ArchiveRulesModel`
  ticks when the system wakes through a port, `SystemWake` (a notification center and its name;
  the Mac's, `.mac`, is `NSWorkspace`'s, passed by `AppEnvironment`; none by default: tests,
  Windows, Linux).
  `QuickOpenModel` keeps the keyboard's owner through `KeyboardFocus` (the Mac's, `.appKit`: the
  key window's first responder, the field rather than its field editor, passed by `AppModel`;
  none by default). `SessionWidgetPresentation` keeps its anchor and its header as weak objects,
  which `VibeUI` reads as `NSView`; it is `open`, for the notes', the aside's and the devices'
  presentations, which stay in `VibeUI` with the extensions of `AppModel` beside them.
  `ArchiveReportsModel` imported AppKit for nothing. The four move by `git mv`;
  `ArchiveCondition.readsGit` goes with the rules' model.
- **Eighteenth group:** `AppModel` and its 27 files in `VibePresentation`, with what it holds
  and nothing of `VibeUI` held: the new session's model, the notes', the aside's and the devices'
  presentations, the aside and its conversation (from `VibeConversationUI`), the floating panel's
  model, the tour, the conversations' import, the diagnostics' export, the layout, the window's
  title, the status of the sessions and of their groups, the settings' pages, the agents' names.
  What the views draw of them stays in `VibeUI`: a settings page's colour and icon, the symbols'
  `Text`, a zoom read from a key press, the drop read from `NSItemProvider`.
  - The platform takes more of `AppModelPlatform`: the symbols' names macOS gives
    (`describeSymbol`) and those it draws (`isSymbolDrawable`), the project icons
    (`makeIcons`, `SessionIconInserting`), the keyboard's owner for Open Quickly
    (`keyboardFocus`), the notes with their text and their file manager (`makeNotes`), the
    agent's last words as plain text (`lastAgentMessage`).
  - `AppModel` keeps the icons and the avatars as the platform's objects; `VibeUI` reads them as
    `SessionIconLibrary` and `AvatarLibraryModel` of `NSImage` (`icons`, `avatars`).
  - The initialiser of `VibePresentation` takes the platform and the conversations. `VibeUI`'s
    convenience initialiser keeps the former signature, the Mac's platform and the conversations
    as `VibeConversationUI` draws them by default: the application and the tests build the same
    model as before. The web view names the aside's tab group through `WebBrowsing`.
  - Tests: the files that reach what moved import `VibePresentation` as testable, and nothing
    else changes; one of them, which reads a string of `VibeUI`'s catalog, stays without and
    `package` opens what it reaches.
  - Outside the Mac, Foundation has no `UndoManager`: a discarded draft does not come back with
    Ctrl+Z, as the notes keep no undo history. The inode's change is `st_ctim` on Linux and the
    last write on Windows; `realpath` is the module's on Windows; `~/…` is written by hand, as
    for Open Quickly.
  - The sentences the localization tests of `VibeUITests` read in `VibeUI`'s catalog stay in it
    as well: they are in both catalogs.
- **Nineteenth group:** the two models of the archive rules' sheet (`ArchiveRuleSheetModel`, the
  rules written from a sentence, and `ArchiveRuleBenchModel`, their test bench) in
  `VibePresentation/ArchiveRules`, with their strings, which leave `VibeUI`'s catalog; their
  sheet and bench views stay in `VibeUI`. With them, what `AppModel` still did in `VibeUI`: the
  simulators' button and placement (`toggleDevices`, `detachDevices`, `attachDevices`, beside
  `DevicesPresentation`) and the agents the settings have a page for (`settingsAgents`).
- **What remains in the interface modules** is views, their AppKit and SwiftUI adapters (the
  `.mac` and `.appKit` implementations of the ports, the `NSImage` readings of icons and avatars,
  `VibeUI`'s convenience initialiser of `AppModel`), and presentations only views read, which
  give SwiftUI's `Color`, `Text` or `Image` (`MomentPresentation`, `QuotaPresentation`,
  `AvatarLibraryPresentation`) or are a view's own (`AgentHistoryPresentation`,
  `NotesStatePresentation`, `TicketTitlesPresentation`). The Windows and Linux interfaces draw
  these from the same models in their own way. One is shareable but stays for now:
  `SubagentPresentation`, the sub-agents' words, reads a state's label from a view of
  `VibeConversationUI` (`StateSymbol`) and writes durations with Foundation's units, which
  `VibePresentation` keeps to Darwin; it moves when the conversation's Windows view needs it.

## Terminal session (#501)

`VibeTerminal`'s local session and its supervisor, `PTYTerminalSession` and
`PTYTerminalSupervisor`, build and run on Windows and Linux. The terminal host (`TerminalHost*`,
`HostedTerminal*`) and the instance lock came with #502 (below); Full Disk Access and the inspector
of a shell's jobs through `sysctl` stay out of the build there, by the manifest; the Mac's build is
unchanged.

- **Linux:** the Mac's code, with `Glibc`. Not `forkpty`, which the Mac does not use either, as the
  ticket said it did: the master is opened, the slave kept open by the parent, the child spawned
  with `posix_spawn` leading a session of its own, every signal back to its default — which gives
  it back the `SIGPIPE` the application ignores since #485. The `Glibc` module declares neither
  `posix_openpt`, `grantpt`, `unlockpt`, `ptsname` nor `POSIX_SPAWN_SETSID`, which need
  `_XOPEN_SOURCE` or `_GNU_SOURCE`: the master is `/dev/ptmx`, unlocked and named by its ioctls
  (`TIOCSPTLCK`, `TIOCGPTN`) as glibc does it, and `POSIX_SPAWN_SETSID` is written out (`0x80`).
  `POSIX_SPAWN_CLOEXEC_DEFAULT` is `posix_spawn_file_actions_addclosefrom_np(3)`, as in #485.
  libdispatch has no process source there: a thread of the session waits for the child with
  `waitid(WNOWAIT)`, and its status is collected with `waitpid` as on the Mac. The other process
  groups of a shell's session, its jobs, which a side terminal's stop hangs up on, are read from
  `/proc/<pid>/stat` by the terminal's device number, where the Mac asks `sysctl`. Opening the
  slave in a new session makes it the child's controlling terminal on Linux, which the Mac gets
  only through its trampoline (#43); the trampoline does no harm there.
- **Windows:** `PTYTerminalSession` is the same type, with the same contract, over a pseudo
  console (ConPTY, Windows 10 1809 and later), so that the supervisor and what is above it do not
  know which one runs. Two pipes and `CreatePseudoConsole`; the child is created with
  `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`, suspended, put in a Job Object that kills every process in
  it once closed, registered with `ChildProcessGroupGuard`, then resumed, as `VibeProcess` starts
  its children (#485): the job stands for the group. `STARTF_USESTDHANDLES` with no handle: without
  it, a child of an application whose own output is redirected — a test run — writes there rather
  than to its console. A batch file goes through `BatchFileCommandLine`, as #487 asked. Each
  blocking work has a thread of its own (`DedicatedThreads`): the read of the output, the write
  of the input, the wait for the child.
- **The end of a child on Windows:** the output does not end when the child exits, only when the
  console is closed. The session closes it once the child has exited, from a thread of its own,
  since `ClosePseudoConsole` waits for the host's last frame before Windows 11 24H2, while the
  reader goes on draining the pipe; the session ends when the pipe breaks, every byte handed over
  first, the exit after it, as on the Mac. Back pressure as on the Mac: past 4 MiB handed over and
  not consumed, the reader stops reading until they fall to 1 MiB; the pipe fills, the host waits,
  and the child with it. A resize is `ResizePseudoConsole`: the console tells its programs itself,
  no signal is needed.
- **Stopping on Windows:** the Mac's steps with what Windows has. The console is closed first,
  which sends every program on it `CTRL_CLOSE_EVENT`, a console's hang-up, and lets it leave; after
  the grace period the job is terminated; after two more seconds the outcome is unknown and the
  job stays with the guard. A child stopped so reports its exit code — 1 from the job —, never a
  signal, as a command of `VibeProcess` does (#485), and what it left in its job goes when the
  session ends.
- **What the console changes:** ConPTY does not pass the child's bytes on; it draws its screen as
  VT sequences, and the text is the console's rendering, not the program's: the history replayed
  to a view and what reads text in it (#502 and after) see that rendering. It is also slow: on the
  runner, `type` of a gigabyte file reached the session at about 0.8 MB/s — 984 MB received in the
  test's twenty minutes, the memory of the process grown by 1 MiB meanwhile, and the test stopped
  by its time limit. The Windows step floods a quarter of a gigabyte instead: 268 MB written, 272 MB
  received in 217 s, the memory grown by 2 MiB; Linux floods the
  whole gigabyte, in about a minute, the memory grown by some 23 MiB.
- **Default shell:** `TerminalSpec.loginShell` opens `pwsh.exe` where `Path` finds it, else
  Windows PowerShell, else `ComSpec`, without banner; on Linux `SHELL`, else the account's shell,
  else `/bin/sh`, as a login shell. The Mac's is unchanged. `TerminalEnvironment` adds the keys the
  agents' allow list adds on each platform (#487), matched without regard to case on Windows,
  whose fallback `Path` is the system's folders.
- **Tests:** `VibeTerminalTests` run in a required job on each, but for the host's suites (#502)
  and the Mac's own. `TerminalPortCriteriaTests` run on the three platforms: `/bin/echo` and
  `cmd /c echo` with their output and code, an exit code, a child killed from outside and a session
  killed, each ending at once and leaving no thread of it (`dedicatedThreadCountForTesting`). On
  Windows, `PseudoConsoleSessionTests` stands for the POSIX suites with `cmd.exe` and PowerShell:
  the size PowerShell reads from its console, then after a resize and a redraw, input, initial
  input, a batch file, a whole tree stopped, the supervisor. The flood test runs alone in a step of
  its own, with `VIBE_TERMINAL_OUTPUT_BYTES` set to a gigabyte on Linux and a quarter of one on
  Windows, because it measures the whole
  process's memory (`ProcessMetrics.physicalFootprint`). `VibeAgentsTests`' two suites that launch
  through the supervisor run again on Linux; on Windows their stand-ins are `/bin/sh` scripts, and
  they join `Scripts/ci/windows-skipped-agents-tests.txt` (95 tests, from 90).
- **Output in chunks of a read at most:** the reader coalesces what it reads for 16 ms. A Linux
  pty holds far more than the Mac's, and a shell wrote 264 KB there before the first flush: one
  chunk, one block of the history, which never drops its last block, so the history held it all
  against a 64 KB budget (seen once on the Linux runner). The reader now hands what it coalesced
  over in chunks of 64 KiB at most, on every platform: on the Mac this changes only the size of the
  chunks of such a burst, and bounds its history as it was meant to be.

## Terminal host (#502)

The terminal host of ADR 0017 runs on Windows and Linux: the same server, the same client
(`HostedTerminalSupervisor`), the same frames (`TerminalHostWire`), the same rules — one client,
left running only when asked, gone when idle. What changes is the transport, the check of the peer
and the way the host is started. The Mac's code paths are unchanged.

- **Linux, the transport:** the Mac's Unix socket. `sun_path` holds 108 bytes, there is no
  `SO_NOSIGPIPE` (each write says `MSG_NOSIGNAL`), and the peer's identity is `SO_PEERCRED`. The
  directory is `$XDG_RUNTIME_DIR/vibe-manager/<16 hex digits>/` — private to the user, on a memory
  file system, emptied at logout —; for a launch that did not inherit the variable (SSH, a script),
  `/run/user/<uid>/vibe-manager/` when that folder is the user's and private, so that it finds the
  host a launch from the desktop left; and without either `/tmp/vibe-manager-<uid>/`,
  whose owner and mode are checked (`lstat`: a directory, the user's, nothing for group or others)
  before anything is put in it, since another user could have made it first.
- **Windows, the transport:** a named pipe in byte mode, `\\.\pipe\vibe-manager-<SID>-<32 hex
  digits>-host-v1`, local clients only (`PIPE_REJECT_REMOTE_CLIENTS`), owned by the current user and
  whose access list holds one entry, theirs. The 32 digits are random, drawn once per data
  directory and kept in its host folder (`pipe-name`), inside the user's temporary folder: pipe
  names are public, and a name derived from the folder could be taken first by another user, which
  would refuse the user's host every launch — the Mac's socket sits in a folder nobody else can
  enter, and so, here, does the name. The first instance is created with
  `FILE_FLAG_FIRST_PIPE_INSTANCE`: a name already taken — another host — fails there. The client
  opens it with `SECURITY_IDENTIFICATION`: the host may learn who connects, never act as them. The
  directory beside it (`%TEMP%\vibe-manager\<16 hex digits>\`) keeps the locks. Reads and writes
  are overlapped, each waiting on its own event and on the connection's closing: a pipe handle
  opened for plain I/O would serialise a pending read and a write, and the client could no longer
  type while it waits for output.
- **Names:** the Mac's folder is `vibe-manager`, under the product's new name as before it; the
  pipe and the Linux folder follow it, rather than the ticket's `VibeManager-…`.
- **Locks:** the host's, the owner's and the instance's are `flock` on the Mac and Linux, and
  `LockFileEx` on one byte far past the end of the file on Windows (`RuntimeFileLock`), so that the
  pid the instance lock holds can still be read by the second instance it refuses. The kernel lets
  go of either when its holder dies. `TerminalHostCleanup` uses them on the three platforms.
- **The peer, without a signature:** Windows and Linux builds are not signed (#514 waits for
  SignPath, see [code signing](../code-signing.md)). Each end requires of the other the same user and the same executable
  (`ExecutablePeerVerifier`): `/proc/<pid>/exe` on Linux, `QueryFullProcessImageNameW` on Windows
  (case and slashes ignored). On Linux the peer's process is held through `SO_PEERPIDFD` (Linux 6.5,
  Ubuntu 24.04's kernel is 6.8) while its file is read, and must still be running afterwards, so
  that its number cannot have passed to another process. On an older kernel the process's start
  time is read before and after its file: that narrows the window, it does not close it — a peer
  gone and its number reused before the first read would pass — and only within the same user,
  whom `SO_PEERCRED` gives reliably. On Windows the process is held open while it is looked at,
  and the pipe must still be connected then. A number is not enough on the application's side:
  the server's number is that of the process that created the instance, whose handle may since
  live in another process. The application therefore first requires the pipe object itself to be
  owned by the user and to admit them alone, which nobody else can make it, before it looks at the
  process. The place where the signature
  will be checked, once there is one, is marked in the verifier. What this does not cover, as on
  a Mac's development build signed ad hoc (ADR 0017): a process of the same user can already read
  and write what that user owns, the application's files among them.
- **AppImage:** an AppImage mounts itself at a new folder at each launch (`/tmp/.mount_…`) and
  unmounts it when the program it started exits. A host started from the application's binary in
  that mount would lose its own code when the application quits: the host is started from the
  image itself (`$APPIMAGE --terminal-host …`), and mounts it again for itself. Its file is then
  known by its path inside the image, read from the `APPDIR` the runtime sets (from
  `/proc/<pid>/environ` for the peer). Comparing `$APPIMAGE`'s path, or a hash, as the ticket
  proposed, would refuse the next version run from another image, which its own criterion asks to
  accept; the path inside the image accepts it, and refuses another program, or the same file
  outside any image. Any program of the same user laid out as `<folder>/usr/bin/Polyvibe` with
  `APPDIR=<folder>` passes too: as for a Mac's development build signed ad hoc, which is known by
  its identifier alone, the signature (#514) is what will tell one build from another. Commented
  on #502.
- **Detached:** on Linux through `setsid`, as on the Mac (`POSIX_SPAWN_SETSID`, written out since
  the Glibc module does not declare it), every other descriptor closed
  (`posix_spawn_file_actions_addclosefrom_np`), and a thread collects its exit, Linux's libdispatch
  having no process source. On Windows `DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP`, and
  `CREATE_BREAKAWAY_FROM_JOB` first: a job that does not allow it refuses the whole creation, and the
  host is then started in it, as the best that can be done. Its environment is the system's few
  variables (`SystemRoot`, `TEMP`, `Path`…); every agent gets the one its `TerminalSpec` carries.
- **Stopped on purpose:** Windows sends a windowless process nothing it could catch, at a logout
  as at `TerminateProcess`. The host writes no `stop-requested` there, and the next launch reads
  its end as a crash: the sessions are offered rather than resumed, which ADR 0017 already does for
  a host killed outright. The agents end with it: each runs in the Job Object of its pseudo console
  (#501), which the host holds and which kills them once closed.
- **Side terminals on Windows:** a pseudo console needs no trampoline, and the host offers them.
- **Its crash, said:** what the interface shows comes from the model, unchanged: a session whose
  host died reads `failed(hostStopped)`, or `processOutcomeUnknown` when its agent could not be
  shown to be ours, and the launch after reads the verdicts of ADR 0017. The windows that show them
  and offer to start them again come with the interface tickets (#493 and after).
- **Tests, in the required `VibeTerminalTests` job of each workflow:** on Linux, every suite of the
  host the Mac runs, but Full Disk Access's. `TerminalHostPortTests`, on both: an agent left
  running is found again with its history by the next client; a host killed under its client is
  said to have stopped its agents, and they are gone; a host, and a client, that do not run the
  other's executable are refused while the fixture's own is accepted; another user is refused.
  That user is made by the job: on Linux `useradd`, and the probe runs as them through `setpriv`
  — refused at the socket's folder, and, with the socket opened to everyone, refused by the host on
  `SO_PEERCRED` (and the host by them). On Windows `New-LocalUser` with a password of the moment,
  masked in the log, and the test opens the pipe while impersonating them: `ERROR_ACCESS_DENIED`.
  The pipe's access list is read back, one entry, the user's. Linux also: the next version from
  another AppImage takes the host back — two folders laid out as the runtime mounts an image, with
  their `APPDIR`, not a real AppImage —, the host leads its own session, the runtime folder. Windows
  also: a pipe name cannot be taken twice; the host is out of the test's job when the job allows it.
  On Windows the Mac's host suites stay out (`TerminalHostTests`: their agents are `/bin/sh`
  scripts); the port suite stands for them.
- **Not verified on a real machine:** closing and reopening a real window, a GNOME session (whether
  the scope systemd gives an application started from the desktop stops what it left when its
  window closes: a scope ends once its processes have, and is not stopped by its first one
  exiting, but this was not tried), a real AppImage, a Windows logout. An update that replaces the
  program under its running host is proven in the CI, see "Updates (#515)".

## Terminal view (#503)

The emulator is SwiftTerm's on the three platforms, at the Mac's version (1.20.0, pinned exactly);
each platform draws it with a view of its own. What the views share is `VibeTerminalScreen`,
declared on the three platforms, which imports no interface framework (AppKit on the Mac only,
for the double-click interval). Delivered in steps: this
module first, then the Linux view, then the Windows one.

- **SwiftTerm under Swift 6.4.2:** its build-tool plugin (`SwiftTermBuildInfoGenerator`, which
  writes the commit it was built from) runs under the native build system on both, which the
  workflows already use (#482): on the Windows runner the package builds and its emulator runs;
  under the new build system the generator exits with an error there, as the epic found. On Linux
  it runs under both. No fork: the ticket's first remedy was enough. The manifest outside the Mac
  declares SwiftTerm next to swift-crypto; its Linux manifest names swift-argument-parser, already
  pinned for the Mac.
- **What moved:** the parts of `VibeTerminalUI` that drew nothing — the text a screen reader reads
  (`TerminalAccessibleText`), the replies told from keys (`TerminalReply`, #411), the sentinel of a
  suspended view (`TerminalQuerySentinel`, #248), the timing of a click on a link
  (`TerminalLinkClicks`, #186) — moved by `git mv` with `package` access. `VibeTerminalUI` depends
  on the module and re-exports it; the Mac's code and tests are unchanged, but for the
  double-click interval, which the click timing now reads from AppKit only where AppKit exists
  (500 ms until a view reads the system's elsewhere).
- **What is new, from SwiftTerm's Mac view (`MacTerminalView`, `AppleTerminalView`):** a frame read
  out of the emulator for a view to draw (`TerminalFrame`: each row as runs of cells drawn alike,
  every character placed at its own cell — a CJK character or an emoji covers two whatever width
  the font gives it, a letter and its combining marks one —, the cursor with its shape, hollow
  without the keyboard); the colours (`TerminalPalette`: the emulator's 256, 24-bit colour, reverse
  video swapping the default pair, bold brightening the first eight, dim text halfway to its
  background, underline styles and colours); and `TerminalScreen`, which does around the emulator
  what the Mac's view does: the selection (SwiftTerm's own `SelectionService`: drag, two clicks a
  word, three a line, Shift to extend), the mouse told to a program that follows it or used to
  select (Shift selects anyway), the wheel (reported, arrows on a full-screen program's screen as
  DECSET 1007 asks, or the history), links (SwiftTerm's lookup, OSC 8 and text that reads as an
  address; the one under the pointer underlined across its rows), bracketed pastes, focus reports,
  and the colours a program sets (OSC 10, 11, 12 and 4).
- **Keys:** SwiftTerm's encoder is internal to it and reads AppKit's events, so the module has its
  own (`TerminalKeyEncoder`): xterm's sequences as the Mac's view sends them — application cursor
  keys, modifiers in the parameter, Ctrl's control codes, Alt as Meta, Alt-arrows by word, Page Up
  and Down alone moving the history unless the program reads the cursor keys (on a full-screen
  program's screen too, as on the Mac, where there is none to move) — and kitty's keyboard
  protocol once a program pushes its flags (Claude Code does), gated as SwiftTerm's encoder gates
  it: keys told apart with flag 1 (Alt and Ctrl make a letter a sequence), events, alternates,
  every key, the text. SwiftTerm still answers the program's question about the flags. A press in
  X10 mouse mode is told on its release, as SwiftTerm's Mac view tells it.
- **Platform modifier:** where the Mac uses ⌘ — a link opened at once, a link under a program that
  follows the mouse —, Windows and Linux use Ctrl, as their terminals do; the views pass it.
- **Colours:** the view gives the emulator its default pair, as the Mac's view does; SwiftTerm
  derives the numbered colours past the sixteenth from it (its `base16Lab` strategy) and rebuilds
  them, with those a program set, when the pair changes. Those drawn are therefore read back from
  the emulator — all of them at the start, on a new pair or a reset, one by one after OSC 4.
- **What SwiftTerm keeps to itself:** its numbered colours are asked back the way a program asks
  them (`OSC 4 ; n ; ?`), the answer read rather than sent on — and only when the output read so
  far ends between two sequences and two characters (`TerminalStreamBoundary`), since a question
  put to the parser inside one of the program's would cut it short; the number of lines in the
  buffer is found from the lines it answers for. A click on a shell's prompt (OSC 133) moving the
  cursor, which SwiftTerm's Mac view does, is not ported: SwiftTerm keeps it internal.
- **Throughput:** on the runners, release builds of a probe kept out of this repository (run
  48417121027), SwiftTerm reads 100 MiB of coloured lines in
  1.9 s on Linux (53 MiB/s) and 2.1 s on Windows (48 MiB/s). The tests' flood step feeds 100 MiB
  through `TerminalScreen` in 64 KiB slices, a frame read every sixteen, in the debug build the
  tests run, and logs its rate, its slowest slice and its slowest frame. First runs (PR #736,
  debug): Linux 100 MiB in 71.3 s, slowest slice 55 ms, slowest frame 9 ms; Windows 72.5 s, 114 ms
  and 25 ms. The emulator is the cost, not the frame; a view reading output in slices of 64 KiB
  between frames keeps the window answering, a release build about thirty times faster.
- **Tests:** `VibeTerminalScreenTests` run on the three platforms, in a required job of each
  workflow, with a step of their own for the flood; `VibeTerminalScreen` joins the required builds.

### The Linux view

- **Where:** in the interface proof (`App/VibeManagerWindows`, `Sources/Polyvibe/Terminal`), its
  Terminal panel running the user's shell through `PTYTerminalSession` (#501). The view is
  `LinuxTerminalView`, a `GtkDrawingArea` embedded with SwiftCrossUI's `GtkWidgetRepresentable`;
  `TerminalPanelModel` holds the session and the screen and is what the Windows view will share.
- **Drawing:** Cairo and Pango in the drawing area's function, from `TerminalScreen.frame()`.
  GtkSnapshot was the other choice; Cairo and Pango are what SwiftCrossUI's GTK module already
  links, and draw a frame of 80 × 26 cells in about 7 ms in a debug build. Each character sits at
  its own cell — a CJK character or an emoji over two, centred, a letter and its marks over one —
  and a run of plain ASCII is shaped at once, its pitch set to the cell's by letter spacing.
  Lines and blocks (`─ │ ┌ ┼ █ ▀ ▄`, light and heavy) are drawn as the cell's own, so that they
  meet from row to row whatever the font's line height, as VTE draws them. The cell is the width
  of a digit and the height of a line of `Monospace 11`, rounded to whole pixels at the surface's
  scale — fractional under Wayland (`gdk_surface_get_scale`), so that backgrounds side by side
  leave no seam at 125 %.
- **Theme:** light or dark from the colour GTK gives the widget's text (SwiftCrossUI's colour
  scheme does not follow `GTK_THEME`), the palette's presets as on the Mac.
- **Keys:** GTK's key controller, its result returned (SwiftCrossUI's wrapper drops it, which would
  let Tab move the focus). Text typed with no modifier but Shift goes through the input method
  (`GtkIMMulticontext`: IBus, Fcitx), which composes — shown underlined at the cursor — and commits;
  other keys go to `TerminalKeyEncoder`. Ctrl+Shift+C and Ctrl+Shift+V copy and paste, Shift+Insert
  and the middle button paste, a selection becomes the primary one, as GNOME's and KDE's terminals
  do; Ctrl-click opens a link at once (`TerminalLinkClicks`, now public), with GTK's double-click
  time.
- **Output:** read off the main thread, then handed to it in slices of 64 KiB, for 8 ms at most
  per turn of GLib's main loop at idle priority, below drawing: a flood is drawn as it goes. One
  slice a turn read 8.8 MiB/s on the runner, release, against the emulator's 53. Past 8 MiB
  read and not yet on the screen, the reader waits for the screen, as the Mac's view paces its
  reading by its feeding; the session's stream then buffers, and past its bound reports the bytes
  it lost: the screen starts over from the history, as `TerminalSurface` does on the Mac. The
  flood's measures count those replays.
- **Main loop:** GTK's alone never drains Dispatch's main queue, where the main actor's tasks go on
  Linux (the window has it do so since #497, see "Creating, finding and answering"): nothing in the
  view waits on a `Task` of the main actor. The wait of a plain click on a
  link before it opens is GLib's (`TerminalLinkClicks.schedule`).
- **What CI shows** (`interface-proof.yml`, step « Terminal », artifact `proof-linux`, folder
  `terminal`): the sample (`Scripts/ci/terminal-sample.sh` — styles, 256 and 24-bit colours, wide,
  emoji and combining characters above rulers) under X11 at 100 % and 200 %, light and dark, under
  Weston at 100 % and under sway at 125 % (Weston 13 has no fractional scale); vim and htop; and
  100 MiB read through the panel while a 10 ms tick of the main loop measures its longest pause.
  The screen's text is checked, the background of light and dark, and for the flood that its end
  shows and that the pause stays under a second.
- **Measured on the runner** (release, run 48461227795): a frame of the sample drawn in 3 to 5 ms;
  in the flood, 52 MiB through the screen at 11.5 MiB/s, one replay from the history when the
  stream lost output, the end shown, the main loop's longest pause 29 ms. The window's first
  frame under Weston and sway paused it about 0.45 s, before the terminal's output.
- **Not done here:** the text a screen reader reads — GTK's `GtkAccessibleText` is an interface a
  widget class implements in C — so the view is a labelled terminal with no text yet; the cursor
  does not blink (both done since, #744, below).

### The Windows view

`WindowsTerminalView` (`App/VibeManagerWindows/Sources/Polyvibe/Terminal`) is the proof window's
Terminal panel on Windows, as `LinuxTerminalView` is on Linux; both share the session and the
pacing of the output (`TerminalPanelModel`), the measures of the proof (`ProofTerminal`) and the
box characters (`TerminalBoxDrawing`, in VibeTerminalScreen).

- **Drawing: XAML elements, not Win2D nor Direct2D.** The ticket asked for Win2D or Direct2D. The
  bindings SwiftCrossUI builds on (swift-winui 0.2.2) have neither Win2D nor a `SwapChainPanel`:
  Direct2D would mean a Direct3D device, a swap chain and the panel's native interface, all in COM
  by hand from Swift. XAML's own text is DirectWrite's, composed by the same compositor as the
  rest of the window. Each row is a canvas of text blocks and rectangles, rebuilt only when its
  runs change: plain ASCII side by side is one text block, spaced to the cell's pitch
  (`CharacterSpacing`); any other glyph is a block of its own, centred in its cells; box
  characters, underlines and the cursor are rectangles. The cell is a whole number of the screen's
  pixels at its scale (`XamlRoot.RasterizationScale`), so that rows and columns meet without seams
  at 125 % and 150 %; another monitor, or another scale, measures it again. At most a frame every
  16 ms, every 50 ms in a flood; the rows and their elements are kept and moved (#763, below).
- **Font:** Cascadia Mono, Consolas where it is missing, at 14 device-independent pixels.
- **Theme:** SwiftCrossUI's colour scheme, which follows Windows' theme for applications.
- **Keys:** the virtual key, for what types nothing (`TerminalKeyEvent`'s named keys, the
  modifiers alone); the character Windows then sends, for what types (dead keys and AltGr composed
  by the layout); Ctrl or Alt with a key that types nothing so goes at once, with the key's
  unmodified character on the layout (`ToUnicodeEx`, without changing the keyboard's state). The
  text of an input method or of the emoji panel, which comes with no key of its own, is inserted.
  The character is read from its COM interface: swift-winui makes a Swift `Character` of each
  UTF-16 unit, and fails on half of a surrogate pair. Copy and paste as Windows Terminal has them
  besides Ctrl+C and Ctrl+V, which stay the program's: with Shift, and Ctrl+Insert, Shift+Insert.
  Keys are read before XAML's (`PreviewKeyDown`), and even so XAML's keyboard navigation takes
  Tab, and could take the arrows, before any key event: the view cancels the focus's leaving when
  keyboard navigation causes it, and gives the key to the program (CI showed Tab lost otherwise).
  As on the Mac, Tab and Shift+Tab therefore never leave the terminal; the pointer, or Ctrl+Tab,
  which the view leaves to XAML, does. Windows also keeps Alt+F4, Alt+Space, and Alt with the
  keypad's digits (a character by its code). Ctrl with a letter is the key's Latin letter on any
  layout (Ctrl+C stops on a Cyrillic keyboard, as in Windows Terminal), and Alt with a key goes
  at its key event.
  A link opens only as the Mac allows (`ExternalOpening`): a web page or a mail address, never a
  program, and never a page on another machine (`file://host/…` is a network share on Windows,
  reached with the user's credentials) — on Linux too.
- **Mouse:** as on Linux, with the system's double-click interval (`GetDoubleClickTime`) and three
  lines a notch. The clipboard is Win32's, read and written at once, with no asynchronous
  operation for WinUI's loop to complete.
- **Main loop:** as on Linux, nothing waits on a `Task` of the main actor: the window's
  `DispatcherQueue` runs the output's slices, the frames and the link's wait (timers of the queue).
- **Shell:** Windows PowerShell, as Windows' own terminal opens it, without its banner, in the
  user's folder.
- **Measured on the runner** (release build, run 48524277916, c098d364 — every check green;
  1024 × 768 at 100 %, a 76 × 25 terminal): a frame of the sample is built in 5 to 6 ms (the
  slowest; most take under 2 ms). In the flood, the pseudo console's 108.5 MiB of output for a
  100 MiB file reached the screen at 0.49 MiB/s, in 221 s, with nothing dropped and the window's
  longest pause at 64 ms; earlier runs on the same machine type, before later fixes, ranged from
  0.48 to 0.84 MiB/s. Building frames took 86 s of the 221 (6133 frames, 14 ms each on average,
  28 a second), reading the output 6.7 s; XAML's own layout and rendering of those frames, on
  the same thread, is not counted, so where the rest of the time goes — the pseudo console, or
  XAML — is not measured. A frame rebuilds every row that scrolled: a larger panel costs more per
  frame. Linux reads the same flood at 11.5 MiB/s. That flood's 0.49 MiB/s turned out to be
  `cmd /c type`'s, not the view's (#763, below).
  Not measured here: 150 % and 200 % (the runner's screen is at 100 %, and its scale cannot
  change without a new session); the cell is snapped to the scale's pixels for them.
- **Accessibility:** the text blocks are UI Automation's text elements, which Narrator reads; the
  terminal is labelled. Not `TerminalAccessibleText`'s whole lines yet (#744, below).

### The Windows view's speed (#763)

- **Measured first.** The proof counts what the window does with the output: Swift's frames,
  XAML's own frames (`CompositionTarget.Rendering`/`Rendered`), SwiftTerm's reading, the time the
  screen is behind, the rows rebuilt and the elements made. A flood made in the process
  (`POLYVIBE_PROOF_TERMINAL_SYNTHETIC`) measures the view without the pseudo console, and a drag of
  the window's corner (`POLYVIBE_PROOF_TERMINAL_RESIZE`: 60 steps of 8 px, one every 16 ms, with
  12 000 lines of history) measures the resize.
- **The ticket's flood was `type`'s.** A probe without the app, on the runner (Windows Server 2025,
  conhost 10.0.26100.1): `cmd /c type` of a file writes about 100 bytes at a time and goes through
  the console at about 1 MiB/s, through conhost and through Windows Terminal's OpenConsole alike.
  A program writing 8 KiB at a time gets 9.1 MiB/s through conhost, 53 MiB/s through OpenConsole.
  The proof's flood is now written by the program straight to the console.
- **What changed:** a row keeps its canvas, its text blocks, their runs and its rectangles, and
  sets only the properties that changed; rows that scrolled are moved, not rebuilt
  (`TerminalRowLayout`, VibeTerminalScreen, tested); ASCII goes on across runs and blank cells, so
  that a row is a text block or a few; frames are 50 ms apart while the screen is behind; a resize
  clips at once and changes the grid at most every 100 ms (or four times its last cost), then once
  more at the end.
- **Measured on the runner** (same flood, run 48754549674 before, 48754538744 after): through
  ConPTY 11.41 → 14.00 MiB/s; made in the process 19.77 → 27.80 MiB/s; frames during the flood
  1.7 s (Swift) and 1.2 s (XAML) → 0.1 s and 0.2 s; elements made 42 871 → 38; resize's longest
  step 45 → 33 ms, rows rebuilt 183 → 14. The ticket's ×5 is not reached: what is left is the
  system's pseudo console and SwiftTerm's reading (3.1 to 3.5 s per 100 MiB), not the view.
  Shipping OpenConsole with `conpty.dll` (NuGet Microsoft.Windows.Console.ConPTY, MIT) would be the
  next step, a packaging choice outside the view. CI fails if the flood's frames take 1.5 s or
  more, if it makes 1000 elements or more, or if the flood made in the process falls under
  8 MiB/s.
- **Scale:** the runner's 1024 × 768 screen goes no further than 125 %: the sample is drawn right
  there; 150 % and 200 %, and how a resize feels, remain to be seen on a real machine.

### The cursor's blinking (#744)

- **As on the Mac:** SwiftTerm's Mac view blinks the cursor while the program asks for it (a
  blinking style, SwiftTerm's default; `DECSCUSR` 2, 4 or 6 makes it steady) and the view holds
  the keyboard; without it the cursor is hollow and steady. `TerminalCursorBlink`
  (VibeTerminalScreen, tested on the three platforms) does the same for the Windows and Linux
  views; the Mac keeps SwiftTerm's.
- **The system's rhythm:** Windows' `GetCaretBlinkTime`, each phase (`INFINITE`: steady), with no
  timeout, as Windows Terminal blinks; GTK's `gtk-cursor-blink`, `gtk-cursor-blink-time` (shown
  two thirds of it, hidden one, as GTK's text) and `gtk-cursor-blink-timeout` (steady after that
  many seconds without moving, as GTK's text fields; the Mac has none, GTK's setting is the
  system's). Read each time the blinking starts over, so a change in the settings is followed.
  The cursor shows, and starts over, when it moves or changes shape and when a key is typed.
- **Without drawing the screen again:** on Windows the cursor is a layer of its own, shown or
  hidden by its opacity. GTK draws a drawing area whole: the Linux view keeps the screen it drew
  last, without its cursor, as Cairo's recorded commands, and a change of phase replays them and
  draws the cursor alone — no frame read from the emulator, no text shaped. The proof's measures
  count the phases and the slowest of those drawings.
  Measured on the runners: the Linux flood went from 15.1 to 14.6 MiB/s (each full frame is
  recorded, then replayed), Windows' is unchanged (0.49 MiB/s).
- **The window in the background:** the Mac's view holds the keyboard only in the key window.
  GTK 4 tells the view's focus controller when its window loses activation; XAML keeps its focus
  and says nothing, so the Windows view looks at `GetActiveWindow` twice a second while XAML's
  focus is in it: in an inactive window the cursor is hollow and steady, as on the Mac.

### The terminal's text for Orca (#744)

- **What Orca reads:** `TerminalAccessibleText`, VoiceOver's on the Mac — the history then the
  screen, one line per row, the caret at the cursor. GTK's `GtkAccessibleText` (GTK 4.14, the
  runner's and Ubuntu 24.04's) is an interface a GObject class implements in C: a small C target
  (`CTerminalAccessible`, Linux only, GTK's flags from pkg-config through `CPolyvibeGtk`) declares
  a final subclass of `GtkDrawingArea` with the role of a terminal that implements it over a copy
  of the text; the view is created from it and Swift gives it the changes. Its header passes the
  widget as an opaque pointer, so that Swift does not see GTK's types from two modules.
- **Told, not asked:** VoiceOver asks the Mac's view for its text; AT-SPI is told of each change.
  `TerminalAccessibleMirror` (VibeTerminalScreen, tested on the three platforms) reads the text
  again once the screen has been quiet for 100 ms, or two seconds after the first change while
  output keeps coming (the Mac reads it at most once a second, when VoiceOver asks; GTK is told
  whether a screen reader listens or not), and gives the view the edits from the text told last:
  history the emulator dropped from the top is a removal there, the rest one replacement between
  what the two texts share at their start and at their end — output appended is an insertion at
  the end, which Orca speaks as new text in a terminal. Offsets count Unicode scalars, GTK's
  characters. Then the caret.
- **Granularities:** a character; a word to the next one's start; a line with its newline, as a
  text view reports it; a terminal's sentences and paragraphs are its lines. No attributes, no
  selection (the Mac reports none either).
- **What CI shows** (`interface-proof.yml`, step « Terminal », run `x11-a11y`): a client over
  AT-SPI (`Scripts/ci/atspi-terminal.py`, PyGObject's Atspi, the requests and events Orca uses)
  finds the terminal by its role, listens to `object:text-changed:insert` while the shell writes a
  line six seconds after its start, then reads the text, the caret and the caret's line
  (`GetStringAtOffset`, line). The check fails if the line written is not told as inserted, or
  not in the text, or if the caret is not within its line.
- **Not verified:** Orca itself speaking: a runner has no speech; what Orca does with the events
  and the text is the AT-SPI contract the client checks.
- **Its cost in a flood:** read every 500 ms, the mirror took the Linux flood from 15.1 to
  8.2 MiB/s on the runner — the whole history read, and nearly all of it told over D-Bus, each
  time. Hence the wait for quiet and the two seconds: with them, 10.8 MiB/s and a longest
  pause of the main loop of 0.085 s (0.028 s without the mirror), on the same runner.

### The terminal's text for Narrator (#744)

- **Narrator could not use the window, whatever the peer** (until #756, below): any client of
  UI Automation that walks the window killed it (moreSwift/swift-cross-ui#787, above; followed here by #756). Its cause, the multi-threaded
  apartment, is swift-winui's `SwiftApplication.main()`: a single-threaded apartment set up
  before it makes its `RoInitialize` fail with `RPC_E_CHANGED_MODE`, which it turns into
  `fatalError`. Until #756 the ticket's « Narrator reads » was therefore not reachable; the text
  was written as the Mac's and verified as near as CI could. Since #756 the application answers
  swift-winui's call itself and the text is read from outside the process (below). Measured on the runner with the terminal's window too: asking for
  the focused element leaves it alive but sees only an empty pane; the walk of its descendants
  fails with `E_UNEXPECTED` and the window dies with `0xC0000005`.
- **The peer:** the terminal's control (`TerminalRootControl`, a `ContentControl`) makes its own
  automation peer. swift-winui projects neither `FrameworkElementAutomationPeer` nor the text
  pattern's interfaces: the peer is a plain `AutomationPeer` that asks XAML's own peer for the
  control what it knows — its place, its parent, the keyboard —, has the control type Windows
  Terminal's has (text) and no children (the rows' text blocks are not read one by one any more). XAML's
  peer, asked from one of its own methods, can ask this one again: a question asked again on the
  same thread is answered with a default, not passed on (unguarded, the stack overflowed,
  `0xC00000FD`, on the runner). XAML also asks the control for its peer again and again: the
  peer made is given again as it is, XAML's own made only once, and the text pattern does not ask
  XAML for the peer's element while it is already asking (each, unguarded, looped on the
  runner).
- **The text pattern, in C:** `CTerminalUIA` writes WinUI's `ITextProvider` and
  `ITextRangeProvider` as COM objects over a copy of `TerminalAccessibleText` (now public; its
  offsets are UTF-16, as UI Automation's): the document, one selection — the caret, degenerate —,
  the lines shown, ranges by character, word, line (a paragraph is a line, a page the document),
  text search; no attributes nor bounding rectangles. Their vtables are declared in the file, as
  swift-winui's C headers declare them, rather than taken from swift-winui's `CWinRT`, which would
  have made the application's manifest depend on swift-winui itself. Their IIDs are WinUI's;
  CI checks the first against XAML's own text pattern. A lock guards the text: UI Automation
  calls from its own threads.
- **Changes:** `TerminalAccessibleMirror`, as on Linux, once a client made the peer: the text
  given to the pattern, `TextPatternOnTextChanged` and `…TextSelectionChanged` raised, and what a
  program wrote announced with `RaiseNotificationEvent` as Windows Terminal announces its output —
  but the text already there when the peer is made (a first look is not news), and the echo of
  the keys just typed, which Narrator speaks as the keys. Ranges are written under the text's
  lock held exclusively.
- **What CI shows** (`interface-proof.yml`, step « Terminal »): run `windows-uia`, in the process,
  the text pattern asked of the peer through XAML and read through its COM interfaces, the
  document and the caret's line — which must be the line the Mac's text has at the cursor, empty
  after a last newline —, while the shell writes a line, which must be announced; the IIDs of
  the pattern and of its ranges answered by a text block's (out of the tree, selectable, then in
  the tree: the first that gives one). Run `windows-uia-client`, a client of UI Automation
  outside the process asking only for the element with the keyboard and its text pattern, as
  Narrator first does, reported as a warning whatever happens (#787) — a check since #756.
- **Not verified:** Narrator itself; a client outside the process reading the text, as long as
  #787 killed the window (read since #756).

### UI Automation without killing the window (#756)

**Measured** on the runner (`interface-proof.yml`, step « UI Automation client »,
`Scripts/ci/uia-probe-windows.ps1`): the proof executable launched once per request, a client in
Windows PowerShell 5.1 outside the process making one request, three windows (a text and a
button alone; the proof window, with its list, scroll views and text field; the same with its
terminal), in swift-winui's apartment (MTA) and in the single-threaded one (STA).

| Request (MTA, as swift-winui starts it) | Text and button | Proof window | With the terminal |
|---|---|---|---|
| `FromHandle`, the focused element, the window's children | alive (1 element: an empty pane) | alive | alive |
| `FromPoint` at the window's centre | **dies**, `0xC000027B` | **dies**, `0xC000027B` | **dies**, `0xC000027B` |
| The descendants (`FindAll`), the terminal's text | alive (1 element) | **dies**, `0xC0000005` | **dies**, `0xC0000005` |

- **Where:** the dumps, read by cdb, put the fault on a thread of `uiautomationcore.dll`'s own
  (`OverlappedIOManager::IoThreadProc` → `ProcessIncomingRequest` →
  `InvokeElementMethodOnCorrectContext_Callback`) calling XAML directly, while the main thread
  waits in `GetMessageW`: the walk faults in `DXamlCore::GetPeer` (a read at `0x80`, offset
  `0xf59da` of `Microsoft.UI.Xaml.dll` 3.1.5, #787's), the point in
  `CXamlIslandRoot::GetScreenOffset` (`FailFastWithStowedExceptions`). In the multi-threaded
  apartment the « correct context » of a call is any thread; XAML expects its own.
- **Who it touches.** Measured: any client of UI Automation outside the process, not a screen
  reader only, and a request as plain as the element under a point; without a client the window
  ran as before. *Supposed, not measured* (no runner runs them): that Narrator (its mouse and
  touch reading, its scan of the window), voice access (its labels on the controls), the
  magnifier following the focus, Inspect, password managers and test tools make these requests,
  and so would have killed the window on an ordinary machine; and that the touch keyboard, which
  asks for the focused element, would not have.
- **The application's own apartment.** swift-winui 0.2.2 asks for the multi-threaded apartment in
  `SwiftApplication.main()` (since moreSwift/swift-winui@ef1550f), which WinUIBackend calls; no
  newer swift-winui or SwiftCrossUI changes that, and neither has an option for it. The
  application answers that one call itself: `CWinUIApartment` points the executable's import slot
  of `RoInitialize` (swift-winui is linked into it) at a function that asks for the
  single-threaded apartment, on the main thread, before WinUI starts; should the thread already
  be in the other apartment (`RPC_E_CHANGED_MODE`, ef1550f's error), it asks for what
  swift-winui asked, as before. Measured: the main thread had no apartment at the launch
  (`CO_E_NOTINITIALIZED`), one slot was changed, the single-threaded `RoInitialize` succeeded
  and the window's thread is the main STA.
- **In the single-threaded apartment** every request above leaves the three windows alive: the
  walk finds 5 elements in the small window, about 1,620 in the proof window (its text blocks,
  list items, buttons), and the terminal's element (`PolyvibeTerminal`, text), whose text
  pattern gives the shell's output (#744's peer, read from outside the process at last). The
  whole walk of the proof window takes about 32 s: each element is a call into the window's
  thread; a screen reader asks for what it shows, not the whole tree.
- **A second instance.** WinUIBackend hands a second launch's activation to the first and waits
  for it on the main thread with a semaphore. Measured: in the single-threaded apartment that
  wait never ends (the second process stays, without a window); in the multi-threaded one it
  quits at once. *Supposed:* the completion handler, not agile, is sent back to the blocked
  thread. So a launch that finds another running (a named mutex, `Local\Polyvibe-first-instance-…`,
  taken before WinUI starts) keeps the multi-threaded apartment: it shows no window, hands its
  activation and quits, as before. Two launches at the same instant may still leave the window
  to the one that kept the multi-threaded apartment, as before #756. So may a relaunch while
  the previous process is still ending (its mutex goes only with its last handle). A mutex that
  cannot be created (an elevated instance's, `ERROR_ACCESS_DENIED`) counts as another instance.
- **Other waits of the same kind (not measured).** WinUIBackend's `openExternalURL` waits the
  same way, on the main thread, for `Launcher.launchUriAsync`. If the supposition above holds, a
  SwiftCrossUI `Link` or `OpenURLAction` would freeze the window in the single-threaded
  apartment. Nothing in `Polyvibe` calls it today; whoever wires `openURL` on Windows opens the
  address with `ShellExecuteW` instead, or first adds a probe for it to the step below.
- **CI:** the step fails the job if, in the application's apartment, a request kills a window, is
  not answered, answers with another process's element (the focused element, the point), the
  main thread of the proof and terminal windows is not the main STA (the small window does not
  log it), the terminal's text is not read, or a second instance does not quit; the multi-threaded runs are kept as measures, to see whether
  swift-winui ever changes. `windows-uia-client` (step « Terminal ») is a check too.
  `POLYVIBE_APARTMENT=mta` launches the window as swift-winui starts it.
- **Upstream:** the lasting fix belongs in swift-winui (`.single`, with ef1550f's case kept);
  the redirection is removed once a version with it is pinned. Nothing was reported or proposed
  upstream from here.
- **Not verified:** Narrator, voice access and the touch keyboard themselves, on a real machine.

## Shell inspector (#504)

A side terminal's title and its "busy" state come from a `ShellProcessInspector`, which reads the
shell from the system rather than from the terminal: the folder it is in, and the command it runs.
The Mac's `DarwinShellProcessInspector` is unchanged; `CommandTitle`, which turns a command line
into a tab's title, moved to a file of its own, shared, the Mac's behaviour with it. The drawer
(`SessionTerminals`) and its assembly give the inspector to the drawer: see "Side terminals (#504)".

- **Linux:** `LinuxShellProcessInspector`, the Mac's reading through `/proc`. The folder is the link
  `/proc/<pid>/cwd` (a folder since removed, `… (deleted)`, says nothing); the shell runs a
  command when its terminal's foreground group (`tpgid`, field 8 of `/proc/<pid>/stat`) is not
  its own (`pgrp`, field 5), and the command is that group's leader's `/proc/<pid>/cmdline`, else
  its `comm`.
- **Windows:** `WindowsShellProcessInspector`. The ticket's Toolhelp32 finds the command, not the
  folder, and Windows has neither a terminal's foreground group nor a call that gives another
  process's folder or command line. What follows the Mac most closely:
  - *Command:* the shell's newest child alive in a Toolhelp snapshot, a console's own host
    (`conhost.exe`, `OpenConsole.exe`) left out, and so is a process older than the shell, whose
    parent's number the shell took, and so is a child younger than a second: the programs a prompt
    runs to draw itself (`starship`, `oh-my-posh`, posh-git's `git`) would otherwise make the tab
    say "busy" between two commands, and a command reads as running a second late, where the Mac
    reads it at once. Two more differences with the Mac: a job the shell left in the
    background (`start /b`, `Start-Job`) or a window it opened (`notepad`) reads as a command
    running, since Windows does not say which child the shell waits for; and what PowerShell runs
    in its own process (`Start-Sleep`, a script's cmdlets) reads as no command.
  - *Folder and command line:* read from the process's memory, as `ProcessArguments`' note above
    said they would have to be: `NtQueryInformationProcess` (found by name in `ntdll.dll`) gives the
    address of its process environment block, which points to its `RTL_USER_PROCESS_PARAMETERS`,
    whose `CurrentDirectory` and `CommandLine` are read with `ReadProcessMemory`. Neither structure
    is documented beyond its first fields; the offsets are those 64-bit Windows has kept since XP,
    and a 32-bit process under WOW64 is read in its own 32-bit block, where its folder is kept.
    The process does not stop while it is read: the folder is read twice, and two reads that
    differ (a `cd` in between) say nothing until the next inspection. An elevated or protected
    process cannot be read by one that is not: its folder and command line are then unknown, and
    a command reads as the name of its file.
    The command line is split as Windows splits it (`CommandLineToArgvW`), and the program's name
    is left without its folder nor `.exe` (npm's `npm-cli.js`, which `npm.cmd` runs, is `npm`, as
    the Mac shows it); PowerShell starts a program by its path, so a command
    it runs reads as the file is named (`PING -n 300 127.0.0.1`). The reader stays in
    `VibeTerminal`; coordination, when ported, can move it next to `ProcessArguments`.
  - *PowerShell's folder:* `cd` in PowerShell moves its location, never its process's folder, so
    the inspector would have kept reading the folder the shell started in — PowerShell is the
    default shell. `DefaultShell.windows` starts PowerShell with `-NoExit -Command` and a prompt
    hook (`DefaultShell.powerShellPromptHook`) run after the profile: at each prompt, the prompt
    the profile set is drawn first — it still reads the last command's `$?`, as starship and
    oh-my-posh do — then the process's folder follows the location when it is a folder of the
    file system, and the prompt's text is returned. Outside the full language mode (Constrained
    Language) the folder is left as it was, without an error. The hook is plain text on one line,
    with no double quote: `-EncodedCommand` would have spared the quoting, but security tools
    (Defender's attack surface reduction, AMSI) watch for it. Its limits: the folder is read as of
    the last prompt (`cd x; npm run dev` on one line shows the old folder until the next prompt);
    a prompt defined again later (`. $PROFILE`, `oh-my-posh init pwsh | iex` typed by hand) drops
    the hook, and the folder stays where it was; and, as with `cmd.exe`, a folder the shell is in
    cannot be removed or renamed by another program until the shell leaves it and draws its
    prompt — PowerShell held its starting folder alone before. OSC 7, which the drawer also
    reads, would need the same hook in the prompt, and would not reach the inspector. `cmd.exe`
    moves its process's folder itself.
- **Tests:** `PortedShellProcessInspectorTests`, in `VibeTerminalTests`, in the required terminal
  jobs of `linux.yml` and `windows.yml`, start real shells through `PTYTerminalSupervisor`: `bash`
  on Linux; `cmd.exe`, the 32-bit `cmd.exe` of `SysWOW64`, Windows PowerShell and `pwsh` (where the
  runner has it) with their hook on Windows. Each moves to a new folder, runs a long command
  (`sleep 300`, `ping -n 300 127.0.0.1`), is stopped with ⌃C well before its end, and must read
  the folder, the command, then none; a stopped shell reads nothing. The Mac keeps
  `ShellProcessInspectorTests`.
- **⌃C and the runner:** on the Windows runner, ⌃C written to the pseudo console stopped no
  command, in any of the four shells: whether a process ignores Ctrl+C is passed down to the
  processes it starts, and the test process ignored it, as its runner started it. Once the test
  stops ignoring it (`SetConsoleCtrlHandler(NULL, FALSE)`) ⌃C stops `ping` in all four (run
  48625327295). An application started from the desktop does not ignore Ctrl+C; one started from
  a process that does (a script, a service) would give its terminals the same deafness. The
  terminal session (#501) could clear it before it starts a shell; not done here, as not measured
  in the application.

## Application shell (#493)

The Windows and Linux application composes the real models, as `App/VibeManagerApp` and
`VibeComposition` do on the Mac, in the executable of `App/VibeManagerWindows`.

- **Reading a terminal without a view:** the launcher reads an agent's screen before it types an
  answer (#273), and Read Last Output reads its last lines, through `TerminalScreenReading`. Its
  SwiftTerm implementation — `TerminalText`, `TerminalScreenFollower` and `.swiftTerm` — used no
  AppKit but lived in `VibeTerminalUI`, the Mac's views. It moves, unchanged, to
  `VibeTerminalReading`, which builds on the three platforms; `VibeTerminalUI` re-exports it, so
  the Mac's callers do not change. `drawnThrough` and `longestFrame` become `package`, for the
  tests that reached them through `@testable`. `SynchronizedFrameReplayTests` and
  `TerminalScreenReplayTests` move with it and run in the terminal screen jobs of `linux.yml` and
  `windows.yml`; `TerminalTextTests`, which reads the Mac's view, stays.
- **The composition:** `VibeDesktopComposition`, declared outside the Mac only, is what
  `VibeComposition` is on the Mac: `DesktopEnvironment` composes `AppModel` from the same stores
  in the same files — the data folder of #488, or `VIBE_DATA_DIRECTORY` when it is an absolute
  path of the system (`C:\…` on Windows, which the Mac's test for a leading `/` would refuse) —, a
  terminal host started from the executable (`--terminal-host`, #502), the launcher, the side
  terminals with the shell inspector of each system (#504), the journal on inotify or
  `ReadDirectoryChangesW`, the usage, and the permissions, which outside the Mac grant Full Disk
  Access at once (#488). `AppModelPlatform.desktop(DesktopHooks)` takes what the window gives —
  bringing it forward, an error, the clipboard, the file manager, a beep —; until the views of
  later tickets exist it says what it lacks rather than pretending: no text field gives its undo,
  every symbol counts as drawable (a palette loses none), project icons stay PNG data, and Read Last
  Output reads the terminal, the conversation's Markdown coming with #495. The window does not
  give its hooks yet: an error is not shown, an address not opened, a beep not played, and the
  application counts as always active — each comes with the view that needs it, the menus first
  (#493: opening an address). The web view is composed since #506 (see Web view). Not composed yet,
  each with its own ticket: the extra accounts and the endpoints
  (`AgentAccountCatalog`, the account fallback and the gateway's adapter live in the Mac's
  composition), the automatic archive's
  reports, the resume after a quota and the onboarding
  (in memory: their sheets are not ported, #494 to #499), the import of the agents' own
  conversations (#693), the collection of diagnostics and the report of interactions that fail,
  the companion (#512), and
  the Mac's hang detector and memory sampler. Sessions resume at launch as on the Mac (a clean quit,
  or agents left running, brings them back): the agents run in the host, which keeps them whether a
  view shows them or not, and closing the window stops them or leaves them as the Mac would.
- **Observing the models:** SwiftCrossUI tracks its own observable objects, through a polyfill of
  Observation of its own (`ObservationPolyfillCore`), which does not see a change to an
  `@Observable` model of Swift's Observation, as `AppModel` is. `ModelMirror` reads a value under
  Swift's `withObservationTracking`, reads it again on the main actor after each change, and
  publishes it to SwiftCrossUI only when it differs: a view observes exactly what it shows, as the
  proof's measures ask (#491).
- **One executable:** `PolyvibeEntry` is the terminal host when given `--terminal-host`, a side
  terminal's shell on Linux when given `--terminal-exec`, the proof window of #491 when given
  `--proof` or a `POLYVIBE_PROOF_` variable (the interface proof's runs set them), and Polyvibe
  otherwise; `--measure`, the proof's measure, opens the proof window too.
- **The window's place:** kept in `window.json` in the data folder (`FileWindowFrameStore`), written
  as the window closes. On Windows, the placement Windows itself keeps — the normal rectangle in
  pixels of the work area, and whether the window is maximized — read by `GetWindowPlacement` and
  put back by `SetWindowPlacement`, which brings a rectangle left on a screen that is gone back
  onto one that is there. On Linux, the size only, and whether the window is maximized: GTK 4 has
  no call that places a window, under X11 as under Wayland (`gtk_window_move` is gone), so the
  ticket's "only under Wayland" holds on both; GTK's default size, which it keeps up to date as the
  window is resized, read at `close-request`, as GNOME's applications keep theirs. The selection is
  the model's own (`WorkspaceLayoutController`, in the user defaults of swift-corelibs-foundation).
- **Closing the window quits, as the Mac quits:** the one window closing is the application
  quitting, as on Windows and GNOME. The close is held back (`AppWindow.Closing` cancelled;
  `close-request` answering `TRUE`), the place is kept, then `DesktopEnvironment.shutdown` runs
  in the order of `AppEnvironment.shutdown` — the layout's pending save written, the activity, the
  side terminals, the runtime document told the quit was clean, the host told whether its agents go
  on — and the process ends, after six seconds at most, the Mac's deadline. Whether the agents go
  on is the Mac's decision: none in the host, nothing to keep; otherwise the quit preference, and
  for "Ask" its question, asked before anything is stopped: Keep Running, Stop All, or Cancel, which
  keeps the window open; "Don't ask again" writes the preference. The File menu's Quit (Ctrl+Shift+Q,
  the Mac's ⌘Q) does what closing the window does. The question on notes not written comes after it.
- **The window's questions:** `WindowQuestions` (`VibeDesktopComposition`) words, from what `AppModel`
  holds, every question the Mac's window asks before a session is closed, archived or moved, on one
  session or several, and what a command could not do; one at a time, since WinUI shows one dialog.
  They are native dialogs, not SwiftCrossUI's alerts, which have no message and no box: a
  `ContentDialog`; a modal `GtkMessageDialog` in C (`question.c`), `GtkAlertDialog` having no
  room for "Don't ask again". Return is Cancel, except for the quit, whose Mac default is Keep
  Running. On Windows, a question asked while another dialog is open waits for it, tried again
  every 200 ms. The settings' "cannot be undone" questions (`SettingsQuestion`) use the same
  dialogs, over their own window. SwiftCrossUI's `alert` is not to be used with fewer than three
  buttons: left by Escape on Windows, it answers for the third and ends the application; on Linux
  Escape closes it unanswered and it never opens again.
- **Checked on real machines:** `Scripts/ci/shell-windows.ps1` and `Scripts/ci/shell-linux.sh`, in
  `interface-proof.yml`, launch the packaged executable twice on a copy of the session file a Mac
  wrote (#488): the sessions are shown, the window is moved and resized (`MoveWindow`; sway's
  `resize`), closed as a desktop closes it (`WM_CLOSE`; `xdg_toplevel.close`), and the second
  launch must open it where and as large as it was left (Linux: as large), and read back the
  selection the first process kept; each close must have stopped the models before the process
  ended. `POLYVIBE_SHELL_REPORT` has the application write what it showed for those checks — the
  sessions the sidebar lists, in its order — the one its shortcuts number and walk —, not the
  model's — and nothing without it. The fixture has one
  session not archived, so no other can be picked on screen: that a selection changed just before
  the quit is kept is checked by `DesktopEnvironmentTests`, which selects and shuts down at once.
- **One application per data folder:** the Mac's lock (`ApplicationInstanceLock`, #436), taken by
  `SingleInstance` before anything is composed; a second launch on the same data leaves without a
  word, and brings the first one's window forward — what launching an open application does on
  Windows, GNOME and KDE, where the Mac shows an alert first. On Windows, the holder's top-level
  window is found by its process (`EnumWindows`), restored if minimized, and put in the foreground
  (`SetForegroundWindow`, which Windows grants a process just started by the one in the
  foreground). On Linux, GTK's application takes Polyvibe's identifier, `com.hadrienl.VibeManager`
  — SwiftCrossUI would take it from Swift Bundler's metadata, or a placeholder —, and a copy on a
  folder of its own (`VIBE_DATA_DIRECTORY`) one of that folder's
  (`com.hadrienl.VibeManager.Isolated.d<FNV-1a of the path>`), so that copies on different data
  run side by side as the lock lets them. The second launch registers the identifier on the
  session bus, finds the first there, and hands it its activation with the launch's token
  (`XDG_ACTIVATION_TOKEN`), as GNOME and KDE launch an application already open; the first
  presents its window, which Wayland lets come forward with that token — GTK reads it from its
  display, which the second launch opens without a window (`gtk_init_check`), and the second launch
  is a launcher only (`G_APPLICATION_IS_LAUNCHER`), never taking the name in the instant the first
  has the lock but not yet the name. The CI counts the activations; that the token raises the
  window under Mutter or KWin is left to a real machine. SwiftCrossUI opens a
  window on the first `activate` only: the shell presents it on each. The lock stays the rule
  where there is no session bus: the second launch then leaves without reaching the first.
- **One decision at Windows' start:** three mechanisms met there — the lock above, WinUIBackend's
  own single instance (`AppInstance.findOrRegisterForKey` on the process's name, which hands a
  second launch's activation to the first), and the named mutex of #756, which keeps a second
  instance out of the single-threaded apartment because that hand-over never ends there. The lock
  decides, before WinUI: a second launch on the same data brings the first forward and quits
  without starting WinUI; the process that holds it names itself after its data folder's
  identifier (`ProcessInfo.processName`), the key WinUIBackend registers, so WinUI finds no other
  instance and never redirects. A copy on a folder of its own runs beside the first, as on the
  Mac, and every process that reaches WinUI is the first on its data, so the single-threaded
  apartment of #756 applies to it without a hand-over to fear. The name is set whatever the
  lock answered, a lock that could not be checked included. Foundation reads it too — the URL
  cache's folder, the default User-Agent —, which nothing of Polyvibe relies on.
  `PolyvibeEntry.main()` calls `WinUIApartment.choose()` once, after `SingleInstance.claim()`
  and before WinUI starts: its mutex, keyed on the process's name, is then per data folder too,
  and the application, not only the proof, runs in the single-threaded apartment. The proof
  takes the same call before its own start, under the executable's name. CI: the window reports
  `MainSTA`, survives a UI Automation client walking its whole tree, and a copy on another data
  folder opens its own window.
- **Menus and shortcuts:** `DesktopMenus` is the Mac's menu bar (`VibeManagerApp`'s commands)
  written once for Windows and Linux: the same items, conditions and calls on `AppModel`, read again
  under observation whenever they change. Windows draws it as WinUI's `MenuBar` under the title bar,
  as Notepad does, and GNOME as the main menu at the end of the header bar (F10), each item an
  application action (`app.<id>`). SwiftCrossUI's own menus are not used: they take no shortcut,
  and GTK's is a menu bar. An item whose effect a part not yet ported would draw — a dialog, the
  conversation, the web view — is not shown, rather than changing the model invisibly; each ticket
  that ports a part declares it (`DesktopSurfaces`), and its items appear. Settings came with #499, the
  updates with #515. Not carried over: About, Close Window (Alt+F4 and the title bar's
  button), Quit (with the closing rules), and Archive Reports.
- **The shortcuts, against the ticket's ⌘→Ctrl, ⌥→Alt:** on the Mac ⌘ never reaches a terminal, and
  that is what the mapping keeps. Ctrl with a letter is the terminal's and the agent's (Ctrl+W
  deletes a word, Ctrl+R searches, Ctrl+O, Ctrl+T, Ctrl+B are Claude Code's); Ctrl+Alt is AltGr on
  Windows, which types `{`, `[`, `@` or `ą` on European keyboards, and Ctrl+Alt+T or
  Ctrl+Alt+arrows are GNOME's. So the Mac's ⌘ is **Ctrl+Shift**, as in Windows Terminal, GNOME
  Terminal and Konsole, and ⌥⌘ or ⇧⌘ is **Alt+Shift**; Ctrl+Shift+C and V stay the terminal's copy
  and paste, Ctrl+Shift+U GTK's Unicode entry. A key a terminal receives alone is not taken for the
  whole window either, Windows' or GNOME's conventions though it be: F1, F2, F5, F6 are htop's and
  mc's, Ctrl+PgUp vim's, Alt+arrows the shell's words, Ctrl+Tab the way a keyboard leaves a
  terminal. Every shortcut of the window is Ctrl+Shift or Alt+Shift with a key, but Ctrl with a
  digit and the zoom (Ctrl+=, Ctrl+-, Ctrl+0), which terminal emulators take for themselves too.
  A browser's keys (F5, Alt+Left, Alt+Right, Ctrl+Tab) are the web view's, applying only while it
  has the focus: the menu writes them, the web view hears them (`DesktopMenus.webShortcuts`, #506). The tests
  check every item's shortcut against this table, against what the system keeps
  (`DesktopShortcut.isReserved`: Ctrl+Alt, Alt+Tab, Alt+F4, F10…) and against what a terminal
  would receive (`reachesTerminal`).

  | Mac | Command | Windows and Linux |
  |---|---|---|
  | ⌘N / ⇧⌘N | New Session / from Template | Ctrl+Shift+N / Alt+Shift+N |
  | ⌘W / ⇧⌘W | Close (terminal, tab) / Close Session | Ctrl+Shift+W / Alt+Shift+W |
  | ⌘P | Open Quickly | Ctrl+Shift+P |
  | ⌘O | Attach Files | Ctrl+Shift+O |
  | ⌥⇧⌘C | Copy as Markdown | Alt+Shift+C |
  | ⌘+ ⌘- ⌘0 | Zoom In, Out, Actual Size | Ctrl+= (and Ctrl++), Ctrl+-, Ctrl+0 |
  | ⌥⌘0 | Show/Hide Sidebar | Alt+Shift+0 |
  | ⌥⌘B | Show/Hide Web View | Alt+Shift+B |
  | ⌥⌘N | Edit Notes | Ctrl+Shift+D (Alt+Shift+N is the template's) |
  | ⌥⌘T | Show Terminal/Conversation | Alt+Shift+T |
  | ⌘J | Show/Hide Terminals | Ctrl+Shift+J |
  | ⌘T | New Terminal / New Tab | Ctrl+Shift+T |
  | ⌥⌘↓ / ⌥⌘↑ | Next / Previous Session | Alt+Shift+Down / Alt+Shift+Up |
  | ⌘B | Toggle Bookmark | Ctrl+Shift+B |
  | ⌥⌘J / ⌥⌘K | Next / Previous Moment | Alt+Shift+J / Alt+Shift+K |
  | ⌃⌘↑ / ⌃⌘↓ | Move Up / Down | Ctrl+Shift+PgUp / Ctrl+Shift+PgDn, as tabs are moved |
  | ⌘1…⌘9 | Session 1…9 | Ctrl+1…Ctrl+9 |
  | ⌃⌘G | Group Sessions by Folder | Ctrl+Shift+G |
  | ⌃⌥⌘← / ⌃⌥⌘→ | Collapse / Expand Group | Alt+Shift+- / Alt+Shift+=, as a tree's − and + |
  | ⌥⌘→ / ⌥⌘← | Next / Previous Column | Alt+Shift+Right / Alt+Shift+Left |
  | ⌥⌘1 ⌥⌘2 ⌥⌘4 ⌥⌘5 | Focus Sidebar, Session, Web View, Side Terminals | Alt+Shift+1, 2, 4, 5 |
  | ⌥⌘A | Show Archived Sessions | Ctrl+Shift+H (Alt+Shift+A is Unarchive's) |
  | ⌥⌘P | Focus Pending Requests | Alt+Shift+P |
  | ⌃⌥⌘O | Read Last Output | Alt+Shift+O |
  | ⌥⌘U | Usage | Alt+Shift+U |
  | ⌃⌘R | Restart Session | Ctrl+Shift+R |
  | ⌃⌘M | Switch Agent | Ctrl+Shift+M |
  | ⌃⌘E | Rename | Ctrl+Shift+E (F2 is htop's and mc's) |
  | ⌃⌘I | Change Icon | Ctrl+Shift+I |
  | ⌃⌘→ / ⌃⌘← | Move to Next / Previous Status | Alt+Shift+PgDn / Alt+Shift+PgUp |
  | ⌃⌘A / ⌃⇧⌘A | Archive / Unarchive | Ctrl+Shift+A / Alt+Shift+A |
  | ⇧⌘S | Show/Hide Tabs | Alt+Shift+S |
  | ⌘L | Open Location | Ctrl+Shift+L |
  | ⌘R | Reload Page | F5, in the web view |
  | ⌘[ / ⌘] | Back / Forward | Alt+Left / Alt+Right, in the web view, as browsers |
  | ⌃Tab / ⌃⇧Tab | Show Next / Previous Tab | Ctrl+Tab / Ctrl+Shift+Tab, in the web view |
  | ⌘? | Polyvibe Help | Alt+Shift+H (F1 is htop's and mc's) |

  On Windows the shortcuts are the menu bar's keyboard accelerators, which apply to the whole
  window; on Linux, the application actions' accelerators. A shortcut on an item disabled does
  nothing. Copy, paste, undo and select all are the text fields' and the terminal's own. The menus
  are built again only when what they list changes; an item enabled, disabled, checked or
  unchecked is updated in place, so a menu the user has open stays open. The commands on a session are offered with
  the questions they ask first (`.sessionCommands`).
  Left for a real machine: Alt+Shift is also a common switch of keyboard layout — Windows' default
  between input languages, xkb's `grp:alt_shift_toggle` on Linux — and whether Alt+Shift with a key
  switches the layout as well is to be tried there; on Windows, the menu writes the keys' English
  names (Ctrl, Shift), which German keyboards print Strg and Umschalt.
- **The menu entry and the icon on Linux:** the package carries `com.hadrienl.VibeManager.desktop`
  — named after the application's identifier, as GNOME and KDE match a Wayland window's `app_id`
  to an entry of that name; `StartupWMClass` says it for X11, where GTK names the window's class
  after the program's name, which SwiftCrossUI does not set (`g_set_prgname`): under X11, GNOME
  matches the window by its application (`_GTK_APPLICATION_ID`), other desktops are unchecked —,
  the icon drawn from
  `Design/AppIcon.svg` (the small drawing below 48 pixels) at each size of the hicolor theme and as
  a scalable one, and `install.sh`, which installs the three for the user (`~/.local/lib/polyvibe`,
  `~/.local/share/applications`, `~/.local/share/icons/hicolor`), the entry starting the program
  where it was put; `--uninstall` removes them. No `DBusActivatable`: Polyvibe does not install a
  D-Bus service, and a second launch reaches the first through its application on the bus. A copy
  on a folder of its own has an identifier of its own and no entry: it is a test copy. The interface
  proof installs the package into an empty home, validates the entry (`desktop-file-validate`),
  launches the installed program on its own data, and checks its window's `app_id` under sway;
  that the dock of GNOME and the panel of KDE show the icon for it is left to a real machine.
- **A window that keeps its content's room (#848).** SwiftCrossUI gives GTK the size of the content for
  the window's own, frame and title bar left out (10 × 56 points under Xvfb): the least size, and the
  one it sets when the content is wider than the window. The content never got what it asked for, and
  the size was set again without end, 56 points lower each time, down to the title bar, a processor
  busy; a window a few points wider than its announced minimum did it too. After each layout of the
  main window and of the settings', `NativeHooks.fitContent` gives the least size to the content,
  which GTK completes by itself — not from the surface's size, which holds a shadow too on a real
  desktop — and adds the frame to the size SwiftCrossUI has just set. Under X11, GTK does not ask
  twice for a size: one a point wider is asked instead. A window still held smaller, by a tiling
  window manager, keeps its size and its content is cut, until it needs less or gets more. Under
  Wayland GTK never goes under the least size, and the compositor cuts what goes past the tile.
  `terminals-linux.sh` makes the window narrow, its drawer shown and hidden, then tiles it under i3,
  `settings-linux.sh` makes the settings' narrow, and `shell-linux.sh` tiles the window on a narrow
  screen under sway. Not reported upstream.
- **A bar on one line, whole in the window (#857).** The bar under the session folded its labels when
  the column was narrow: “Close Session…” on two lines on Windows, letter by letter on Linux, over the
  terminal. SwiftCrossUI has no `ViewThatFits`: `FittedBar` measures the bar with all the room it
  wants each time it is laid out, and `StatusBarFit` (`VibePresentation`, tested) picks the widest of
  four steps that fits — the Mac's `StatusBarDensity`, without its icons —, the agent's whole name and
  the whole usage staying in their tooltips, the process's state in the agent's menu. A step once measured is
  remembered, so that the bar does not go back and forth. A bar that can still give up words does not
  hold the window wide. On Windows the bar also went past the
  window's bottom from its opening to its first resize: the window was asked 760 points high whatever
  the screen, Windows made it smaller, and SwiftCrossUI laid its content out as asked. The main window
  and the settings' are now asked no larger than the work area, and the menu bar, which answers 32
  points until it has been shown, is counted 40 from the start. `terminals-windows.ps1` and
  `terminals-linux.sh` read at every step the bar's height, its distance to the window's bottom, and
  the width it needs against the one it has.

## Native look (#881)

The main window and the settings follow the system's own rules, Fluent on Windows and GNOME's on
Linux, over one foundation in `Look/`. The other screens keep their layout and take the colours,
the type and the buttons that come with it.

- **The foundation.** `Look` holds the spacings and widths, `TextRole` the type: Segoe UI Variable's
  steps on Windows, libadwaita's scale on Linux. `Symbol` names an icon once, and each system draws
  its own: a glyph of Segoe Fluent Icons, a symbolic icon of the theme. No emoji is an icon.
- **Surfaces.** Sidebar, content and cards are steps of one neutral, in
  `VibeDesktopComposition/DesktopSurface.swift`, where a test checks the contrast of the texts on
  them. On Linux they are a style sheet above the theme's and under the user's: libadwaita is not a
  dependency, and the theme GTK falls back to without it is not GNOME's.
- **The settings' navigation** is a native list: `ListView`, `GtkListBox`. GTK selects the row the
  keyboard comes to: only an activation, or a selection by an arrow key, changes the page.
- **A long free name** — a theme's, a model's — has its menu under the title of its setting: beside
  it, a narrow window left the title a letter a line.
- **The window.** On Windows its content goes up into the title bar (`WindowTitleBar+WinUI.swift`):
  the sidebar's button, the menus, Open Quickly drawn as a search field, every account's quotas (#920),
  the web view's button (#918) and the settings, with an empty area between them that moves the window, so that no region of a control has to be declared.
  Mica is under all of it: SwiftCrossUI paints the window's content at each update, and
  `NativeLook.dress` clears it after. Without transparency WinUI puts a plain colour in its place.
  On Linux the same commands are in GNOME's header bar. The web view's button is the Mac's: its texts
  and its state come from `WebViewButtonState`, which the menu's command reads too, and in a window
  too narrow for both a press swaps the session and the web view.
  The quotas' button and its popover are the Mac's too: `AccountQuotasPane` decides the dial's needle,
  its words and the lines, which the inspector's native lines draw, and `QuotaSignIn` is shared with
  the Mac. Left out: "Open Usage Window", a window these systems do not have.
  While the sidebar is folded, `RequestsButton` says after its button how many requests wait in it
  (#922). The Mac opens the palette in a popover from there; here the press unfolds the sidebar on it,
  as Alt+Shift+P does. A title bar too narrow for everything gives up the words of Open Quickly, those of
  the requests, whose count stays, then Open Quickly, the web view's button, and at last the sidebar's.
- **Two columns** (`ShellColumns`), the sidebar folded and resized by its edge on both systems, by the
  layout the Mac keeps too (`WorkspaceLayoutController`): SwiftCrossUI's split view has no divider on
  Windows. Folded, the sidebar is hidden and not taken away: its list is made once.
- **The conversation.** On Windows each block is made of elements of its own
  (`ConversationElements+WinUI.swift`), from pieces the shared package cuts (`ConversationPiece`): a
  bubble, a tool's card, code on its ground, a table in cells. What it costs: a selection stays
  inside one text, as on the Mac inside one message; a message's menu copies all of it. On Linux it
  stays one `GtkTextView`, whose selection crosses the page: the same grounds
  (`ConversationBand`) are drawn behind the lines, in the class's `snapshot_layer`.
- **The composer and the new session's prompt** share one card with their buttons, as on the Mac.
- **Tab after a view goes away.** GTK moves the keyboard after the next drawing, and keeps the way
  to the widget that had it: Tab then skipped the sidebar. That way is forgotten each time the
  keyboard moves (`NativeHooks.prepareColumns`). On Windows the sidebar's list takes it:
  WinUI gave it to a button whose tooltip then opened over the window.
- **Not done.** `AdwNavigationSplitView`: it needs libadwaita.
- **Checked in CI.** `look-linux.sh` and `look-windows.ps1` take the screens in light and in dark,
  and leave them as artifacts to be looked at; they judge no picture.

## Sidebar (#494)

The sidebar of Windows and Linux reads the model the Mac's does, and keeps nothing of it.

- **One model, three platforms:** `SidebarPresentation` (`VibePresentation/Sidebar`) turns
  `AppModel` into what the Mac's `SessionSidebar`, `SessionRow`, `SessionGroupHeader` and their
  menus show — lines (a session, a group's header, the fold of a coordinator's done children), the
  four column tabs, the foot, the empty states, the menus — and runs their commands on the model.
  `SidebarItem`, the cut of a column into those lines, moves from `VibeUI` to `VibePresentation`,
  so the Mac and the desktop cut a column by the same rule. The words are the Mac's, copied with
  their translations into `VibePresentation`'s catalog; two are new, the empty In Progress and
  Done columns, whose Mac sentences speak of ⌘N and of a swipe. `SidebarPresentationTests`, in
  `VibeDesktopCompositionTests`, drives it against the application composed for real, on the three
  platforms: columns, search, grouping and folds, multiple selection, the question of a batch,
  archive and unarchive, rename, the manual order, five hundred sessions.
- **Native lists:** SwiftCrossUI's `List` selects one row, has no sections, no context menu and no
  drag, and lays every row out again at each change. The list is native on each system, given its
  lines by `SidebarListDriver`, which follows the model by Observation as `ModelMirror` does but
  without SwiftCrossUI in between: only the lines whose words changed are written, and the order is
  spliced where it moved, so rows that stay keep their widgets, the selection and the focus. A row
  spliced out and back, moved, loses both natively: the selection is put back without scrolling —
  the list scrolls to the selection only when it changed — and the row that had the focus is given
  it back where it lands. The keyboard's menu opens under the row that has the focus: that row's
  menu, or the selection's when the row is part of it, a header's included.
  Windows: WinUI's `ListView`, extended selection (Ctrl, Shift, Ctrl+A), a `ListViewItem` per line,
  `ContextRequested` for the right click, Shift+F10 and the menu key, a `MenuFlyout`. Linux: a
  `GtkListView` in the `navigation-sidebar` style over a `GtkStringList` and a `GtkMultiSelection`,
  written in C (`CSidebarGtk`) — GTK binds rows to the lines on screen only —, a `GtkPopoverMenu`
  for the menu. A header and a fold are activated, never selected: a click folds them.
- **A coordinator's children (#914):** its row says how many it has and how many run, or that one
  waits for the user, or that it calls them, as the Mac's does; that count is a button that folds
  them and shows them. Its row's menu has the Mac's command. The button is out of Tab's way: Left and
  Right on the row do the same, as in the trees of both systems. The row's label ends with the count
  and with "Expanded" or "Collapsed". A fold takes the children's rows out of the list and keeps
  them: they are put back, not made again. The keyboard on a child folded away goes to its
  coordinator. Rows put in or taken out leave the keyboard where it is: WinUI's list would give it to
  the selected row. The interface proof folds with clicks, keys and the accessibility tree, again
  and again while children are created.
- **Dragging a row:** SwiftCrossUI exposes no drag; the native lists do (`GtkDragSource` and
  `GtkDropTarget`; a `ListViewItem`'s own drag events, not `CanReorderItems`, which moves headers and
  folds by itself). They say which line is held over which half of which row;
  `SidebarPresentation.dropIndex(of:on:after:)` answers where it would land, or that it cannot, by
  the Mac's rules: in the manual order only, a session inside its group, a child among its
  siblings, a folder among the folders. A line marks the place. Move Up and Move Down stay, in the
  menu and as Ctrl+Shift+Page Up / Page Down, for the keyboard.
- **A session's commands:** Archive, Close and the moves of status ask the Mac's question when an
  agent works (see "The window's questions"). Restart, Change Icon and Change Conversation Theme
  open over the session what the Mac shows in a sheet or a popover, as rows of the settings' own
  controls (`SessionStages`): the summary a restart sends, to be edited, with why the conversation is
  not resumed; the badge's colour and the project's icon; the theme, previewed on the conversation
  under it. Cancel gives back what was there. Show in Folder opens the file manager. A group's header
  shows its project's icon.
- **A group's folder, once the disk has answered:** a group is filed under its folder's path as
  written, then under its real path, read on disk just after the launch. On Windows the two always
  differ for a path written elsewhere. A name or a fold given before the answer was kept under the
  first and lost: `AppModel.adopt` moves both to the real path. This is shared code, so the Mac's
  groups gain the same, where a folder is reached through a symbolic link. When two spellings of one
  folder each have a name, the one already on the real path is shown and the other is kept.
- **Automatic archive (#405):** the rules run as on the Mac and have the same page in the settings
  (`ArchiveRulesForm`), reached from the foot of the Done column too: a sentence translated by an
  agent, what it will do and on which sessions, refined, tried first or turned on. The rule's sheet
  opens in the page.
- **What the Mac does that is not ported:** the swipe on a row: its actions are in the row's menu.
  The choice of a symbol for a badge: Windows and Linux have no SF Symbols, the badge is the session's
  colour and the first letter of its name, and a symbol chosen on a Mac is kept. The automatic
  archive's reports (#408) and its test bench; its notifications came with #508. A name is edited in a bar above the
  list, not in the row; a group's name refused is told under the field, which stays open. The
  column tabs are SwiftCrossUI's toggle buttons, not a linked GTK group. The ticket's mockup could
  not be opened from the session that ported the sidebar; the ticket's words were followed.
- **Not verified:** that five hundred sessions scroll smoothly on a real Windows 11 and under GNOME
  (Wayland) and KDE; a drag made by a person, with a mouse and by touch; that a click during an update selects at once on a real machine; Narrator and
  Orca reading the rows (each row carries the Mac's VoiceOver label: `AutomationProperties.Name`,
  `gtk_list_item_set_accessible_label`); the column tabs are read by their title, count and dot, not
  by the Mac's label, which SwiftCrossUI gives no way to set. The CI builds both lists and launches the application on
  them (`interface-proof.yml`); it does not drive them.

## Conversation view (#495)

The conversation of the session selected, on Windows and Linux, reads the same `ConversationModel`
as the Mac (`ConversationWorkspace.show`), and writes it as text into one native text view.

- **Markdown without SwiftUI:** `MarkdownDocument`, its cut into segments (`MarkdownSegments`) and
  `SyntaxHighlighter` move from `VibeConversationUI` to `VibeMarkdown`, which builds on the three
  platforms; `VibeConversationUI` re-exports it, so the Mac's views do not change. Outside Darwin,
  swift-corelibs-foundation has no `NSDataDetector` (it is declared, not implemented): bare web
  addresses are found by a small scanner — `http://` or `https://` at the start of a word, up to
  a space or a character no address holds, without the punctuation that ends a sentence nor a
  closing bracket it does not open. Its results are those of the Mac's on the tests' cases; an
  address without a scheme (`example.com`) is not a link there, as on the Mac.
- **The conversation as text:** `VibeConversationDocument` writes each block of the model —
  messages, reasoning, tools with their parameters, diffs and output, tool groups, sub-agents with
  their mission, activity and answer, notices — as paragraphs of styled spans
  (`ConversationTextBuilder`). A span carries its action: fold or unfold (the model's own toggles,
  `setExpanded`, `setSubagentExpanded`, `setSubagentActivityExpanded`), open a web or mail address
  (`MarkdownDocument.safeLink` checked again before it leaves), show a file in the file manager,
  show earlier messages. A file link is resolved as the Mac resolves it — the `:line:column`
  after it left out, a relative path taken in the session's folder (`ConversationFileLink`) — and
  refused when it holds a double quote, which would end Explorer's `/select,"…"` argument; on
  Windows a drive path (`C:\…`) is a link too. Linux opens the file's folder only if it is one. Colours are roles, resolved in `ConversationTheme.systemLight` or
  `.systemDark` as the system is.
- **One view per page, not one per message:** SwiftCrossUI lays out every view in Swift, and has
  no lazy stack (#491); a WinUI element costs (#763). The conversation is therefore one native
  text view, a read-only `GtkTextView` in a `GtkScrolledWindow` on Linux and, until #881 drew each
  block as elements, a selectable `TextBlock` in a `ScrollViewer` on Windows, into which `ConversationReader` writes the last 60
  blocks. That one view is also what makes a selection run across messages and copy with the
  system's shortcut, with nothing of ours. Earlier messages come 60 blocks at a time, when the
  reader scrolls to the top or clicks the line over the page. SwiftCrossUI never lays the
  conversation out: the reader follows the model through Swift's `withObservationTracking`, as
  `ModelMirror` does, and writes into the view itself.
- **Only what changed:** each new page is compared with the one shown (`ConversationTextChange`,
  the blocks shared at both ends kept): a message being written rewrites its block alone, an answer
  adds one at the end, a fold rewrites the block folded, a setting that unfolds failures or edits
  rewrites what it unfolds. A reader at the end stays there as the conversation grows; another
  session opens on its end, wherever the reader was in the one before. One who scrolled up keeps
  the line they read when earlier messages come in above it, or a block around it is folded —
  on GTK the line laid out at the top, kept as a block and an offset in it
  (`ConversationAnchor`): a text mark would fall to the start of a block written again; on
  WinUI, by the extent's growth.
- **Linux:** styles are `GtkTextTag`s, one per combination used. GTK sets a tag's properties
  through variadic functions, which Swift cannot call: the small C target `CConversationText`
  makes them. Code and diffs take the desktop's monospaced family
  (`org.gnome.desktop.interface monospace-font-name`, Adwaita Mono on GNOME 47+, read only where
  the schema is installed; fontconfig's `Monospace` otherwise). Bands behind code, diffs and the
  user's messages are `paragraph-background`, the whole width, laid on the page's colour because
  GTK paints them opaque. Clicks are read on release, as GTK's hypertext demo reads them, unless the
  press selected text; the pointer becomes a hand over a link or a fold.
- **Windows:** swift-winui 0.2.2 projects `TextBlock`, `Run`, `Span`, `Hyperlink` and
  `TextHighlighter`, not `RichTextBlock`, `Paragraph` nor `LineBreak`. A line break is a run that
  holds one; a link, a `Hyperlink`; the ground of code inside a sentence, a `TextHighlighter`.
  Code takes Cascadia Mono, then Consolas, as the terminal does.
- **Not ported:** videos, PDF files and texts joined to a message are shown by their name, without
  the Mac's preview. The link to a local launcher, which the
  Mac runs with its own `open`, stays the path it is. A request is shown and answered in the card above
  the composer (#886, below), not under its call: nothing is missing there. The overview, the bookmarks and
  the moments came with #903, below.
- **The interface proof:** `POLYVIBE_CONVERSATION_REPORT` has the window show a made-up conversation
  of 2,000 entries (`ConversationSample`: every kind of block) instead of the session selected, and
  write the time to read it, to write its page, until the view is idle again, and to add a page of
  earlier messages; `conversation-linux.sh` (sway) and `conversation-windows.ps1` screenshot it and
  fail the job past two seconds or on a page of the wrong size. `ConversationReaderTests` measures
  the same opening without a window on the three platforms.
- **To verify on a real machine:** scrolling smoothness through a long page; how WinUI counts a
  `TextHighlighter`'s characters (UTF-16 code units and one per line break assumed — a band one
  character off would show it); that a `Run` holding `\n` breaks the line in a `TextBlock` on every
  Windows 10 1809+ build; selection by keyboard and Narrator's and Orca's reading of the view;
  GNOME's monospaced font on a desktop that sets one.

### Dates, the way back to the end, commands to run (#913)

- **Dates:** the model says which message opens a day (`ConversationDays`) and what today is
  (`CalendarClock`), as on the Mac; `ConversationTextBuilder` writes the day over the message and the
  time under it, whose full date is under the pointer (`ConversationDates`). On Linux they are lines of
  the page's text, which Orca reads and which a copy leaves out (`ConversationTextLookup.copied`); on
  Windows, elements apart from the messages. The clock looks at the day itself, ten minutes apart at
  most and just past midnight: Foundation's notifications of the Mac are not counted on there. It has
  Foundation forget the time zone it read first. Foundation's current locale is English there whatever
  the system's: the dates of the conversation are given the language of the texts, in
  the region the system asks for it in (`PortableLocalization.systemLocale`): `en-GB` is not `en-US`.
- **Back to the end (#619):** the rule and the count are the model's (`ConversationScrollState`), told
  by `ConversationOverviewDriver` what the page shows, with the overview or without. A page that stops before the
  end of the conversation is never at its end. A page is followed within 24 points of its end, the
  model's own tolerance, where the views had 8: between the two, messages were neither followed nor counted.
- **Commands to run (#548):** the checks are the Mac's (`ShellCommandBlock`, `canRunShellCommand`,
  `runShellCommand`): one plain line of 100 characters at most opening on `!`, in an answer of the agent's
  own, never in a sub-agent's work, a plan or a message; an agent with a shell mode, ready to take it.
  `ConversationReader` checks the command again as it leaves. The block wraps, so that it is read whole.
  Whether it can be run is beside the block's text (`ConversationTextBlock.canRun`): Linux writes nothing
  again when it changes, Windows only enables or dims its buttons. On Linux the button is drawn, for the
  pointer only, as the one that copies; it runs only when pressed and released on it,
  and not greyed at either.
- **The interface proof:** `overview-linux.sh` and `overview-windows.ps1` run a command with a real click,
  scroll up, have three messages arrive and come back with the button.

### Images, wide tables, bookmarks on a passage (#913)

- **Images:** those joined to a message, pasted ones included, and the one a tool made. The file, or the
  copy in the transcript when it is gone, is decoded by the application's own codec (`DesktopImageCodec`)
  away from the main actor, two at a time, to a bounded PNG (`ConversationPictures`); a file over 64 MB,
  or on another computer, is not read. The view keeps only those of the messages on the page. Windows reads the thumbnail from a
  file in the application's data folder, emptied at each start; Linux draws a `GdkTexture` over the
  image's name, in room kept above that line. A click opens a copy the application writes, never the file
  a transcript names (ADR 0025); the name shows the file in its folder.
- **Tables on Linux:** the rows stay lines of the text, for the selection, a copy and Orca. When the
  words do not fit, `ConversationTableColumns` gives the narrow columns their width and shares what is left:
  the row's line then has no height nor colour, and its cells are drawn over it by Pango, wrapped. They are
  laid out again when the column changes width. Such a row is selected whole. A table that fits keeps its tabs.
- **Bookmarks on a passage:** `ConversationPassages` numbers the paragraphs, items, blocks of code and
  tables of a message as the Mac does, and cuts a message the user typed at its blank lines, so that a
  bookmark set there is found again here. The tag is offered
  beside the passage under the pointer. On Linux the message's menu has the bookmark too, and the command
  to run.
- **The interface proof** pastes an image, shows a table too wide for the page, and marks the last
  passage of an answer with a real click, then takes the mark away.

### The overview, bookmarks and moments (#903)

The band beside the messages is the conversation drawn small and its scroll bar, as on the Mac (#567,
#572): `ConversationModel`, `ConversationOverviewLayout`, the tracker of what is read, and now where the
icons and the frame are (`OverviewGeometry`, taken out of the Mac's view) are the same code.

- **A page anywhere in the conversation:** the view holds a page of blocks, which was always the last
  one. `ConversationReader.show(blocks:)` writes the blocks around the place asked — a screen before, two
  after — with a line for the messages before and one for those after; reading on to the end of the page
  adds the next ones, and the end reached is followed again. A message sent goes back to it.
- **Where the page is sent is held** for half a second: both systems lay the text out after they were
  asked to scroll, and forget the request when the band takes its place beside the page meanwhile. A
  long conversation then opened on the top of its last page. The wheel or a key lets it go at once. On
  Windows the half second only counts while the page is where it was sent: a page not shown yet, or a
  window held by its first messages, used it up.
- **Bookmarks change without the text:** hiding the overview takes the mark of every message away. On
  Linux the page is then not written again, which lost the reader's place.
- **A block's text before its tags, on Linux:** a `GtkTextTag` that ends where the text after it starts
  with the same one becomes one with it, and what was inserted between them took it: messages
  written over the line of the later ones, a link, were underlined after their first link. The interface
  proof reads the tags back.
- **`ConversationOverviewDriver`** (`VibeConversationDocument`, tested on the three platforms) follows the
  model, lays the overview out and turns clicks, drags and keys into places; each system only gives the
  heights of its blocks, scrolls, and shows what it is told. A drag is followed at the last place of the
  pointer, not at each.
- **A picture, not elements:** SwiftCrossUI has no canvas, and thousands of shapes would each be an
  element of WinUI's. `OverviewDrawing` paints rectangles into pixels, the same for both: a
  `WriteableBitmap` on Windows, a `GdkTexture` in a small widget in C on Linux (`overview.c`). It is made
  again when the conversation, its moments or the theme change, five times a second at most while the
  agent writes, and never while scrolling, which only moves the frame. The icons are the system's own.
- **The system's scroll bar** is hidden while the band is there, and comes back with the setting *Show
  the overview beside the conversation*, which was already in the settings, or in an empty conversation.
- **Bookmarks** are set from the tag that shows left of a message under the pointer, from the message's
  menu on Windows, or with Ctrl+Shift+B, on the message whose text is selected or the one at the top.
  Their commands are in the menus with a surface of their own, `DesktopSurfaces.moments`.
  They mark a passage since #913, above. The moments are gone through with Alt+Shift+J and K, or clicked in the band; the
  pointer on an icon shows them. The kinds shown are a menu over the band, the Mac's form when it is
  narrow.
- **Keyboard and screen readers:** a native slider (`Slider`, `GtkScale`) lies over the band, not drawn and
  not under the pointer: Tab stops at it, the arrows, Page Up and Down, Home and End scroll the messages,
  and Narrator and Orca read and set how far one is. The band draws the outline that says it has the
  keyboard. A moment brought up and a bookmark set are said (`Announcer`).
- **The interface proof:** `overview-linux.sh` and `overview-windows.ps1` click, drag, turn the wheel and
  press the keys for real on 300 exchanges in French (`overview_conversation.py`), in light and dark, in a
  usual and in a narrow window, and fail past 100 ms for a drawing of 2,000 messages. The typing latency
  is now measured under 300 exchanges as well as in a new session.

## Icons, themes and fonts (#509)

Project icons, the conversation's personal themes (#118, ADR 0033) and their Google fonts work on
Windows and Linux with the Mac's code: `FileSystemProjectIconFinder`, `FileThemeImageStore`,
`FileConversationThemeLibrary`, `GoogleThemeFonts` and `ConversationThemesModel` are shared; only
decoding a picture and activating a font are the system's.

- **`ImageCodec`:** decodes the first image, applies its orientation, checks its pixel count
  before the bitmap is allocated, and encodes a metadata-free JPEG (theme pictures) or a PNG
  (project icons, `DesktopImageCodec.projectIcon`). On the Mac it is ImageIO, as before. On
  Windows, WIC (`CThemeWIC`: the frame's EXIF orientation, `/app1/ifd/{ushort=274}` or
  `/ifd/{ushort=274}`, turned into a `WICBitmapTransform`, then a scaler and a JPEG or PNG
  encoder; of an icon file, its largest frame). On Linux, gdk-pixbuf (`CThemeImages`: the data
  written to a `GdkPixbufLoader` in chunks, whose `size-prepared` stops an image over the limit by
  a size of zero before it is allocated, as `gdk_pixbuf_get_file_info` does;
  `gdk_pixbuf_apply_embedded_orientation`). A file that is not a picture,
  or a PNG cut after its header, is an error the store reports (`ThemeImageError`), not a crash.
- **Project icons:** the Mac's search for a repository's icon and its ranking, the largest
  first; outside the Mac the width is read from the header (a PNG's `IHDR`, the largest entry of
  an icon file's directory), where ImageIO reads it on the Mac. An SVG is drawn where gdk-pixbuf has its SVG loader (librsvg, on
  GNOME and KDE); WIC has none, so Windows passes to the next candidate. The icon is stored as on
  the Mac (`FileSessionIconStore`) and shown in the sidebar's rows (a `GtkImage` instead of the
  monogram; a WinUI `Image` in the badge) and beside the session's name.
- **Themes:** the conversation's page, colours and families are the session's theme
  (`ConversationThemesModel.displayed`, light and dark as the system is). On Linux the
  `GtkTextView` paints the colour, the picture and its veil through CSS
  (`polyvibe_text_backdrop`, `background-size: cover`); on Windows, where swift-winui 0.2.2 does
  not project `ImageBrush`, the page is a `Grid` holding an `Image` (`UniformToFill`, clipped to
  the page), a `Border` of the veil's colour and the `ScrollViewer`. The line read stays at the
  top when the theme changes: GTK takes its anchor before the tags are rewritten. The
  workshop — create a theme with an agent, name and save it, import a Mac's archive
  (`ChosenArchive`, `importArchive`) — is on the Conversation page of Settings
  (`DesktopThemeWorkshop`); leaving the page or closing the window drops the theme on trial, as
  on the Mac (`onDisappear`: SwiftCrossUI lets a closed window's view graph go,
  `WindowNode.windowReference = nil`, and its nodes call it as they are freed). Its strings are in the 17 languages.
- **Fonts:** a family already installed is used (`desktopHasFont`: `EnumFontFamiliesExW` on
  Windows, fontconfig's `FcFontList` on Linux); otherwise it is fetched from Google once, kept
  beside the themes, and activated for this process only. On Windows,
  `AddFontResourceExW(FR_PRIVATE)` serves GDI; XAML's text, drawn by DirectWrite from the
  system's collection, does not see a private GDI font, so WinUI is given the face's file
  (`desktopFontSource`: `file:///…/1.ttf#Family, Family`), its Regular face — the subfamily of
  the `name` table, ids 2 and 17 — else the first one, since one file is given per family. On
  Linux, `FcConfigAppFontAddFile`, then `pango_fc_font_map_config_changed`, queued on GTK's main
  loop (`g_idle_add_full`): Pango's font map keeps the families it listed, and the default one
  is per thread. CoreText reads a face's families on the Mac;
  elsewhere the sfnt `name` table (ids 1 and 16, Unicode and Windows platforms), bounded,
  decides whether a fetched or imported file holds the family asked for.
- **Tests:** `DesktopThemeTests` (Windows and Linux jobs of the interface proof) keeps a theme
  picture through the native codec, finds a repository's icon, refuses a truncated PNG and, by
  its size, one whose header declares 40,000 pixels a side. `ProjectIconHeaderTests` reads the
  widths on the three platforms. The
  Mac's suites stay as they were, and pass.
- **To verify on a real machine** (no recipe could be run: neither a Windows nor a Linux desktop
  was available, the runners have no session to look at): a real repository's icon in the
  sidebar; a theme made on the Mac, exported and imported on Windows and on Linux, recognisable
  (colours, picture, families); that WinUI draws a family from a `file:///…#Family` source in an
  unpackaged application, and that GTK redraws with a family Pango learns of after its first
  layout — a family that stays in its fallback would show it; that closing Settings drops a
  theme on trial; a corrupt PNG chosen
  as a theme's picture, refused with its message.

## Settings (#499)

Windows and Linux have a separate, reusable Settings window, with a sidebar grouped like the
Mac's. `SettingsSidebarGroup` shares the order and composition conditions with the Mac;
`SettingsForm` describes the desktop controls, reading and writing the existing `AppModel`,
conversation appearance, badge palette, coordination, worktree and usage models. No second
preference store is introduced. `ModelMirror` follows the page and its values through native
Observation; the SwiftCrossUI controls call the same setters as the Mac's views.

The window offers General, Conversation, Voice (#511), Badges, each composed agent, Coordination, Worktrees,
Templates, and Privacy. Full Disk Access, entitlements, and the Mac's system settings are
absent. Notifications shows the floating panel and the palette (#497), the system's
notifications, the alert sound and the number on the icon (#508), and leads to the sounds' page; the avatars have theirs (#510, below); backup accounts await their composition. Templates use the shared library's explicit save, validation, unsaved-navigation question, field settings and preview.
The web view's page (#506) has where links open and the clearing of browsing data, and since #507
what agents are given and the sites always allowed. Other pages disappear when their model is absent: additional accounts and
endpoints (#493), companion (#512) and ticket page reading.
Updates has its page since #515. Badge symbol names remain identifiers, as in the shared palette; the desktop editor
can remove and restore them, and add, remove and restore colours. Font selection,
symbol additions/reordering and template import/export still need their editors.
Project worktree overrides can be added by repository path, edited and removed. These omissions are explicit;
there are no placeholder switches for unimplemented platform services. The quit preference
offers the Mac's three answers, Ask first (#493). The automatic archive has its page (#494).

WinUIBackend reads `UISettings` and subscribes to `ColorValuesChanged`. The pinned GTK backend
intends to read the portal but constructs a `Location` proxy in its Settings reader. The app's
`DesktopAppearance` instead uses `org.freedesktop.portal.Settings`, reads
`org.freedesktop.appearance` / `color-scheme`, subscribes to `SettingChanged`, and supplies the
result to both windows' environment and GTK's native controls. It accepts both nested and simple
variant replies; an unavailable portal falls back to light, and no preference is stored. The conversation's
follow-system preference and both theme identifiers remain in the shared appearance store.

`DesktopSettingsTests`, in the existing required Windows/Linux VibePresentationTests jobs,
exercise controls against a real DesktopEnvironment, shut it down and reconstruct it to check
persistence. They also inspect visible wording in all 17 languages. Real GNOME/KDE sessions and
Windows appearance changes, screen readers and multiple monitors remain to be checked on actual
machines; a headless runner is not evidence for those desktop configurations.

The interface proof also launches Settings itself and saves light/dark screenshots. Linux runs
on Xvfb with a deterministic Settings portal on an isolated session bus and checks the view's
reported environment through light → dark → light without restarting. Windows changes the
runner's application theme preference, broadcasts the change and makes the same assertions,
restoring its previous preference afterwards. Reports contain only page/row identifiers and
appearance, never user preference values. These tests complement the persistence tests; they
are not claims of a GNOME/KDE installation or of a person clicking every control.

**No page asks the window for its width (#828).** On GTK, content wider than the window made
SwiftCrossUI and GTK resize it in turn without end: a window reduced to its title bar, a processor
busy. `SettingsPageFrame` holds every page: it is laid out at the width there is, and scrolls sideways
if it cannot be that narrow. That width is the one last drawn, not `GeometryReader`'s: SwiftCrossUI
keeps a layout by the size proposed, which a view that scrolls both ways leaves out, so a page took the
width of the first try, its narrowest. A menu is as wide as its longest line: `SettingsOption.menuTitle` cuts a
free name past 64 characters in its middle, never a text of the application. A theme's file is refused
past 40 characters, so a name as long comes from a theme that is gone, shown by its identifier, or from
a model. `settings-linux.sh` chooses such a theme, of 126 characters, and checks that the window keeps
its size and that the processor settles, at the usual size and in a narrow window.

## Web view (#506)

The tabs, their groups, the ticket's tab, the questions and what is kept of them are the Mac's own
models (`BrowserWorkspace`, `SessionBrowser`, `BrowserTabModel`), which no longer name WebKit: a tab
holds a `BrowserPage`, made by a `BrowserEngine` (`BrowserEngine.swift`), and hears from it through
`BrowserPageDelegate`. Every decision — where a link opens, which addresses are followed, what is
asked, what a failure is called — stays in the tab, once for the three systems. Files that need
WebKit or AppKit are left out of the target outside the Mac.

- **Mac**: `BrowserWebConfiguration` is the engine and `WebKitPage` the page, over the same
  `WKWebView` with the same configuration, scripts and data store. Nothing changes for the user.
- **Windows**: `WebView2Engine`, WebView2's XAML element. The page's scripts run in worlds of their
  own through the DevTools protocol, as WebKit's content worlds do. The runtime is looked for in the
  registry, where Microsoft says to: swift-winui's call stops the process when it is missing.
- **Linux**: `WebKitGTKEngine`, over WebKitGTK 6.0 in C (`CWebKitGtk`). The library is opened when
  the first page is (`dlopen`), not linked: Polyvibe starts without it. Its declarations are
  written by hand and compared with the library's headers in CI.

**Missing component.** The panel says so where the page would be: a button to Microsoft's download
page on Windows; on Linux the command of the distribution read in `/etc/os-release` (apt, dnf,
pacman, zypper), to copy. Try Again looks for it again without restarting. Polyvibe installs
nothing itself.

**Profiles.** Cookies and site data are kept apart for each project, as the ticket's criteria ask:
`BrowserProfiles/` in the data folder, one folder a project, named by a hash of the path of its main
repository, so that the worktrees of a project share it; sessions without a repository share
`default`. The Mac differs: one store for every session. Clear Browsing Data (Settings, Web View)
clears them all.

**Where it differs from the Mac.**

- The camera can be allowed; the Mac refuses it, having no usage declared. Polyvibe asks by
  itself, over the page, naming the site, with the question of the agents' effects, since WebKitGTK
  has no question of its own; it is asked once for a document. Everything else a page may ask for —
  its place, notifications, reading the clipboard — is refused, as on the Mac. The screen is
  refused on Linux; on Windows WebView2 asks with its own picker, which its projection to Swift
  gives no way to refuse.
- An accepted certificate lasts as long as the application for the project on Linux, and stays with
  the project's profile on Windows; on the Mac, as long as the tab.
- The question and the list of tabs take room beside the page instead of covering it: on Windows a
  page is drawn over whatever the window puts on it.
- WebKitGTK does not say which frame navigates, nor which one asks for the microphone: every
  navigation is judged as the page's own, and a frame's question names the page's site.
- On Windows a frame of another site may not hear the presses and shortcuts typed in it: another
  application's address is refused there rather than asked.
- In a window too narrow for both, the session and the web view take turns, with the Mac's choice
  and its rule (`WorkspaceLayoutPolicy`): 900 points for the two. The 900 points
  are counted beside the sidebar, which folds only when asked to (#881). The window first opens 1,300 points wide rather than the
  Mac's 1,180, less on a smaller screen, so that both fit; a size already kept is not changed.

**Checked in CI.** `VibeBrowserEngineTests` run the tabs over an engine made up for them on the
three systems. The interface proof launches Polyvibe on both systems against pages served locally
(`Scripts/ci/web-linux.sh`, `web-windows.ps1`): several tabs, back and forward, a sign-in window
that goes to another site and comes back, the microphone and the camera asked then given with
made-up devices, cookies kept over a restart and absent from another project, the window made narrow
then wide (the page whole, the choice shown, side by side again), and what is said without the
component. A real microphone and camera, a real provider's sign-in page, a real
installation of the missing component, and GPU drawing on Linux need a real machine.

## Agents' tools of the web view (#507)

`vibe-browser` runs over the port of the pages (`BrowserPage`, #506): one `BrowserWorkspace+Tools`
for the three systems, with the Mac's policy, questions, limits and answers. What differs is under it.

- **The channel** is the one of #505: a Unix socket, `SO_PEERCRED` read on Linux, or a named pipe
  open to its user alone on Windows. A process of another user is refused before its ancestry is
  looked at. The session's aside is admitted too, as its own caller.
- **The tools** are the Mac's without `devices_list` and `device_open`: the simulators and the
  phones stay the Mac's. The scripts run in the agents' own world; what each engine says of a script
  that fails is brought to one form (`BrowserScriptFailure`), and a picture is brought under the size
  the Mac gives (`BrowserPicture`).
- **A page in no window** is laid out at 1280×800, so that an agent reads and captures the page of a
  session that is not on screen. WebView2 draws only a page that is visible: for its picture, one that
  is not is put under the session for a moment, transparent. With the window minimized it cannot be
  captured, and the tool says so.
- **A server not started** is an unknown error for WebView2 (status 0). What Chromium's network says
  of it is read from `Network.loadingFailed`, so that the page and the tool say that nothing listens.
- **Addresses on Windows:** `C:\site\index.html` is a file's address. A file of another computer
  (`\\server\share`) is refused, to a page and its frames too: opening it would sign in there as the
  user. A picture a file's page names there is loaded, as in any browser.
- **Dialogs of a page** (`alert`, `confirm`, `prompt`) are answered at once, as on the Mac: nothing
  is shown and `confirm` says no. The engine's own dialog would hold a page nobody sees.
- **The sites always allowed** are kept in the Credential Manager and in the Secret Service, one
  entry for the application's data. Neither has the Mac's access list: another program of the same
  user could write there, as it could already act as the user. Without a Secret Service they last as
  long as the application.
- **What the user sees:** the question with its three answers, said to a screen reader; the tabs an
  agent opened and the one it acts in; the trace of its actions behind a button of the address bar.
  The question and the trace are bands over the page rather than popovers: on Windows a page is drawn
  over whatever the window puts on it. The question says that it expires after two minutes, where the
  Mac counts down.
- **`vibe` in an agent's shell** opens a page, as on the Mac: a script on Linux; on Windows one for
  `cmd.exe`, one for PowerShell and one for Git's shell. Where PowerShell refuses every script, `vibe`
  fails there and says why: `vibe.cmd` would run what follows an `&` in an address. On Linux `xdg-open` and `BROWSER` lead a web address to the web
  view, as `open` does on the Mac. On Windows `start` is a word of `cmd.exe` itself and cannot be
  replaced: what it opens goes to the default browser.
- **Proof:** `VibeBrowserTests` run on the three systems, without those tied to WebKit; the channel's
  tests refuse another user. The interface proof has a stand-in for Claude Code
  (`Scripts/ci/web-agent.py`), started by Polyvibe in a session, call every tool through the bridge on
  WebView2 and WebKitGTK: with another session on screen, then on its own, where a site away from
  this computer is asked, refused and always allowed. No signed-in agent runs in the CI: that is for a
  real machine (#518).

## Inspector (#498)

The ticket names five sections of a right column. The Mac took that column apart before the port:
the Git list and the notes left it for #578, the activity for #575, the usage for #574 and #599,
the coordination for #606. What is ported is where the Mac shows them now, as the ticket asks
("the state of `main` at the time of the implementation").

- **What the desktop shows:** under the session, a bar with its agent (its state, every agent it
  had), its reasoning effort, its usage, its process's state once it no longer runs, in words, and Close
  Session or Restart (#494); the usage button opens a popover with the context, the
  cost, the runs, the tokens, the coordinator's child sessions and the account's quota. A group's
  menu in the sidebar opens its folder's usage (#673), on its row. A button over the session opens
  its notes, in a popover or, detached, in a window of their own that follows the selection; so
  does Edit Notes (Ctrl+Shift+D), which the menus show now that the notes are ported (`.notes`).
- **One presentation:** `SessionInspector` and `NotesPane` (`VibePresentation/Inspector`) read
  `AppModel`, `UsageModel`, `NotesModel` and `NotesPresentation` and give values: menus,
  `InspectorLine`s (a value, a caption, a gauge, a section that unfolds) and the notes' header. The
  words and the rules on missing figures are the Mac's: the types that held them in `VibeUI` moved
  to `VibePresentation`, and both platforms call them. A sentence that names the Mac has a twin
  that says "this computer", chosen by `UsagePresentation.isMac`; both are compiled everywhere, so
  that Xcode keeps both in the catalog.
- **Native popovers:** SwiftCrossUI has no popover. `GtkPopover` and WinUI's `Flyout` are opened on
  the widgets SwiftCrossUI and the sidebar made, with their content written by the platform:
  lines drawn again when one changes, the keyboard kept on the button pressed. The bar's menus are
  SwiftCrossUI's.
- **The notes' editor:** a `GtkTextView` and a WinUI `TextBox`, each with its toolkit's undo, which
  lasts as long as the editor. On Linux an address is a link a click opens; a `TextBox` draws none.
  Both have a "Links" button that lists the addresses, for the keyboard. Addresses are found as in
  the conversation (#495): `http://` and `https://` only, where the Mac also finds bare domains and
  mail addresses. Lines are kept ending as in the file, whatever is pasted. Where the notes are,
  popover or window, is the model's (`NotesPresentation`), as on the Mac.
- **Quitting:** the notes are written before the quit starts, for two seconds at most. When some
  cannot be, the Mac's question is asked: copy them and quit, quit anyway, or stay. On Linux the
  clipboard dies with the process that filled it: where neither a clipboard manager nor the desktop
  (GNOME, KDE) keeps it, the window stays open with the notes copied, rather than losing them.
- **Not ported:** the Git list, the activity, the reorderable sections and the coordination pane,
  which the Mac removed; "Switch To" in the bar — the switch opens from the
  sidebar and the menus (#497); the sign-in steps of a
  quota; the popover's resizing by its corner; the
  notes' window opening where it was left at the last launch — it stays where it is from one session
  to the next, and keeps its size while the application runs. Ticket titles
  are read through the web view (#506): their lines are shown when there are some.
- **"A file changed on disk appears in less than 2 s":** the ticket's criterion was about the Git
  list #578 removed. It is held on the Git data the platforms share instead, and the list is not
  made again: `ReadSessionGit`, which the handover summary reads when it opens, says a file
  modified, created or deleted at its first reading, in less than two seconds
  (`SessionGitDelayTests`, on the three platforms, with the real git). Nothing watches the
  repository meanwhile, as on the Mac.
- **The interface proof:** with `POLYVIBE_PARITY_REPORT` (`ParityProof`, `parity-linux.sh`,
  `parity-windows.ps1`), the window shows a stopped session's composer, the quit question, a
  session's icon and theme and the automatic archive's page, then quits by its menu. With
  `POLYVIBE_QUESTIONS_REPORT` (`QuestionsProof`, `questions-*`), it asks a question with long answers
  in each language and measures them in their buttons: a `ContentDialog` cuts an answer longer than a
  third of its width, so `WinUIQuestionDialog` gives each button a text that wraps (#849). With
  `POLYVIBE_INSPECTOR_REPORT`, the window opens each part in turn and
  reports what is on screen (`InspectorProof`); `inspector-linux.sh` (Xvfb) and
  `inspector-windows.ps1` check each step, screenshot it, and check that the notes are on disk.
  `DesktopInspectorTests` drives the presentation against the application composed for real.
- **To verify on a real machine:** the popovers and the notes' window under GNOME and KDE on
  Wayland, where the compositor places them; focus after a popover closes; Narrator and Orca on the
  lines and the editor; the notes' window on two screens of different scales.

## Side terminals (#504)

The drawer of side terminals (#43), the agent's terminal in place of its conversation, and the
block a panel of the agent opens in it (#219). The shell inspector is described above.

- **What is shared, unchanged:** `SessionTerminals` and `SessionTerminalDrawer`: the tabs, their
  shells in the terminal host, what is written down, the restoration. Nothing of it is written
  again; `DrawerSnapshot` (`VibePresentation`) gives it to the native views as a value.
- **One feed per terminal:** `TerminalPaneFeed` (`VibeTerminalReading`) does for `TerminalScreen`
  what `TerminalSurfaceCoordinator` does for the Mac's view: the prelude and the history replayed,
  no question answered twice (the pane keeps how far they were, for the feed of a session that
  comes back; the Mac's answers again), the live output in slices of 8 ms at most per turn of the main
  loop, output lost drawn again from the history, the process's size, the keyboard, the links. Put
  away for five seconds, it reads nothing but the program's questions (`TerminalQuerySentinel`),
  and catches up when it is shown. Its tests run on the three platforms.
- **Its size changes after what it was written (#879):** before the screen takes a new size, it reads
  the output already received, written for the one before, at most a turn's worth. GTK lays a window
  out in several steps, 60 to 240 ms apart on a runner, and may be too busy between them to feed the
  screen: a shell's prompt drawn for 64 columns reached a screen of 74, and the next one erased the
  output above it. What is past that turn, or reaches the application after the size has changed, can
  still land wrong.
- **Under Windows, a terminal grows from its bottom (#915):** made taller, SwiftTerm takes lines back
  from the history to the top of the screen. A Windows console does not know them: it draws its own
  screen again from the top, and erased them for good — each time the drawer grew, or gave its height
  to a card and took it back. They go back to the history at once, the new rows blank under the
  others. Not while a program holds the other screen (`vim`), whose history cannot be reached then,
  nor for a line unfolded by a wider terminal, which takes as many back.
- **Every agent has its feed from its launch,** shown or not: a program that asks its terminal
  where the cursor is waits for the answer, and nobody answered it before on Windows and Linux. The
  drawer's feeds last while its session is selected, as the Mac mounts one drawer.
- **The views** are those of #503, through `TerminalViewSource`, which the proof window's terminal
  adopts too. A native view is made once and moves between the slots that show it: an element has
  one parent. SwiftCrossUI keeps the first value of a native view it wraps
  (`RepresentingWidget.representable`, on both backends) and never gives it the next one: a slot
  is told which place it is, and reads what goes there from `TerminalsScreen` at each update. The
  conversation's themes are read the same way; they used to stay those of the first session shown.
- **The drawer:** its tabs, each with its close button and a mark for news (a dot, or a ring for a
  shell that ended), `+`, a menu with the commands of the tab in front (the Mac's context menu),
  and a button that puts it away. Its handle is dragged, or moved with the arrow keys. The button
  under the session counts the terminals and says which has news. A shell that ended offers Restart
  and Close; one that did not start, Try Again; closing asks first while a command runs.
- **Keyboard:** Ctrl+Shift+J, Ctrl+Shift+T, Alt+Shift+5 and Ctrl+Shift+W from the menus, which now
  show the commands on tabs as soon as the drawer or the web view is ported. Ctrl+Tab goes through
  the drawer's tabs when there are several; with one, it stays what #503 made it. Alt+Shift+T goes
  between the conversation and the agent's terminal (`.agentTerminal`).
- **A shell put back under its history:** the sequence written after the history
  (`DrawerRestoration.softReset`) moves the cursor to the top of the screen, so the "Resumed" line
  and the new prompt were written over the history. Windows and Linux save the cursor around it.
  The Mac's sequence is left as it was: the same defect is likely there, and is not checked.
  A Windows console erases the screen as it starts, so the history would go with it: before each
  one, what is on screen goes into the scrollback (`TerminalPaneFeed.above`). There, the history
  and the "Resumed" line are found by scrolling up, not over the new prompt.
  On Windows a terminal gives up the keys of the menu bar's enabled shortcuts before it encodes
  them for its program. "Close" keeps its title wherever the keyboard is, a side terminal or the
  web view, where the Mac says which one it closes: opening the menu takes the keyboard from the
  terminal, and another title would build the menu again while it is open. For the same reason Close and the two commands on tabs are greyed in a menu opened with the
  mouse; their shortcuts, and the drawer's own buttons, do not need it.
- **The keyboard goes back to the composer** when the drawer is put away, a block closed, or the
  conversation shown again (`ComposerFocus`); a session shown as a terminal takes it when selected.
- **Links** of the agent's terminal and of the drawer's open in the session's web view (#506), as on
  the Mac, or in the browser when the settings say so.
- **Beside the web view (#506):** the drawer is under the session and the web view, the whole width, as
  on the Mac. In a window too narrow for both, "Web" covers the conversation or the agent's terminal
  and leaves the drawer in sight; "Session" gives the keyboard back to the composer or to the
  agent's terminal. Ctrl+Tab goes through the web view's tabs from a page, and Ctrl+Shift+T opens a
  web tab from a page or its address, a terminal from anywhere else. These two names take each
  other's place in the View menu: opened with the mouse from a page, the menu is built again.
- **The words** are the Mac's strings, read from its catalogs in the 17 languages.
- **A tab with the mouse (#820):** dragged, it goes along the bar, a line showing where it would
  land (`DrawerTabDrag`); clicked twice, it is named; files dropped on it go to its terminal. The
  pointer is followed over the tab's own button, no drag of the system's is started. GTK's button
  claims the press, so raw events are read before it (`polyvibe_pointer_connect`); WinUI's keeps it
  from the handlers of `PointerPressed`, so `DrawerTabControl` overrides `OnPointerPressed` and its
  neighbours. That button has a plain title: SwiftCrossUI gives a toggle's label the colour of the
  state it is leaving, black on the accent colour for the tab in front.
- **Files dropped on a terminal** go where the Mac's go (`AppModel.dropFiles`): their paths are typed,
  never run. A side terminal of Windows runs PowerShell, which does not read a path escaped with
  backslashes: `ShellPath.quotedForPowerShell` puts it between single quotes (double ones for
  `cmd.exe`, where there is no PowerShell). What could not be dropped is said under the session.
- **"Updating the terminal…"** is laid over a terminal shown again that has not caught up after
  150 ms, as on the Mac; over it, because a line above it would change its size.
- **The drawer at its highest** leaves the session 160 points, and now the room of what the Mac has
  elsewhere: the choice between "Session" and "Web" in a narrow window, the lines of a drop, and what
  the composer takes past those 160 points.
- **The interface proof:** `TerminalsProof`, run by `terminals-linux.sh` (Xvfb) and
  `terminals-windows.ps1`, with a stand-in for Claude Code (`Scripts/ci/terminals-agent`). The
  session is opened again on it; on Linux it asks where the cursor is before its terminal was ever
  shown, and must be answered. Then its terminal in place of the conversation, the block of a panel
  and its closing with Escape; a drawer opened, typed in, a second tab named, the question before
  closing it, its height, hidden and shown, the web view
  opened over it at its full width, a third tab closed while it has the keyboard; a tab dragged and
  another clicked twice with the real pointer, a file handed over as a drop hands it, the drawer at its
  highest in a narrow and low window; then a
  second launch on the same data, which must find the two tabs, the height and what the first shell
  showed. The shells run in the application (`VIBE_TERMINAL_HOST=off`): the second launch starts
  new ones under the old history.
- **To verify on a real machine:** the block and the agent's terminal with a real agent; shells
  the host kept running, taken back after a restart; the handle dragged with a mouse and by touch;
  focus after the drawer is hidden; Narrator and Orca on the tabs; a file dragged from the desktop's
  file manager onto a terminal and onto a tab.

## Creating, finding and answering (#497)

- **One presentation:** `NewSessionForm`, `AgentSwitchForm`, `QuickOpenForm`, `RequestCardForm` and
  `FloatingPanelForm` (`VibePresentation`) read the Mac's own models — `NewSessionModel`,
  `AgentSwitchModel`, `QuickOpenModel`, the pending requests, `FloatingRequestPanelModel` — and give
  values; the views draw them and call the models' commands. The Mac's views are unchanged.
- **In the window, not in dialogs:** the draft, Open Quickly, the switch of agent and the consent to
  a CLI's hooks are stages of the main area (`MainStage`), over the session, which stays in the
  window and is hidden. WinUI shows one `ContentDialog` at a time and stops the application on a
  second. Only the stage follows what is typed: the session under it is not laid out again. Asking
  for a new session or Open Quickly while a switch is open cancels the switch.
- **The draft:** a line of the sidebar, as on the Mac, left and found again. Its folder is typed,
  picked among the recent ones, dropped, or chosen in the system's picker: `IFileOpenDialog` with
  `FOS_PICKFOLDERS` on Windows, `GtkFileDialog` on Linux, which goes through the desktop's portal.
  Enter creates and launches, Alt+Enter adds to To Do, Shift+Enter starts a line, Escape discards.
- **Open Quickly is Ctrl+Shift+P, not the ticket's Ctrl+K:** Ctrl with a letter belongs to the
  terminal and the agent (#773, above), where Ctrl+K cuts to the end of the line. It shows ten rows
  at most, a window around the selection. The rows are native widgets made once (`QuickOpenList`),
  as the sidebar's list is: a letter lays out nothing.
- **The main actor is served at once:** GtkBackend runs Swift's main queue every 50 ms, swift-winui
  from a timer of 50 ms that grows to a second when nothing happens. A letter in Open Quickly comes
  back to the main actor two or three times: 110 to 160 ms on Linux, 155 to 180 ms on Windows, the
  main thread idle. `polyvibe_main_queue_serve` has the platform's own loop wait on what libdispatch
  signals its main queue with, a descriptor on Linux and an event on Windows, for every task of the
  application: 15 to 22 ms on both. The interface proof marks a letter's rows as given from the
  start of the frame that paints them (`CompositionTarget.rendering`): looking again after a
  millisecond, it could miss that frame and time another one, seconds later.
- **What is typed is never written over (Windows):** WinUI tells a change of text after a moment, and
  SwiftCrossUI's layouts put the model's text back in the field: "Background" typed fast became
  "Bac". `TypedText` keeps the field's own text while it holds something the model was not told, and
  the keys that send read it first. The composer of the conversation follows the same rule; what was
  typed for a session is told to that session when another is shown.
- **Every field follows that rule (#887):** `TextField` and `TextEditor` are Polyvibe's own, around
  SwiftCrossUI's, as `Button` is. They are given the text by reading the model itself. A copy of it
  taken for a layout (`ModelMirror`'s value, a row of the settings) is late by the letters typed
  since: SwiftCrossUI wrote it over them, on GTK too, and the caret went back to the start. A row of
  the settings holds both: `text`, compared to know whether to draw it again, and `get`, which the
  field reads. A `TextEditor` reads it once the layout is made: SwiftCrossUI observes what a layout
  reads, and would lay out again the field and every view around it at each key. The model is told lines that end with "\n", never WinUI's "\r". The CI types in the
  fields with real keys and reads the text and the caret back (`fields-windows.ps1`,
  `fields_linux.py`).
- **A key in the conversation draws its field and nothing else (#890):** the composer read
  `model.draft` while it was laid out, so that each key laid the whole window out: 85 % of the time
  of a key on Linux, in a conversation of one message as in one of 300. It follows the rule above;
  what is around its text (`ComposerSnapshot`) is observed by the composer alone, and a text the
  model puts there itself — a message sent, a command, a dictation — is written by a `ModelWatch`.
  The CI times real keys to their pixels (`latency-windows.ps1`, `latency_linux.py`).
- **The requests:** the palette is at the foot of the sidebar; Alt+Shift+P gives it the keyboard.
- **The floating panel:** drawn with the platform's own widgets, off by default as on the Mac, and
  shown when no window of Polyvibe has the keyboard. It is hidden, never destroyed; closing it hides
  it until the next request — under Wayland, closing it turns its setting off.
  Windows: `WS_EX_NOACTIVATE`, `WS_EX_TOOLWINDOW` and `HWND_TOPMOST`: neither showing nor clicking it
  takes the keyboard. The foreground is followed with `SetWinEventHook`.
  X11: a utility window with a user time of 0, mapped without `gtk_window_present`, then
  `_NET_WM_STATE_ABOVE` asked of the window manager once GDK has mapped it, as is its place: the
  bottom right of the main screen, then where it was left. A click gives it the
  keyboard, as any window.
  Wayland: no protocol GTK 4.14 speaks lets an application put a window above the others, nor open one
  without the keyboard being the compositor's choice. The panel is an ordinary window opened with the
  setting and kept open, whose content alone changes with the requests. To keep it above:
  - GNOME: Alt+Space on the panel, then "Always on Top";
  - KDE Plasma: Alt+F3 on the panel (Alt+Space is KRunner's), then "More Actions", "Keep Above
    Others". A window rule on its title keeps it so.
- **GTK's tooltips (#928):** up to 4.20 at least, GTK starts a tooltip's delay when the pointer leaves
  the window, if it has dropped the last one: it opened over the application in front, and the
  pointer coming to the panel moved it there, off the screen, with a `Gdk-CRITICAL`. The
  application's widgets have no tooltip while the pointer is over none of its windows
  (`polyvibe_tooltips_follow_pointer`); the web view's pages are WebKitGTK's, and are not covered.
- **Not ported:** a large paste turned into a file in the draft; the undo of Discard; the draft's
  symbol and colour; a preview of the option under the pointer; in the panel, the global
  shortcut ⌃⌥⌘P and an answer in free words, for which it opens the session; the panel's place from
  one launch to the next.
- **The interface proof:** `creation-linux.sh` (Xvfb, metacity) and `creation-windows.ps1` press real
  keys and click over 500 sessions: two sessions created from a real folder, one found with Open
  Quickly, its request answered from the palette, then from the panel while another application keeps
  the keyboard. `CreationProof` reports what is on screen, and stands in for the folder picker, a
  window of the system, and for the agent that asks. Open Quickly's limit of 100 ms is measured there
  on the release build, from the text to the frame with its rows painted, and in `DesktopCreationTests` without the
  window. The proof writes its report away from the main thread (#838): an atomic write waits for the
  disk, and searches of 100 to 210 ms were that wait, in `fsync`, the main thread having computed for
  6 to 11 ms. The application writes nothing on the main thread there.
- **To verify on a real machine:** the panel on GNOME and KDE under Wayland — that opening it with the
  setting leaves the keyboard alone, and "Always on Top" —, under KWin on X11, over a full-screen
  application and on several screens; the folder picker of each desktop; files dropped on the draft;
  an input method in the prompt; Narrator and Orca on the draft, the palette and the panel.

### The request of the session on screen (#886)

The palette leaves out the session on screen, which answers its own request in its conversation. The
Mac draws it there, under the call it is about; the conversation of Windows and Linux is a text, and
drew nothing: the composer said "Answer the request first" and nothing else did.

- **A card above the composer** (`ConversationRequestView`) shows the request the session is held by,
  whichever it is: the palette's own card (`RequestCardForm`), less the session's name, answered
  through the same `AppModel.answer(_:to:)`. "Answer in the Terminal" is always there. A long one
  scrolls. It never takes the keyboard by itself, so that a key typed as it comes allows nothing;
  Focus Pending Requests (Alt+Shift+P) gives it the keyboard when the palette has no card.
- **A dialog nobody reports** is said all the same (`AppModel.watchDialogs`): the screens of Claude
  Code and Codex are read each second while they write, and one that ends on a dialog three readings
  in a row (`AgentPanelRecognition.waitsForUser`), with no request known, stands as a request answered
  in the terminal only. The sidebar, the notifications and the card follow it as any other. It goes
  with the dialog, or as soon as the hooks report a request. Nothing is typed. A panel
  that came while the user looked at the agent's terminal is said in the conversation only. A request
  Codex reported and whose dialog is not told to be its own stays hidden, and does not hold this
  back. The diagnostics keep it (`dialog.unreported`, #915): where the dialog was left — a card, the
  terminal, the card of the agent's start, or a panel the application holds open, which may be the
  dialog itself — and whether a request was hidden, never a word of it. Only a card taken away is
  noted (`dialog.unreportedGone`). The Mac does not run this watch.
- **Several requests at once (#915).** Codex announces each as it comes, but shows one, then the
  last asked of those that wait (0.180): the queue's first is not always the one drawn. The dialog
  read off the screen says which it is, and that request's card is the one shown. A command taken
  away because one reported after it was drawn first is set aside until its tool or the turn ends:
  drawn after all, its review over late, it comes back with its card. While it is set aside, a
  dialog that fits it as well as the request answered gets no key; and once a key may have answered
  it, it waits for the screen to show something else before it comes back.
- **A question of the agent's start (#915)** was said only after the ten seconds of silence its hooks
  are given. The same watch reads it: three readings in a row that end on a dialog over the
  keys that take and leave it, no prompt at rest, bring that very request at once, taken away as it
  was: by the prompt at rest, the key that answers it, or the hooks' first word. The agent still
  starts, its composer closed. Answered, the same words left on screen by an agent slow to draw are
  not asked again for ten seconds.
- **The size a hidden terminal is read at.** An agent whose terminal was never shown was read at
  300 × 120, wider than its pseudoterminal. ConPTY ends a line by filling the last column: read
  wider, `1. Yes` and `2. No` ran into one line, no dialog of the real Codex 0.180 and Claude Code
  2.1.358 was recognised, and an answer other than a refusal was never typed. Under Windows the
  screen is read at the size its history was written for. The card's words
  come from the agent's report, whole, never from that screen, which only tells whose dialog is
  drawn: one taller than the terminal is read cut, names no Codex request, and no key is typed.
- **A dialog too tall for its terminal (#915).** Codex leaves out the end of a long command, or of
  many files, and says so right above its options: `[… 37 lines] ⌃a view all`. In the 24 rows of a
  terminal never shown, a script of some fifteen lines is enough, and every try was refused the same.
  For the time of the answer, the terminal is made tall enough for the whole dialog, which is then
  read, checked and answered as any other, and given its size back. Still cut, or past 200 lines, it
  is answered in the terminal. The Mac does not do this yet.
- **Tabs.** Codex draws none: `then<tab>echo` reads `thenecho`. The command reported is compared
  without its tabs too; should another one read the same, waiting or not, nothing is typed.
- **The approval mode of a launch** is in the diagnostics, by name: `approval`, `automatic`,
  `manual` or `cli`, read off the arguments.
- **The mode lasts as long as the session's process**, on the three systems. Codex applies
  `--approve-for-me` to the conversation it starts on, and reads `config.toml` again at `/new` and
  `/clear`: Auto was lost there, or gave way to the full access that file asked for. The mode is
  therefore said with `-c` options too — the reviewer, the policy, the sandbox — which win over the
  file until the process ends (tried on 0.153 and 0.179). Nothing is written in the user's
  `~/.codex`. The sandbox is `CodexLaunchSandbox`, on the three systems. It takes away nothing the
  user forbids to read, and in Manual never widens what they set. Auto is the workspace, even beside
  a sandbox set to read-only, as `--approve-for-me` has it. A permission profile of the user's keeps
  its name, and so what it forbids to read; what it writes past the workspace or in the folders
  Codex protects there (`.git`, `.codex`, `.agents`, `.aws`), and the network, are taken back by
  naming it again with `-c permissions.<name>={…}`. What is forbidden in every folder of the
  workspace follows a folder taken out of it; when it cannot — a relative folder, one whose name
  Codex would read as a pattern, limits under the former name `:project_roots` — the profile is not
  kept. No profile is made up: 0.179 refuses to resume a
  conversation whose profile it does not find. The name is kept rather than a copy: what the user
  changes in that profile during the session counts from the next `/new`, but for what was taken
  back. Without a profile it is Codex's `:workspace`, without what `[sandbox_workspace_write]` adds;
  when that table takes a temporary folder out, `sandbox_mode`, which keeps the whole table — in
  Manual, read-only if it adds anything too. Manual is read-only when the user's file, a project's
  or the conversation resumed is. A project may tighten the user's profile; a path that it names to
  open, and the user does not, is closed. One that names its own profile makes the session
  read-only, under the user's profile when there is one. A profile not understood, a project's
  touching it in another way, or a file that cannot be read makes the session read-only too, in both
  modes, and the session says over it that these permissions were not kept. On Windows with its
  sandbox off, Codex asks before each command under any of these (read in its sources, not tried).
  Codex 0.179 resumes a conversation with the reviewer it was left with: As Set in the CLI, one left
  in Auto is resumed with `user`, unless the user's file asks for the automatic review. An Auto
  chosen in Codex itself is dropped the same way.
- **A mode chosen since** applies when the session restarts. One started in Auto that is no longer to
  be says so — over its conversation or its terminal, and over the session on Windows and Linux —
  with Restart, which waits for the agent to be done; nothing restarts by itself. The mode of a
  launch is kept in the runtime document, for the Polyvibe that takes the session back. A session
  left running by a version that did not write it says nothing.
- **Why an answer was not typed** is in the diagnostics: `dialog`, beside `outcome: otherDialog`,
  says what the screen showed (`cutShort`, `unread`, `unknownRequest`…), never its words.
- **A report cut short** may only be refused, and the card says so.
- **A patch's paths on Windows.** Codex's dialog names the files with `\`, where the reading
  expected `/`: no edit could be allowed. In a Windows folder, told by its path, the two are one.
- **Not covered:** Antigravity's dialogs nobody reports, whose screens this reading does not know,
  and a dialog that names no key at its foot.
- **Proof:** `RealAgentRequestTests` has the published Codex and Claude Code draw their own dialogs —
  a command, an edit, a question, the folder's trust — in ConPTY and in a Linux terminal, against a
  stand-in of the model on 127.0.0.1, and answers them from the conversation. What each drew is an
  artifact of the workflow (`agent-requests-windows`, `agent-requests-linux`). The windows' own
  journey (`creation-windows.ps1`, `creation-linux.sh`) runs on the mock agent.

## Agents end to end (#505)

- **Agents npm installed (`claude.cmd`, `codex.cmd`):** `cmd.exe` runs them, ends a command at its
  first line break and reads 8191 characters at most. A first message that cannot be passed whole,
  or takes more than 1024 characters, is typed into the agent once its prompt is there
  (`PromptDelivery.typedMessageOnceReady`): its screen shows its prompt
  empty with no panel over it, twice in a row when its hooks have not reported, and again just
  before the first key. It takes the session's input as a coordinator's message does, and goes first.
  It is kept in `AgentLaunches/<session>` until then: an agent left running at a dialog is typed it
  by the next instance. After ten minutes it goes back to the composer.
  An agent that is a program is started as on the Mac.
- **What Polyvibe adds to such a launch** goes to files in `AgentLaunches/<session>`
  (`AgentLaunchFitting`): Claude Code's settings and instructions, by `--settings` and
  `--append-system-prompt-file`. Codex takes its options on the command line only; when they do not
  fit, its instructions are a file it is told to read.
- **When they go (#826):** once the session is archived — no command deletes one — and its process
  known to have ended; at launch, those of sessions archived or gone from the store. A closed session keeps its
  own, being one to resume. Nothing goes at launch when the store is unread or empty, or while the
  last run recorded an agent there; nor ever while another copy, or a host that does not answer, may
  run the agents. An agent that would not stop is written beside its files (`held-by.txt`), which
  stay as long as its process.
- **The hooks on Windows** are the application's own executable, `Polyvibe.exe --agent-hook <agent>
  <event>` (`AgentActivityHookProgram`), which writes the line the scripts write; what it keeps of
  the input is looked up in the scripts' own tables. Linux keeps the Mac's `/bin/sh` scripts.
  - Claude Code starts it without a shell (`args`, since 2.1.139). An older one, or one of
    unknown version, is given no hooks: its activity is then read from its screen.
  - Codex always goes through a shell, `cmd.exe` or PowerShell. Its command reads the same to both:
    `cmd.exe /d /s /c "call %VIBE_AGENT_HOOK% codex Stop"`. The path is in the environment, not in the
    command, whose fingerprint Codex keeps with its approval: moving or updating Polyvibe does not
    ask again.
- **No named pipe for the hooks, unlike the ticket:** they append to a file, as on the Mac. An agent
  outlives the application (ADR 0017), and what it reports meanwhile must be there at the next
  launch.
- **The tools:** an agent starts the application's executable as its bridge (`--browser-bridge`),
  which reaches the application by a Unix socket, or on Windows by a named pipe of the user's own
  (`ToolChannelConnection`, `ToolChannelListener`, which the Mac uses too). A bridge is admitted by
  its ancestry, as on the Mac. `vibe-sessions` and `vibe-browser` (#507) are served.
- **A conversation open in another program (#943):** Codex locks each conversation it writes, and
  refuses to resume one another process holds ("already has an active writer"): the ChatGPT
  application, whose own Codex outlives its window, or a `codex` in a terminal. Once the resumed
  agent has ended with an error, however long it took and at launch too, the last lines it printed
  are read (`ConversationOpenElsewhere`); when they say so, a dialog tells the user to quit that
  program and restart, one session after the other. An agent somebody typed into is left out; what
  the terminal answers of itself no longer counts as typing (`TerminalPaneModel.noteInput`). The
  session does not enter `resumeRefusals` (ADR 0010): its next restart resumes the same
  conversation. Nothing is relaunched, no program is stopped, the lock is not touched. The program
  is not named: what holds the lock is a `codex.exe`, not the application that started it. The Mac
  keeps ADR 0010's rule alone, and offers a new conversation with a summary.
- **Codex's consent** is a stage of the main area (#497). Codex starts once it is answered; closing
  the application answers "undecided".
- **Proof:** `DesktopAgentsTests` composes the application for real, on Windows and Linux, with
  stand-ins for both agents (`VibeStandInAgentFixture`) installed as npm does on Windows. They run
  the hooks and the bridge as the CLIs do. `Scripts/ci/check-agent-hooks.py` has the published Claude
  Code and Codex run the Windows hooks and read the instructions' file, against a stub model;
  `CodexHookTrustTests` has the published Codex approve them. No signed-in agent runs in the CI.
- **To verify on a real machine (#518):** both agents signed in, on a clean Windows 11 and Ubuntu
  24.04: the first turn, a request, the effort, closing and resuming; a coordinator and its child;
  the time `Polyvibe.exe` takes to start as a hook; the dialogs Codex draws on Windows.

## Dictation and reading aloud (#511)

The rules stay the Mac's: `DictationController` and `ReadAloudController` are not changed for the
port, apart from the identifier of the answer being read. `VibeDesktopSpeech` gives them the ports
WhisperKit, AVFoundation and Qwen3-TTS fill on the Mac.

- **Whisper:** whisper.cpp 1.9.6 (MIT), vendored by `Scripts/update-whisper.sh` as two C targets,
  `CWhisper` and `CWhisperCPU`, on the processor only. The two models are the Mac's, Small and
  Large v3 Turbo, in whisper.cpp's quantized files. `WhisperCppTranscriber.isSupported` says
  whether the processor can run it: without it there is no button.
- **The models** come from a pinned revision of their public repository, on demand. The size and
  the SHA-256 are checked while the file arrives under a `.partial` name; it takes its own name only
  whole and verified. A model is loaded at the first dictation, not at launch as on the Mac: it
  would hold hundreds of megabytes for users who never dictate.
- **Microphones:** WASAPI in shared mode on Windows; on Linux PulseAudio's simple API, which
  PipeWire serves too, loaded when it is used so that Polyvibe starts without it. Neither system
  asks the user as macOS does: the microphone is known by being opened, at the click, for eight
  seconds at most. A refusal says where to allow it, with a button to the settings page on Windows.
  A microphone unplugged ends the dictation: it is said, and what was heard is inserted. On Linux
  without a microphone, PulseAudio may give the sound of the speakers in its place.
- **Speed:** on the CI's runners, four processors, eleven seconds of speech take 6 s with Small and
  22 to 24 s with Large v3 Turbo; twice that when the language is left to be recognised. Large
  stays the default, as on the Mac. A transcription is given up on after ten minutes.
- **After a download** the user is notified when the window is not in front, and the microphone
  opens only on another click, as on the Mac.
- **The voice of Windows** is `Windows.Media.SpeechSynthesis`, called through its C++ ABI. A
  language with no installed voice is refused with what to check, never read by another
  language's voice.
  One synthesis is made at a time (#834): two at once in a process, as when a reading is stopped and
  another started, make Windows' engine end the whole process (`MSTTSEngine_OneCore`, 0xC0000409).
- **The voice of Linux** is Piper 1.9.2, under GPL-3.0 as is espeak-ng, its phonetics: neither can be
  linked into Polyvibe, nor is either in the repository or the packages. `PiperSpeechSynthesizer`
  runs it as a program of its own, the text on its input and the sound on its output, neither written
  to the disk, one run for each passage while the one before is heard. The standalone program of 2023 no longer receives
  fixes and is not used: the official Python package is, with the system's Python.
- **Nothing is installed in Python.** The packages are wheels, unpacked with the standard library in
  `SpeechModels/Piper`: neither pip nor venv, which Ubuntu leaves out, is needed. Python runs with
  `-I -S`, without the user's packages nor the distribution's, and with none of the user's variables.
  Python 3.12 (Ubuntu 24.04), 3.13 and 3.14 have their wheels; without one of them the settings say
  so and nothing is offered to download.
- **Piper is downloaded on a click** in Settings › Voice, which says what it weighs, where it comes
  from and its licence: 142 MB with a first voice, 63 MB for each other language. Each file is pinned
  in `PiperRelease`, address, size and SHA-256. Deleting it removes the program and every voice.
- **Languages of Piper:** French, English, German, Spanish, Italian, Portuguese and Russian. Its
  Chinese voice needs a model Piper downloads by itself, and it has no Japanese nor Korean voice.
- **In the window:** `SpeechPresentation` turns both controllers into a `SpeechPanel` of words and
  actions; `Polyvibe/Speech` draws it over the composer. What was said goes to the caret when the
  field has had the keyboard, otherwise to the end of the draft.
  The keyboard stays where the user has it by then. A recording is thrown away when the composer
  leaves the screen: another conversation, the agent's terminal, a new session, Open Quickly.
- **Not ported:** the spoken discussion (#357).
- **Simulated in the tests:** the runners have neither a microphone nor a sound card. A recording
  takes the microphone's place (`POLYVIBE_SPEECH_RECORDING`), and what is read is synthesized but
  not heard. `SpeechProof` drives the real window with it, on both systems.
- **To verify on a real machine:** a real microphone and its refusal on both systems; the sound of
  the voice; the notification; the time a dictation takes on an ordinary processor.

What is downloaded on Linux, and its licence. A voice is kept only when its recordings, and those of
the voice it was trained from, allow any use; Piper itself claims no right over voices.

| File | Licence |
| --- | --- |
| piper-tts 1.9.2, with espeak-ng | GPL-3.0-or-later |
| onnxruntime 1.32.0 | MIT |
| numpy 2.5.5 | BSD-3-Clause, and 0BSD, MIT, Zlib, CC0-1.0 for parts of it |
| protobuf 7.37.1 | BSD-3-Clause |
| packaging 26.4 | Apache-2.0 or BSD-2-Clause |
| flatbuffers 26.12.11 | Apache-2.0 |
| pathvalidate 3.3.1 | MIT |
| fr_FR siwis, medium | CC BY 4.0 (SIWIS, University of Edinburgh), from hifi_tts_92, CC BY 4.0 |
| en_US ljspeech, medium | public domain (LJ Speech), trained from scratch |
| de_DE thorsten, medium | CC0 (Thorsten-Voice), from rdh, CC0 |
| es_ES davefx, medium | CC0 (Nabu Casa voice datasets), from rdh, CC0 |
| it_IT paola, medium | CC0 (the same), from hifi_tts_92, CC BY 4.0 |
| pt_BR faber, medium | CC0 (the same), from hifi_tts_92, CC BY 4.0 |
| ru_RU dmitri, medium | CC0 (the same), from hifi_tts_92, CC BY 4.0 |

Left out for their licence, or that of the voice they come from: the voices trained from lessac
(research only), hfc_female (non-commercial), ryan, tom, gilles, and siwis low.

## Avatars (#510)

The library, the archives, the generation and the animation are the Mac's (ADR 0029, ADR 0032); the
pictures are read and drawn by each system.

- **Pictures:** `ImageCodec` reads, scales and writes with ImageIO on the Mac, WIC on Windows and
  gdk-pixbuf on Linux (`CDesktopImages`). The size is read from the header first: the limits of the
  Mac hold before anything is decoded, and a huge picture is refused, not loaded. Colour profiles
  are not applied: a picture in Display P3 looks slightly different from the Mac.
- **A flat background is removed** as on the Mac, by the same shared code: the magenta agents are
  asked to draw on is keyed out, without a question, as the Mac does. **One that is not flat is
  kept**: the Mac separates its subject with Vision, which has no equivalent here. The image is then
  shown whole; when one cell of a sheet is so, all its cells are, so that the expressions look
  alike; an archive's images follow the same rule. An expression drawn again whose background
  cannot go is refused when the others are cut out. `BackgroundRemoval.separatesSubjects` is the
  one difference.
- **Archives** are the same files everywhere. Each system's tests import what the other two wrote.
- **Files on disk** follow the Mac's layout, `Avatars` in the data folder, with `FileLock` and
  `AtomicFileWriter`.
- **In the panel** the avatar is beside the requests, at the bottom right, a button that folds and
  unfolds them. `FloatingPanelAvatar` gives `AvatarAnimator` the events the Mac's view gives it;
  nothing runs while the panel is hidden. Motion is reduced when the system asks for it:
  `gtk-enable-animations` on Linux, "Animation effects" on Windows. The panel can now stay on
  screen without a request, its avatar alone, as on the Mac. Under Wayland, where the panel is an
  ordinary window that stays open, the avatar moves as long as the panel is on, and that choice is
  not offered.
- **The page** is Settings › Notifications › Avatars, reached by "Manage Avatars…", with a way back.
  `AvatarPagePresentation` turns the library into an `AvatarPageForm` of lines and buttons, compared
  to know what to draw again; `AvatarLibraryPresentation` holds the decisions shared with the Mac.
- **Three traps of SwiftCrossUI** met by the page. Content wider than the window makes it and GTK
  resize the window in turn without end: the page scrolls sideways, and so asks for no width; its
  wheel is handed to the page below, which GTK would not do. A representable keeps the value it was
  made with: a picture goes through `AvatarSlot`, an object that stays the same. A row
  offers its first child an equal share of what the others' minimums leave, which can be less than
  its title needs even when the row has room for all: each button keeps its own size (`fixedSize`).
- **Different from the Mac:** the actions are buttons rather than a ••• menu; an archive is chosen
  in the file dialog, not dropped on the page.
- **Proof:** `CreationProof` checks that the avatar moves in the panel and folds it;
  `AvatarsProof` imports, keeps, uses and exports an archive in the real page. The system's file
  dialogs are answered for the user.
- **To verify on a real machine:** the file dialogs; the avatar on a screen at 150 %; a screen
  reader on the page; a generation with a real agent.

## Accessibility and languages (#500)

- **Narrator's crash (#787)** is still in the swift-winui pinned (0.2.2): `Upstream` in « UI
  Automation without killing the window ». The application's own apartment keeps it away, and the
  audit below reads the whole tree of the real window on each change to the interface.
- **Names.** SwiftCrossUI has no accessibility API and puts a button's text in a panel, where UI
  Automation does not look for a name: 14 of the 18 buttons of the main window had none. `Button`
  and `Toggle` of `Shell/AccessibleControls.swift` shadow SwiftCrossUI's in the whole target, so
  that a button without a name cannot be written by oversight. Menu items keep SwiftCrossUI's.
  GTK names a button after its text before any label given to it: `setLabel` drops that relation.
  A drop-down keeps the choice made as its name, and is described by what it chooses.
- **Announcements.** `Announcer.speak` was the Mac's alone. Linux calls `gtk_accessible_announce`
  (GTK 4.14), but not without the accessibility bus: GTK's test context takes over
  and has no such function, so that any announcement ended the application (a request, a session
  moved, the count of a search). The proof of the notifications runs without that bus too (#508).
  On Windows a notification needs an automation peer: the one XAML makes for an empty text of the
  window. A peer of the application's own, tried first, ended a client's walk of the window on
  itself: 2 elements read in place of the whole window.
- **Tab** put a tab in SwiftCrossUI's text editors on Linux and never left them: the prompt and the
  composer were traps for the keyboard. No text accepts it any more.
- **Contrast.** SwiftCrossUI's orange on white is at 2.3 to 1, its gray at 3.6. `DesktopPalette`
  replaces them, in the views and in the native controls; `DesktopDisplayTests` computes each
  pair. High contrast is read from `SPI_GETHIGHCONTRAST`, from the portal's `contrast`, and from
  the name of GTK's theme, which is how GNOME says it.
- **Larger text.** WinUI enlarges its text by itself, SwiftCrossUI's GTK sizes are in points of
  the application: the root font follows `gtk-xft-dpi`. The terminal's cells and glyphs are measured
  at that same resolution: Cairo's own layouts know 96 dots per inch only.
- **The audit** (`Scripts/ci/a11y-linux.sh`, `a11y-windows.ps1`, `a11y-check.py`) reads the real
  window from another process, over AT-SPI and UI Automation.
- **Languages.** The audit runs in the 16 translations and refuses a sentence of the catalogs left in
  English. Arabic is not mirrored: SwiftCrossUI has no layout from right to left.
- **To verify on a real machine:** what Narrator and Orca say aloud and in what order, Accessibility
  Insights, Windows' four contrast themes, the "Text size" setting of Windows, KDE.

## Packages (#513)

What a person downloads: `Polyvibe-windows-x64-setup.exe` and `Polyvibe-windows-x64.zip`,
`Polyvibe-linux-x86_64.AppImage` and `Polyvibe-linux-x86_64.tar.gz`. `Scripts/windows` and
`Scripts/linux` make them; `interface-proof.yml` runs the same scripts, and keeps the results as
artifacts. Nothing is signed yet (#514); the updates (#515) and the releases (#516) are below.

- **Windows, the installer:** Inno Setup 6.7.4, for the current user
  (`%LOCALAPPDATA%\Programs\Polyvibe`), without administrator rights nor a question about the folder:
  the agents' hooks and tools name the program, which stays at one path. Windows 10 1809 at least.
- **The Windows App Runtime** is not embedded in the application (« self-contained »), unlike the
  ticket: swift-winui starts it through Microsoft's bootstrapper, which looks for the installed
  package. **WebView2** comes with Windows 11.
- **When one of the two is missing**, the installer downloads Microsoft's own installer of it, checks
  it and runs it, before it writes any file (`PrepareToInstall`). Neither is in a package since #514,
  for the licences ([code signing](../code-signing.md#what-the-windows-files-carry) has the checks).
  If that fails nothing is installed, but for an update, which goes on without WebView2: the web view
  says what to install (#506). The portable archive sends its user to Microsoft's page:
  Polyvibe no longer installs the runtime at its first launch, as it did since #491.
  `components-windows.ps1` proves the refusals and the installation on a machine left without both.
- **Installing over a version:** the window must be closed first (`AppMutex`, the mutex of #756); a
  silent installation gives up while it is open. The agents left running are not stopped, which
  Restart Manager would do: Windows refuses to write over a program that runs but lets it be renamed,
  so the installer renames each file (`Polyvibe.exe.1.replaced`) just before it puts the new one in place.
  A program that reads the file, as an antivirus does, may refuse that for a moment (#925): it is
  tried again for ten seconds, shared by all the files. The programs and libraries, all at the top of
  the folder, are asked for before the first file is written: one still held then stops the
  installation, which says so and has changed nothing (exit code 7 when silent). A file held later than
  that, for longer, makes the installation fail as before, and the names are given back. The log has
  the file and Windows' error. The installer's window does not answer while it waits.
  Once renamed, the running host has its new name for Windows, and `ExecutablePeerVerifier` knows that suffix:
  the new version takes the host back. The renamed files go at the end, those in use at the next
  installation. One that fails or is cancelled gives them all their names back.
- **Uninstalling** removes the program and the name of its notifications (#508), and keeps the data (`%LOCALAPPDATA%\com.hadrienl.VibeManager`)
  and the secrets in the Credential Manager. The host and its agents are stopped, after a question.
  Nothing offers to erase the data.
- **Languages:** the installer speaks the 17, in the language of Windows. Hindi and Chinese are not in
  Inno Setup: their community translations are in `Scripts/windows/languages`. The messages they lack,
  in English then, are of features this installer does not use.
- **Linux, the AppImage:** appimagetool 1.9.1 and the static runtime 20251108, which needs no libfuse
  on the machine, only FUSE itself. It carries the program with the Swift runtime linked in, and
  nothing of the system's. The host started from an image mounts it for itself (#502) and goes on
  when the file is replaced. `ARGV0`, which the runtime sets, is taken out of the environment: zsh
  gives its value as their name to the programs it runs.
- **In the menu:** opened as an application, the AppImage installs its entry and its icon in
  `~/.local/share`, and does it again when it has moved or changed version. `TryExec` hides the entry
  once the image is deleted; `Polyvibe-linux-x86_64.AppImage --uninstall` removes both. A copy on
  data of its own (`VIBE_DATA_DIRECTORY`) installs nothing, and a program installed from the `tar.gz`
  keeps its entry.
- **The `tar.gz`:** `install.sh` (#493), now installed with the program for its `--uninstall`. No
  `.deb`: it was optional, and would need a repository to be updated.
- **The system's libraries on Linux** are listed in `Scripts/linux/system-libraries.txt`, and the
  packaging fails on any other. `libxml2.so.2` was one: only `XMLParser` needed it, for the European
  Central Bank's rates, and Ubuntu 26.04 has `libxml2.so.16` in its place, so Polyvibe would not have
  started there. Outside the Mac those rates are now read without it.
- **A session of `URLSession` is never let go of on Linux** (`keptOnLinux`): with the curl of Fedora 43
  and 44, Foundation ends the process when one is freed, at the first fetch of the models' prices
  (swiftlang/swift-corelibs-foundation#5203, open). Ubuntu 24.04's curl does not show it. A new
  `URLSession(configuration:)` in a shared module must call it.
- **On Windows**, `Scripts/ci/check-windows-libraries.py` reads what each program and DLL of the package
  imports: all of it must be in the package or be Windows' own.
- **`README.txt` and `LISEZMOI.txt`**, the same text in English and in French, in the portable archive
  and in the `tar.gz`, say how to start, replace and remove Polyvibe, and what is not ported yet: to be
  kept true, both, by the tickets that port it.
- **The version** is the Mac's (`MARKETING_VERSION`) unless the release gives one. It is in the
  executable's resources on Windows, with the icon (rcedit 2.0.0), and in an `Info.plist` beside the
  program on both, which Foundation reads as on the Mac. That file has no identifier: Foundation would
  name the user's defaults after it.
- **Licences:** `THIRD-PARTY-NOTICES.txt` is written while packaging, from the checkouts of the
  packages built and `Scripts/licenses` for the rest. A dependency nobody has classed stops the
  packaging. The packages are under MIT, BSD, Apache 2.0 or similar licences. The AppImage's runtime
  has libfuse (LGPL 2.1) linked in; its sources, and how to build it again, are public and named
  there. Microsoft's files that remain, the Visual C++ runtime and the Windows App Runtime's
  bootstrapper, are redistributed unmodified, as their terms allow. Inno Setup,
  appimagetool and rcedit are free, and stay on the machine that packages, but for Inno Setup's own
  installer code, whose licence allows it.
- **Opened from the Start menu or Explorer**, a Windows program has no standard error, and Foundation's
  `FileHandle.standardError` then ends the process: since #756 Polyvibe wrote a line there at every
  launch and closed at once. The CI had not seen it, its runs redirecting that output;
  `installer-windows.ps1` redirects nothing.
- **Proof in the CI:** `installer-windows.ps1` installs as a user who is no administrator, installs over
  a version whose program still runs, with its files held for good and then for a moment, opens each,
  and uninstalls. `appimage-linux.sh` does the same
  with the real AppImage, mounted, and `shell-linux.sh` runs on it. `distribution-linux.sh` opens the
  package on Ubuntu 24.04 and 26.04, Fedora 43 and 44, with the declared libraries only;
  `distributions-linux.sh` runs the four at once, shows their output as it comes, and fails the one
  that passes its limit, saying at which step. That a new version takes its host back is
  `WindowsReplacedHostTests`.
- **To verify on a real machine (#518):** the installer's windows, SmartScreen, a Windows 10 1809
  without WebView2 nor the Windows App Runtime, the icon in the taskbar, GNOME's and KDE's menus, and
  FUSE on Fedora.

## Updates (#515)

The Mac's port `SoftwareUpdating` (ADR 0033) has two more adapters, in `VibeDesktopComposition/Updates`:
`WinSparkleSoftwareUpdater` and `AppImageSoftwareUpdater`. What comes before Polyvibe quits is the
Mac's own rule, `DecideUpdateRelaunch`, through `UpdateRelauncher`: agents left running go on in their
host and the next version takes them back; a version that speaks another protocol of the host says so,
and stops them only if the user agrees. That question also comes at an ordinary quit, when a version
put off is about to be installed.

- **A key of its own** signs the updates of Windows and Linux, an Ed25519 pair in Sparkle's format:
  the Mac's can then be renewed alone, and neither release job holds the other's. The packages carry
  the public half, given to the packaging scripts as `POLYVIBE_UPDATE_PUBLIC_KEY`. Without it a
  package looks for nothing, and Settings says why. `docs/operations.md` says how to make the pair.
- **The feeds** are computed with the Mac's, from the published releases, by the same workflow:
  `appcast-windows.xml`, `appcast-windows-unstable.xml` (WinSparkle knows no channel, so the release
  candidates have a feed of their own) and `appcast-linux.json` (the Linux packages have no XML
  parser, see "Packages (#513)"). `Scripts/sign-desktop-update.py` writes the item of each release,
  `Polyvibe-<version>-<platform>.update.json`. A wrong item leaves its version out, never the Mac's
  feed.
- **Windows:** WinSparkle 0.9.4 (MIT), the publisher's DLL, pinned, opened from the program's folder.
  It looks, shows, downloads and checks the signature in its own windows. Polyvibe then starts the
  installer itself, as the last thing it does: silent, it waits for the window's mutex to go, replaces
  the files as any installation over a version, and opens Polyvibe again, the version before if it
  failed. Polyvibe also says when to look: WinSparkle's own timer ends at the first check without a
  network, and does not read a setting changed. The installer says its version, its build and the host's protocol in its version resource,
  which the signature covers: an older one, offered under a higher number, is refused.
  It may wait for days in the temporary folder after Later: its SHA-256, read as WinSparkle has just
  checked it, is compared before Polyvibe quits for it and again just before it runs.
- **No `minimumSystemVersion` in the Windows feed:** `Polyvibe.exe` has no manifest naming Windows 10,
  so Windows tells WinSparkle it runs on Windows 8 and every version would be dropped as too recent.
  The installer checks the minimum itself (`MinVersion`).
- **Limits of WinSparkle:** it downloads nothing unasked, so Settings has no such choice on Windows; its
  windows are in English for Hindi, which it does not have.
- **The portable archive** updates by the installer: Polyvibe is then installed for the user, and the
  folder it ran from is left as it is. The host only knows the program it was started from, so the
  agents cannot be left running: Polyvibe says so first, as for another protocol.
- **Linux, the AppImage:** the feed's signature covers a version, its build, its host's protocol, its
  length and its SHA-256, checked with swift-crypto before a word is said of it. The image is
  downloaded beside the one running, read again from the disk, then renamed over it: whoever opens it
  finds one or the other, whole. That is the last thing Polyvibe does before it ends, since a quit can
  be cancelled. The running copy and the host keep the image they opened. `$APPIMAGE` is only
  believed when the program runs from that image: a terminal inside another application's AppImage
  has the other's.
- **The notes of a version and its channel** are not signed on Linux. The notes are shown as text; a
  version with a suffix (`1.2.0-rc.1`) is a candidate whatever the feed says.
- **A copy that cannot be replaced** (the `tar.gz`, an AppImage in a folder its user cannot write in)
  is told of the version, with its page on GitHub, made from the signed version and not read from the
  feed.
- **Proof in the CI:** `update-windows.ps1` and `update-linux.sh`, with a key made for the test and a
  feed on the runner: a changed archive refused, then N to N+1 from the application, an agent running
  in the host, which the new version takes back. The Windows script presses WinSparkle's own buttons.
- **To verify on a real machine (#518):** SmartScreen and an antivirus on the downloaded installer,
  WinSparkle's windows in dark mode and at 150 %, an AppImage updated under GNOME and KDE on Wayland.

## Releases (#516)

A tag `v<version>` builds the three platforms in `release.yml`, and their files go in one draft on
GitHub Releases, published by hand (ADR 0021).

- **One draft, made last.** The Mac's script no longer drafts in the workflow: it hands its files to the
  job `draft`, which waits for the three platforms and for the Windows, Linux and Interface proof
  workflows to be green on the commit. A platform that fails leaves nothing to publish, and the files
  of the others as artifacts of the run; « Re-run failed jobs » makes it again, then the draft. GitHub
  has no way to forbid publishing an incomplete draft: while the files are sent its title says not to,
  and it is deleted if they do not all arrive. By hand from the
  maintainer's Mac, `release.sh` still drafts the Mac's files alone.
- **What the draft is checked for** (`Scripts/draft-release.sh`): the files expected and no other, each
  one's SHA-256, and what the feeds will read of them. A wrong item of the Mac's would stop its feed.
- **Keys apart from builds:** Polyvibe is built by jobs without any secret; the jobs `windows` and
  `linux`, in the `release` environment, then sign. They ask for an approval of their own, once the
  builds have ended. Only the last job may write to the repository.
- **Without SignPath nor an update key,** a version goes out all the same: unsigned, and looking for no
  update, which Settings and the release's page say. Half of a configuration fails.
- **The Mac's users:** their feed is computed from `Polyvibe-<version>.appcast.json` alone. A test
  holds it to the same bytes with and without the files of Windows and Linux
  (`macFeedIgnoresDesktopFiles`). The Mac's build of a candidate is offered on the Unstable channel,
  as before.
- **Dry run:** a pull request that touches the packaging runs the same Windows and Linux jobs, without
  the environment, then every check of the draft, on the real files and on wrong ones
  (`Scripts/ci/release-dry-run.sh`).
- **A beta's packages:** the same run, by hand, on a branch and under a version given
  (`gh workflow run release.yml --ref <branch> -f version=2.0.0-beta.1`): unsigned, without an update
  key, and nothing drafted. A version without a suffix is refused. The build number is the branch's
  number of commits: the final version, on `main` once the branch is merged there with all its
  commits, has a higher one.
- **Local builds:** `Scripts/windows/local-build.ps1` and `Scripts/linux/local-build.sh`, named after
  the branch's ticket in the window's title (`CFBundleDisplayName` in `Info.plist`).
- **WinGet:** `Scripts/windows/winget-manifest.py` writes the manifest of each version, an artifact of
  the run. It is submitted by hand, for a final version. Nothing of the kind on Linux in 2.0.0.
- **Only a real tag will show:** the Mac's files handed over, the approvals, SignPath, the update key in
  the environment, the draft itself.

## Site, documentation and support (#517)

- **The page offers what is published, and nothing else.** `site/build.mjs` looks for the newest
  release holding both files of a system; without one, a Windows or Linux visitor is told the version
  is not published, and no link to such a file is written. The publication of a release rebuilds the
  page, so nothing is edited by hand. Without JavaScript, or on a phone, the page is the Mac's.
- **One page of differences**, `site/docs/<lang>/windows-linux.html`, in English and French: every
  ticket that ports a missing feature removes its row.
- **Screenshots** come from the « Interface proof » artifacts, cropped to the window: Windows Server
  2025 and GTK 4 on a virtual display, which their captions say. Captures of a real Windows 11 and a
  real GNOME replace them after #518.

## Notifications and alert sounds (#508)

`DesktopRequestNotifier` (`VibeDesktopComposition`) is the Mac's `SystemRequestNotifier` over a small
port, `DesktopNotificationCenter`, which the application implements with each system's calls: what is
said, when, and what an answer does are common, and tested without a system.

- **What a notification does.** A click shows the request in the palette, as on the Mac; an "Open
  Session" button leads to its session; "Allow" and "Refuse" are there when the Mac offers them, and
  answer without bringing the window forward. An outcome replaces the one before for the same
  session. The automatic archive's runs (#408) are told too, silently, and their switch is on the
  archive's page; a click brings the application forward, its report having no window here. The
  downloads of #511 use the same way, and their temporary hook is gone.
- **Windows: `Windows.UI.Notifications`, not `AppNotificationManager`** as the ticket named it.
  `AppNotificationManager` belongs to the Windows App SDK, which swift-winui does not project, and
  for an application without a package it registers a COM server of its own that *starts* the
  executable. The system's own API, called through its COM interfaces in C++
  (`CSystemNotification`), shows the same toasts. The application's name and icon are a key of the
  user's registry (`AppUserModelId`); the answers come from the banner and from the notification
  center by a COM class the running process registers, one for each copy (its CLSID comes from the
  identifier). Toasts are taken away on quitting: nobody would hear a click on them.
  A click does not always bring along the right to come forward: refused, the application sends an
  input that moves nothing, which gives it, and asks again. A copy on a
  folder of its own also removes its key.
  When Windows' notification service does not answer, at launch or later (#839), the application asks
  again every five seconds, off the window's thread, then shows the requests that still wait and
  takes away the toasts answered meanwhile; the palette and the number go on meanwhile.
  It asks by making a notifier, which the service refuses while it is stopped. The notifier's setting
  says nothing of the service: until a copy has shown a first toast, Windows does not find it.
  A toast Windows does not take leaves its sound to the application, unless Do Not Disturb is on:
  read then from what the shell publishes, as Windows 11's own question starts the service again. A
  request refused while the service answers is tried once more, then given up.
- **Linux: `GNotification`**, with an action of the application, which carries the click's activation
  token: Wayland lets the window come forward. KDE gives that token in a signal GLib drops, up to
  2.86 at least (Ubuntu 24.04 has 2.80): the application listens to it itself. GNOME shows the
  notification only for an application whose `.desktop` file is installed (#493). A session renamed keeps its former name in the notification already
  there: whether it is still shown is not known, and one dismissed must not come back.
- **Sounds.** Played by the application, as no toast plays a file of the user's without a package,
  and no Linux desktop plays one with a GNotification. The default is the notifications' sound of
  Windows' scheme, and `message-new-instant` of the desktop's sound theme on Linux, or its beep.
  Imports are read by Media Foundation and by GStreamer, loaded when a file is read: the N editions
  of Windows and a bare Linux start without them. M4A is not promised on Linux, where its decoder is
  not installed by default: the message names WAV and MP3. Without a decoder, only a WAV of one
  channel and 16 bits is read.
- **What an agent wrote** is cut at 400 characters, as Windows refuses a large toast; "Allow" is not
  offered for a command cut. KDE's service reads the body as markup, where a `<` would hide a part of
  a command: it is escaped there, and left as it is for GNOME.
- **Do Not Disturb.** The system decides for the notification; the application asks before it plays.
  Windows 11 says it (`NotificationMode`). Windows 10 has no API: the state is read from the shell's
  undocumented `WNF_SHEL_QUIETHOURS_ACTIVE_PROFILE_CHANGED`. Where neither answers, the application
  plays nothing and the toast carries the system's sound, which the system silences. GNOME's setting
  (`show-banners`, and the application's own switches) and KDE's `Inhibited` property are read on
  Linux; another desktop is taken as audible.
- **The number.** A red disc drawn in memory over the taskbar's button (`ITaskbarList3`), "9+" past
  nine, described for screen readers; `com.canonical.Unity.LauncherEntry` on Linux, which Ubuntu's
  dock and KDE show and GNOME alone does not. No `StatusNotifierItem`: the ticket made it optional,
  GNOME does not show it, and it would say nothing more.
- **The sounds' page** has the Mac's: composing with an agent, importing, renaming, deleting,
  changing and its versions. Export goes through the avatars' panel (#510). Not ported: the drawn wave. Windows' own sounds are in the
  list of Notifications, not on this page. A row's buttons go on as many lines as they need
  (`SettingsRow.buttonLines`): a page wider than its window at its narrowest very probably makes
  SwiftCrossUI and GTK lay each other out without end (#510). No width is imposed on the window; a
  test checks the texts of one line in the 17 languages, and the Linux proof opens both pages.
- **"Allow" from the lock screen** is refused, as on the Mac: the application asks whether the
  session is locked when the answer arrives (`WTSSessionInfoEx` on Windows, systemd's `LockedHint`
  on Linux, which GNOME and KDE set), and opens the session instead; the request waits. No document
  of Microsoft's says whether a toast's button works there. GNOME draws none on its lock screen.
  "Refuse" is taken, as on the Mac.
- **Lock screen.** Windows may show a toast's text there, and has no way for an application to hide
  it alone; the content is the kind of request unless the user chooses more.
- **Proofs.** `notifications-linux.sh` answers as KDE's service then GNOME's (`notification-server.py`)
  and measures the pitch of what the sound server plays. `notifications-windows.ps1` reads the toasts
  back from Windows' notification center, clicks a real banner, turns Do Not Disturb on by the
  notification center's bell, and gives the other answers by the COM class, as Windows does. UI
  Automation sees nothing of the shell's windows there: they are found by their place. With
  `-ServiceStopped` it stops Windows' notification service before the launch, then starts it again.
- **To verify on a real machine:** a click in Windows' notification center, and one under a real
  GNOME and a real KDE; Do Not Disturb on Windows 10 and on both desktops; the sounds heard; the
  taskbar's number at several scales, and after Explorer starts again; the lock screen: what is
  shown there, and that "Allow" does not answer from it.
