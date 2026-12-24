# Code signing on Windows and Linux

For whoever releases Polyvibe (#514; the decision is in
[ADR 0021](architecture/0021-distribution.md#windows-and-linux-514)). What users read is the
[Code signing policy](../site/docs/en/code-signing.html), served at
<https://polyvibe.dev/en/docs/code-signing.html>. The Mac is signed otherwise, with a Developer ID.

**State:** nothing is signed. The request to [SignPath Foundation](https://signpath.org/terms.html)
is to be made by the maintainer once a Windows version is published; SignPath has accepted nothing,
and may refuse. Until then Windows versions go out unsigned, with the warning explained.

## What a release does, in this order

The jobs `windows-build` (the first step) and `windows` (the others) of `release.yml` (#516) run
these steps, with the token once there is one.
`interface-proof.yml` (job `windows-installer`) runs the same ones on every pull request, without it:

1. `Scripts/windows/package.ps1` gathers the package, with its version. Nothing may write in
   `Polyvibe.exe` after the next step.
2. `.github/actions/sign-windows` with `Polyvibe.exe` and `program`.
3. `Scripts/windows/installer.ps1` makes the installer and the portable archive, which carry the
   signed program.
4. `.github/actions/sign-windows` with the installer and `installer`.
5. The update's own signature (#515, `Scripts/sign-desktop-update.py`): a key of its own, over the
   installer's final bytes, so after its signature. `Scripts/sign-release-update.py` calls it when
   there is a key.
6. `Scripts/checksums.py` on every file published, last. On Linux the last two are the only steps of this list.

```yaml
- uses: ./.github/actions/sign-windows
  with:
    path: ${{ runner.temp }}/Polyvibe-windows-x64/Polyvibe.exe
    version: ${{ env.POLYVIBE_VERSION }}
    artifact-configuration-slug: program
    api-token: ${{ secrets.SIGNPATH_API_TOKEN }}
    organization-id: ${{ vars.SIGNPATH_ORGANIZATION_ID }}
    project-slug: ${{ vars.SIGNPATH_PROJECT_SLUG }}
    signing-policy-slug: ${{ vars.SIGNPATH_SIGNING_POLICY_SLUG }}
```

- **Without any of the four settings** the action signs nothing, says so in a notice and succeeds.
  With only some of them, a refusal or a bad signature, it fails the job: a lost token never gives an
  unsigned release.
- **Two requests a release**, each approved by hand on SignPath: it cannot sign a program inside an
  Inno Setup installer. The action waits two hours for each approval: the job needs a
  `timeout-minutes` of 330, under the six hours GitHub gives.
- **GitHub's own runners only:** SignPath checks, for open source projects, that every job leading to
  the signature ran on one. The release's Windows jobs therefore come after (`needs`) none that runs
  elsewhere; whether the Mac's `xcode-27` runner, in the same workflow, counts is to be checked.
- **Checked every time**, signed or not: `check-metadata.ps1`, that both files say `Polyvibe` and the
  same product version, which SignPath requires. The installer's *file* version is free, and carries
  what the updates read (#515).
- **Checked when signed:** `verify-signature.ps1`, with signtool: valid, by SignPath Foundation, with
  a timestamp. `Scripts/ci/signature-windows.ps1` proves it on a certificate made for the test.
- **Not signed:** the libraries of other projects, as SignPath asks, and Inno Setup's uninstaller,
  which it writes into the installer when compiling.
- **SignPath's action** is pinned to a commit, and followed by Dependabot.

## What the Windows files carry

Read from the package of 23 December 2026 (28 components, 37 programs and libraries), the packaging
scripts, and each licence at its source. `THIRD-PARTY-NOTICES.txt`, written while packaging, is the
complete list. SignPath's rule: an OSI-approved licence "for all components", no "proprietary, non
open-source component", but "you may include System Libraries", as section 1 of the GPLv3 defines them.

| Component | Licence, origin | Open source | Against the rule? |
| --- | --- | --- | --- |
| `Polyvibe.exe`, its texts and resources | MIT, this repository | Yes | No |
| Swift packages, linked in (SwiftCrossUI, swift-winui, SwiftTerm, swift-crypto…) | MIT, BSD, Apache 2.0 and similar | Yes | No |
| whisper.cpp, linked in | MIT | Yes | No |
| Swift runtime, Foundation, with ICU, curl, libxml2, zlib, Brotli | Apache 2.0, Unicode, curl, MIT, zlib; from swift.org | Yes | No: "unsigned binaries of upstream OSS projects" are allowed |
| WinSparkle (#515), with wxWidgets, Expat, OpenSSL, ed25519 | MIT, and theirs; the project's own build | Yes | No, as above |
| Inno Setup's code, in the installer | Inno Setup's licence, public sources | Yes, but the licence is not on OSI's list as far as we know | Little; to be declared |
| `WindowsAppRuntimeInstaller.exe` (64 MB) | Microsoft Windows App SDK terms | **No** | **Likely.** Neither part of Windows nor of the compiler: not a System Library by the text |
| `MicrosoftEdgeWebview2Setup.exe`, in the installer | Microsoft's terms | **No** | **Likely**, for the same reason |
| `Microsoft.WindowsAppRuntime.Bootstrap.dll` (0.4 MB), in `swift-winui_CWinAppSDK.resources` | Binary under the same terms; its source is public, in microsoft/WindowsAppSDK (MIT) | The binary, no | Uncertain |
| Visual C++ runtime (`msvcp140*`, `vcruntime140*`, `concrt140`, `vccorlib140`) | Visual Studio's redistributable files | **No** | Uncertain: it comes with "a compiler used to produce the work", but the FSF's [FAQ](https://www.gnu.org/licenses/gpl-faq.html#WindowsRuntimeAndGPL) says that a DLL distributed with the program is no longer a System Library |

Downloaded on demand, in no package: Whisper's models. Piper (GPL-3.0) and its voices are for Linux
alone.

Nothing has been taken out. What could be done:

1. **Have the installer download Microsoft's two installers**, from Microsoft and pinned, when they
   are missing. WebView2's loses nothing: it needs the network already. Without a network, a machine
   lacking the Windows App Runtime could no longer be installed; the portable archive would have to
   send its user to Microsoft's page.
2. **Declare the Visual C++ runtime and the bootstrap DLL**, and ask. Microsoft's redistributable
   installer needs administrator rights, which ours does not ask for; the bootstrap DLL could be
   built from its source.
3. **Keep everything and declare it all:** the simplest, with more risk of a refusal.

## The other conditions

| SignPath asks | Polyvibe |
| --- | --- |
| Already released in the form to be signed | **Not yet:** no Windows version is published |
| "A certain verifiable reputation" | SignPath's to judge |
| Functions described on the download page | The site; its Windows part comes with #517 |
| "Code signing policy" on the home page and on the download or release pages | The site's footer, the README, each release's notes (`Scripts/draft-release.sh`) |
| Privacy policy | In that page, from what the code does |
| Every member with two-factor authentication, on GitHub and on SignPath | For the maintainer to confirm |
| Uninstallation; system changes announced | The installer's; for the current user only |
| No tool that finds or exploits vulnerabilities | None |

## Once accepted

1. In SignPath: link the project to this repository and to the GitHub.com trusted build system, create
   the artifact configurations `program` and `installer` from `Configuration/SignPath`, and a signing
   policy that requires an approval.
2. In the `release` environment: the secret `SIGNPATH_API_TOKEN` (a user who may submit, not approve),
   the variables `SIGNPATH_ORGANIZATION_ID`, `SIGNPATH_PROJECT_SLUG`, `SIGNPATH_SIGNING_POLICY_SLUG`.
3. Sign a release candidate first.
4. Change what says "not signed": the policy page in both languages, the README, this page and the
   portable archive's `README.txt` and `LISEZMOI.txt`.
5. Then only, the terminal host may check its peer's signature on Windows (#502): the place is marked
   in `ExecutablePeerVerifier`. The certificate is SignPath Foundation's, shared by every project it
   signs: its name alone would not prove that a program is Polyvibe.

## Not verified

SignPath's application form, which its page only shows in a browser; the signature itself, for want
of an account; whether SignPath accepts the metadata of an Inno Setup installer, whose product name
and version end with spaces, up to a fixed width: `check-metadata.ps1` ignores them.
