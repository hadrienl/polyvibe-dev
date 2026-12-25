# Release checklist

Reproducible, in two parts: what the scripts check, and what a person has to. A release stays a
draft on GitHub Releases until every box of both is ticked; the draft's notes get the filled-in
copy of this list, figures included.

Copy this into the draft, **below** the line `<!-- release-checklist -->` that `release.sh` put at
its end, then tick as you go.
What is above that line is what the update window shows (ADR 0033); what is below stays on
GitHub.

## Before

- [ ] `main` is where the release is cut from, pushed, and CI is green on its last commit.
- [ ] The `ui-smoke` workflow is green on that commit (Actions → CI → Run workflow, if it has not
      run since).
- [ ] The Windows, Linux and Interface proof workflows are green on that commit. The Release workflow
      waits for them, three hours at most, and drafts nothing without them. A later merge into
      `main` does not cancel them. It does cancel CI, the Mac's: **merge nothing into `main` until CI
      has ended** on that commit.
- [ ] The model prices shipped for a first launch offline are fresh: `Scripts/update-model-prices.sh`,
      and its `model-prices.json` committed on `main` if it changed (#574).
- [ ] The version follows the previous one: `1.2.3`, or `1.2.3-rc.1` for a release candidate.
- [ ] A final version comes after a release candidate of the same commit whose Release workflow
      went to the end: CI builds in Release but signs nothing, so signing, notarization and the
      disk image are only ever tried by that workflow. A candidate that fails is fixed on `main`
      and followed by `rc.2`; its draft is deleted.
- [ ] The `release` environment holds `DEVELOPER_ID_CERTIFICATE_P12`,
      `DEVELOPER_ID_CERTIFICATE_PASSWORD`, `NOTARY_API_KEY_P8`, `NOTARY_API_KEY_ID`,
      `NOTARY_API_ISSUER_ID`, `SPARKLE_ED_PRIVATE_KEY`, and the variable `VIBE_TEAM_ID`; it
      requires a reviewer and only accepts `v*` tags.
- [ ] Windows and Linux updates: the environment's secret `DESKTOP_UPDATE_ED_PRIVATE_KEY` and the
      **repository's** variable `POLYVIBE_UPDATE_PUBLIC_KEY`, both or neither
      ([operations](operations.md#the-key-of-windows-and-linux)). With neither, this version will look
      for no update, and its users will have to download the next by hand.
- [ ] Windows signature: SignPath's secret and three variables in the environment, all or none
      ([code signing](code-signing.md#once-accepted)). With none, Windows files are not signed.
- [ ] Settings → Pages → Source is **GitHub Actions** (once), and the last run of the Appcast
      workflow is green.

## Automatic

- [ ] `git tag v<version> && git push origin v<version>`, then the Release workflow approved and run
      to the end. It asks for **two approvals**: at once for the Mac and TestFlight, then for Windows
      and Linux when both builds have ended (three, if one is approved before the other is ready); and, once SignPath signs, two more on SignPath, within
      two hours each. If a platform fails, nothing is drafted: « Re-run failed jobs » builds it again
      and keeps the others' files. (By hand instead, for the Mac alone: `Scripts/release.sh <version>`
      from `main`, before tagging.) For the Mac it checks, and stops at the first failure:
  - a clean tree, the tag on the commit being built and that commit on `main`, CI green on it;
  - a Developer ID Application certificate of the team;
  - the archive, built with `MARKETING_VERSION=<version>` and `CURRENT_PROJECT_VERSION` the
    number of commits — followed by `.1` for a final version, so that it comes after the release
    candidate of the same commit — nothing written to the repository;
  - `codesign --verify --deep --strict`, the microphone's entitlement alone (#315), the hardened
    runtime, a designated requirement naming the team (security review A6) and equal to
    `Configuration/DesignatedRequirement.txt`, the bundle identifier and version, an
    `SUPublicEDKey`;
  - `mock-agent.sh` sealed in the bundle, no `Local.xcconfig`;
  - the application notarized and stapled, Gatekeeper accepting it;
  - the update archive `Polyvibe-<version>.zip`, signed with the EdDSA key and verified with
    the key the application carries, and its entry `Polyvibe-<version>.appcast.json`;
  - the disk image built by `hdiutil`, signed, notarized, stapled, accepted by Gatekeeper;
  - the SHA-256 of the image.
- [ ] For Windows and Linux, the same workflow:
  - builds from the same commit, with the Mac's version and build number;
  - checks the product and version of `Polyvibe.exe` and of the installer, and their signature when
    there is one; the update's signature when there is a key;
  - writes a `.sha256` beside each file.
- [ ] The **draft** holds, and its last job has checked it, 12 files: the Mac's four; the installer, the
      portable archive, the AppImage and the `tar.gz`, each with its `.sha256`. With an update key, 14:
      a `.update.json` for each of Windows and Linux.
- [ ] `Scripts/clean-install-check.sh Polyvibe-<version>.dmg`, on the image downloaded from the
      draft, passed:
      Gatekeeper and staples, installation in a folder of its own, TCC reset for the bundle, the
      interface smoke test against the installed binary, and its terminal host refusing an ad hoc
      binary that carries the application's identifier.
- [ ] `VIBE_PERFORMANCE=1 VIBE_PERFORMANCE_MINUTES=10 swift test --package-path
      Packages/VibeManagerKit --filter "PerformanceBudgetTests|ScrollbackMemoryTests"` passed, and
      its `PERF` lines are pasted here:

      ```
      PERF echo …
      PERF soak …
      PERF idle CPU …
      PERF launch …
      Scrollback of 3 × 5,000 lines …
      ```

- [ ] The canary scenario passed (it runs with every `swift test`: `CanaryScenarioTests`).

## Manual

- [ ] **A fresh macOS 14** virtual machine (UTM), never used for development: open the image,
      drag the application to Applications, open it. No Gatekeeper warning beyond the usual first
      launch question; the Full Disk Access step shows once; a session with the mock agent
      (`VIBE_ENABLE_MOCK_AGENT=1` from Terminal) runs.
- [ ] **VoiceOver and the keyboard**, with VoiceOver and Full Keyboard Access on: every action of
      [accessibility](accessibility.md) — create, select, close, restart, archive, switch agent,
      write a note, quit leaving the agents running, export a diagnostic — done without the pointer,
      and heard. Accessibility Inspector shows no warning on the main window, the New Session
      sheet, Settings and the export sheet. Increase Contrast and Reduce Transparency: the status
      badges are still told apart.
- [ ] **Three real sessions** — Claude Code and Codex, one of them on a real task — for fifteen
      minutes: output keeps up, typing never lags, the Git inspector follows the changes, notes are
      kept.
- [ ] **Memory**, during those fifteen minutes: `footprint "Polyvibe"` under 400 MB for the
      application and under 60 MB for the terminal host
      (`footprint $(pgrep -f -- '--terminal-host')`); `leaks "Polyvibe"` and `leaks` on the
      host report nothing the application owns. Idle CPU with the application in the background
      under 1 %, host included (Activity Monitor, 60 s). The transcript probes of Claude Code and
      Codex poll every 500 ms: if idle CPU is over budget with them, they move to file events
      before the release.
- [ ] **Update by Sparkle from the version before**, with `Scripts/update-check.sh` (two builds of
      this commit signed with the Developer ID, a feed of its own on this Mac, a copy of its own):
      with N running a session, Polyvibe → Check for Updates… offers N+1, Install and Relaunch
      asks the question, Keep Running and Install relaunches N+1, and the session is taken back,
      running, its history on screen. Full Disk Access is still granted, and the TCC log below
      still attributes the agent's access to Polyvibe. The script also shows an archive with a
      wrong signature refused, and a release candidate offered only on the Unstable channel.
- [ ] **What TCC attributes to the terminal host** (ADR 0017 left this to measure). Grant Full
      Disk Access, start an agent in a session, quit with Keep Running, then have the agent read
      `~/Documents` while watching:

      ```sh
      log stream --predicate 'subsystem == "com.apple.TCC"' --info
      ```

      The access must be attributed to Polyvibe, and granted. Revoke Full Disk Access and
      repeat: it must be refused, attributed to Polyvibe. **Blocking**: if the chain names
      anything else, the release waits for the fallback of ADR 0017 (a minimal helper `.app` in
      `Contents/Library/`). Whatever the outcome, the quit setting stays **Ask** by default: Keep
      Running is never chosen for the user.
- [ ] **Diagnostics**: Help → Export Diagnostics… shows the whole file, saves it, and the archive
      opens; nothing in it names a session, a folder or a prompt.
- [ ] **Troubleshooting**: Help → Troubleshooting opens [operations](operations.md), and every
      recovery in it still matches the application.

### Windows and Linux

On real machines: Windows 11, and Ubuntu 24.04 with GNOME; for a final version Windows 10 and Fedora
with KDE too. What the CI cannot see is listed in
[#518](https://github.com/hadrienl/polyvibe-dev/issues/518).

- [ ] **Windows**, from the draft's files: the SHA-256 of the installer matches. It installs without an
      administrator, SmartScreen's warning is the one the site describes, Polyvibe opens from the Start
      menu, a session with a real agent runs. Uninstalled, the data is still there.
- [ ] The portable archive opens where it was extracted.
- [ ] **Linux**, from the draft's files: `sha256sum --check` passes on both. The AppImage opens, is in
      the applications menu, and runs a session with a real agent. `install.sh` of the `tar.gz`
      installs, and its `--uninstall` removes.
- [ ] Once these trials are done, `site/docs/{en,fr}/windows-linux.html` and the README no longer say
      that nothing was tried on a real machine, and the site's screenshots are those of real ones.
- [ ] Settings → Updates says what is true of this version: it looks for the next ones, or it has no key.
- [ ] **Update from the version before**, when that one has a key: offered, installed, and an agent left
      running taken back.

## Publishing

- [ ] GitHub's generated list (« What's Changed ») is replaced by notes written for users: the update
      windows show everything above the marker.
- [ ] The draft's notes: what changed, above the line `<!-- release-checklist -->` the draft already
      has; below it, the downloads and the code signing policy, to keep, then this list filled in and
      the SHA-256.
- [ ] Publish the draft.
- [ ] The Appcast workflow went green, and `https://polyvibe.dev/appcast.xml`
      lists the version — without a channel for a final version, on `unstable` for a release
      candidate — and no draft.
- [ ] `https://hadrienl.github.io/vibe-manager/appcast.xml`, served by `hadrienl/hadrienl.github.io`,
      lists the version too: every copy built before the rename to Polyvibe still reads that
      address (ADR 0046).
- [ ] A copy of the version before, on the right channel, offers this one (Polyvibe → Check
      for Updates…).
- [ ] With an update key: `appcast-windows.xml` (a final version), `appcast-windows-unstable.xml` and
      `appcast-linux.json`, at `https://polyvibe.dev/`, list the version.
- [ ] **WinGet, for a final version only**, once it is published: take the artifact `winget-manifest` of
      the Release run. On Windows, `winget validate --manifest <folder>`, then, once
      `winget settings --enable LocalManifestFiles` has been run as an administrator,
      `winget install --manifest <folder>`. Then propose the folder `manifests` in a pull request to
      [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs). Once it is accepted,
      `winget install HadrienLanneau.Polyvibe` works.
