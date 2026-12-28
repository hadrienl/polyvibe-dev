# Operations: recovering, and what Polyvibe does not do

Linked from Help → Troubleshooting. Each section starts from a symptom. When none fits, Help →
Export Diagnostics… produces a file to attach to an issue: the sheet shows all of it before it is
saved, and it holds no prompt, note, session name, folder name or terminal content
([ADR 0020](architecture/0020-diagnostics.md)).

## Where things are

| What | Where |
|---|---|
| Sessions, and the backup of the previous version | `~/Library/Application Support/com.hadrienl.VibeManager/sessions.json`, `sessions.backup.json` |
| Damaged stores kept for inspection | `…/com.hadrienl.VibeManager/sessions.corrupt-<uuid>.json` |
| What the last run was running | `…/com.hadrienl.VibeManager/runtime.json` |
| Notes | `…/com.hadrienl.VibeManager/Notes/<session>.txt` |
| Side terminals of each session: tabs, and what each showed (#43) | `…/com.hadrienl.VibeManager/Terminals/<session>/drawer.json`, `<terminal>.scrollback` — out of backups; Settings › Terminals turns the histories off and erases them |
| Session journals: resources, transcript cursors, summary lines written before #572 | `…/com.hadrienl.VibeManager/Journal/<session>.json` |
| Names given to groups of the sidebar | `…/com.hadrienl.VibeManager/folders.json` |
| Project icons of the sessions | `…/com.hadrienl.VibeManager/Icons/<sha256>.png` |
| Prompt templates | `…/com.hadrienl.VibeManager/templates.json` |
| Ticket resolvers (#89) | `…/com.hadrienl.VibeManager/ticket-resolvers.json` |
| Usage figures | `…/com.hadrienl.VibeManager/Usage/` |
| Diagnostics log | `~/Library/Logs/Vibe Manager/app.jsonl`, `host.jsonl`, and the salt of the session pseudonyms, `.salt` |
| Preferences | `~/Library/Preferences/eu.hadrien.VibeManager.plist` |
| The terminal host's socket and lock | `$TMPDIR/vibe-manager/<hash of the data folder>/` |

The data folder keeps the application's first identifier, `com.hadrienl.VibeManager`, so that the
sessions stored before it became `eu.hadrien.VibeManager` are still found.

Every file is readable only by you (`0600`), every folder `0700`; the application brings its folders
back to that at launch if a backup restored them otherwise.

## Recovering

### "Sessions unavailable", or a banner saying the store is damaged

The store could not be read. If a valid backup exists, **Restore Backup** puts back the previous
version: the damaged file is kept beside it as `sessions.corrupt-<uuid>.json`, never deleted, and a
store written by a newer version of the application is never rewound
([ADR 0002](architecture/0002-session-persistence.md)). Without a backup, quit, move
`sessions.json` aside, and relaunch: the application starts empty, and the moved file is what an
issue should carry — by hand, because it holds your sessions.

### The application believes another copy is running, or offers to restore on every launch

`runtime.json` describes the last run. Quit, delete it, relaunch: the sessions stay in the store,
closed, and Restart puts each back to work. Nothing else reads that file.

### Agents kept running cannot be reattached ("could not reattach")

The terminal host is alive and holds them, but will not serve this copy: another copy is attached,
or it did not answer in time. **Try Again** in the banner asks once more. If it never answers:

```sh
pkill -f -- 'Polyvibe --terminal-host'
```

This stops the host, and **the agents it kept stop with it**: their conversations are resumed at the
next launch where the agent supports it, and what they were in the middle of is lost.

### Full Disk Access, or a folder permission, is asked for again and again

macOS ties permissions to the application's signature. A release is signed with a Developer ID and
keeps them across updates. A development build signed ad hoc gets a new identity at every build:
put a team in `Configuration/Local.xcconfig` (see the README). To start over from nothing:

```sh
tccutil reset SystemPolicyAllFiles eu.hadrien.VibeManager
```

### Settings say "Not granted", and the switch is on

The application learns the access by opening a file only it unlocks: TCC's system database. By hand,
from a terminal of Polyvibe, whose agents answer as the application does:

```sh
head -c 15 "/Library/Application Support/com.apple.TCC/TCC.db"   # "SQLite format 3" when granted
```

Refused while the switch is on: the switch belongs to another signature of Polyvibe. Remove the
entry with **−**, add `/Applications/Polyvibe.app` with **+**, and let the background process
restart (below). Before #225, the application read the user's database, which macOS 27 no longer
shows at all, and said "Not granted" to everyone.

### Full Disk Access is granted, and agents are still asked

Each process keeps the access it had when it started, and the agents inherit theirs from the
background process that runs them, which outlives the application (ADR 0010, #76). Settings →
Privacy shows what each process has: **Restart When Idle** lets that process go once its last
agent ends, **Restart Now…** stops the agents it names and resumes them. When no agent runs, it
restarts by itself.

System Settings may list several "Polyvibe": each signature is a separate entry, and nothing
tells them apart. It only happens to whoever runs several builds — Debug, Apple Development,
Developer ID — so the application says nothing about it (#151): reveal the copy in use in the
Finder and drag it into the list.

To see what TCC decides — `/usr/bin/log`, since zsh has a `log` of its own:

```sh
/usr/bin/log stream --info --predicate 'subsystem == "com.apple.TCC" AND eventMessage CONTAINS "AUTHREQ_RESULT"'
```

`authValue=2` is allowed, `authValue=0` denied. A process whose access was settled at its start asks
nothing more, so a read that shows no line at all is answered from that.

### An agent is not found

Settings, or the New Session sheet, show why: not installed, not executable, too old, not signed
in. **Detect Again** after installing or signing in. When it lives somewhere the application does
not look — the login shell's `PATH` is asked as a last resort — set its path in Settings.

### Working on a copy that must not touch your sessions

```sh
VIBE_DATA_DIRECTORY=/tmp/vibe-copy open -n "/Applications/Polyvibe.app"
```

The copy has its own store, runtime document, notes, logs (`<folder>/Logs`), preferences and
terminal host. `VIBE_ENABLE_MOCK_AGENT=1` adds an agent that needs no account, `only` offers it
alone.

### An update is not offered

Polyvibe → Check for Updates…, or Settings → Updates, says why when this copy does not update
itself: a build of the source (only a copy downloaded from GitHub does), an isolated copy
(`VIBE_DATA_DIRECTORY`), or `VIBE_UPDATES=off`. A release candidate is only offered on the
Unstable channel. The feed is `https://polyvibe.dev/appcast.xml`: a version
missing from it was not published, or the Appcast workflow failed — run it again from the Actions
tab. An update that cannot be installed can always be downloaded as a disk image from GitHub
Releases and dragged over the application.

On Windows and Linux the same menu is under Help. A package made without the public key says that it
does not update itself; on Linux only the AppImage replaces itself, where its user can write. The
feeds are `appcast-windows.xml`, `appcast-windows-unstable.xml` and `appcast-linux.json`, at the same
address, and an update Windows could not install leaves its log in `%TEMP%` (`Setup Log….txt`).

### Something else

Help → Export Diagnostics…, then open an issue with the file. On Windows and Linux the file is
saved without a preview: open it and read it before attaching it. On Windows it also holds
`crashes/windows-errors.txt`: the module, the exception code and the offset of the crashes and hangs
of Polyvibe that Windows recorded in the last 30 days, without any path or account (#905). For a
problem that comes back, turn on Settings → Privacy → Detailed log first: it records the commands
used and the states of the sessions, never a text or a name.

On Windows, while the detailed log is on, a crash may also leave a file in `CrashDumps`, in the data
folder: Settings → Privacy → Show Crash Files. Three at most, never sent, and not in the export: it
may contain fragments of the sessions, so **never attach it to a public issue**. To read one, take
`Polyvibe.pdb` from the artifact `symbols-windows` of the run that made the version (kept 90 days),
then:

```
cdb -z <file.dmp> -y "<folder of Polyvibe.pdb>;srv*<cache>*https://msdl.microsoft.com/download/symbols" -i "<folder of Polyvibe.exe>;srv*<cache>*https://msdl.microsoft.com/download/symbols" -c ".ecxr; kc 60; ~*kc; q"
```

`<cache>` is another folder than the one of `Polyvibe.pdb`: in a cache, the debugger no longer sees a
file put there by hand, and Polyvibe's functions have no name.

On the Mac, `defaults write
eu.hadrien.VibeManager DiagnosticsVerbose -bool YES` adds debug events to the log — made of the
same types as the others: verbose is not indiscreet — and turns on the main-thread hang detector.

A development build also publishes `perf.bodyEvaluations` every ten seconds: how many times the
window, the sidebar, its rows, each session's terminal slot and the conversations had their `body`
evaluated. An agent working in a hidden session must leave the window's count at zero (#254). The
`ui.activityApplied` signpost times one transition of an agent's activity on the main thread.

## Rotating the update key

The EdDSA key signs every update (ADR 0033). Its private half is in the maintainer's login
keychain, in a copy kept offline, and in the secret `SPARKLE_ED_PRIVATE_KEY` of the `release`
environment. If it is lost or leaked:

1. `generate_keys --account vibe-manager-next` (from the Sparkle release pinned in
   `Scripts/release.sh`) makes a new pair; keep the private half offline and put it in the secret.
2. Put the new public key in `VIBE_UPDATE_PUBLIC_KEY` (`Configuration/Shared.xcconfig`) and
   release. Sparkle accepts that version from the copies in the field on the strength of its
   Developer ID signature, which has not changed; `release.sh` checks its archive against the new
   key it carries.
3. Every later version is signed with the new key alone.

Never change the key on the day the Developer ID certificate is renewed: Sparkle lets one of the
two change at a time, not both. The designated requirement names the team, not the certificate,
so renewing the certificate alone changes nothing.

### The key of Windows and Linux

Another pair signs the updates of Windows and Linux (ADR 0047, "Updates (#515)").

1. `Scripts/sign-desktop-update.py keys <folder>` makes it, in a folder outside the repository. Keep
   the private half offline, and put it in the secret `DESKTOP_UPDATE_ED_PRIVATE_KEY` of the
   `release` environment.
2. The public half goes to the packaging scripts, as `POLYVIBE_UPDATE_PUBLIC_KEY`: a variable of the
   **repository** (Settings → Secrets and variables → Actions → Variables), not of the environment. It
   is no secret, and the jobs that build read it without entering the environment.
3. The release workflow then signs each update (`Scripts/sign-release-update.py`). With one half and
   not the other, or a pair that does not match, it fails and nothing is drafted.

Without either, versions go out all the same and look for no update: whoever has one must download the
next by hand, once.

Nothing else vouches for these packages while they have no code signature (#514): a copy in the field
accepts no update signed with another key. If the private half is lost, its users must download the
next version themselves; if it leaks, say so in the release's page as well.

## Uninstalling completely

Quit the application, choosing Stop All if it asks, then:

```sh
rm -rf "/Applications/Polyvibe.app" \
  ~/Library/Application\ Support/com.hadrienl.VibeManager \
  ~/Library/Logs/Vibe\ Manager \
  ~/Library/Saved\ Application\ State/eu.hadrien.VibeManager.savedState \
  "$TMPDIR/vibe-manager"
defaults delete eu.hadrien.VibeManager
defaults delete com.hadrienl.VibeManager.isolated 2>/dev/null
tccutil reset All eu.hadrien.VibeManager
```

The agents' own files — `~/.claude`, `~/.codex` — belong to them and are left alone.

## Known limits

- **VoiceOver reads the terminal's visible screen**, and the last lines on demand (⌃⌥⌘O), not a
  full-screen program element by element ([accessibility](accessibility.md)).
- **A restart or a logout stops the agents.** Keep Running survives quitting the application, not
  the session of the Mac.
- **The application and its terminal host killed together** (`killall -9`) leave the agents
  running until the next launch, which finds and stops them. It is the one case where a process
  outlives both; a host that dies alone has its agents stopped at once by the application.
- **The initial prompt is visible to `ps`** for your own user, as an argument of the agent: passing
  it otherwise would change how the CLIs run. A process of your user can read the store and the
  terminals anyway (security review A5).
- **A process of your own user can read the terminals** (`/dev/ttys*`), as with any terminal.
- **An agent taken back after a relaunch is no longer observed**: a resume identifier it had not
  written before the quit is not captured.
- **No downgrade.** A store written by a newer version is refused by an older one, never rewound.
- **No automatic update.** Updates are downloaded from GitHub Releases; agents kept running survive
  the update ([ADR 0021](architecture/0021-distribution.md)).
- **macOS 14 or later.**
- **No App Sandbox**: an agent needs to run tools and read the folders it is given
  ([ADR 0001](architecture/0001-project-foundation.md)).
- **The agents' permissions are theirs.** What Claude Code or Codex may do inside a session is
  their own configuration; Polyvibe neither widens nor narrows it.
- **Each terminal keeps 5,000 lines** on screen and in its history (about 17 MB for a full one of
  120 columns): many long-running sessions add up. Only the drawer of the session on screen is
  drawn; the side terminals of the others keep their history in the terminal host.
- **A side terminal comes back as a new shell.** Reopening a session, or relaunching after a plain
  quit or a crash, restarts each of its side terminals in the folder it was in, under what it
  showed: what was running in it is not running any more, and nothing is run again. Only Keep
  Running leaves them working, with their session's agent.
- **Closing a session stops its side terminals**, a dev server started in one included; switching
  its agent does not.
- **At most eight side terminals per session.**
