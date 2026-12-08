import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// Claude Code and Codex installed by npm on the CI's machine, not signed in, found from the
/// environment an application started from the desktop's menu gets (#487). Only where the CI installed them, which
/// it says with `VIBE_AGENT_DISCOVERY`:
///
/// - Linux: installed by npm in nvm's node, nvm loaded from `~/.profile`. A launcher from the GNOME
///   or KDE menu hands the application the session's `PATH`, which has no nvm, and may not set
///   `SHELL`: the login shell finds them, as on the Mac. Like `zsh -l -c` on the Mac, which skips
///   `~/.zshrc`, `bash -l -c` leaves `~/.bashrc` at its first line: an nvm loaded there only is
///   not found, on either system (ADR 0047).
/// - Windows: installed by `npm install -g`, which writes `claude.cmd` and `codex.cmd` in
///   `%APPDATA%\npm`. That folder is taken out of the `Path` given here, as for an application
///   started before npm added it: the search finds it all the same, then runs the `.cmd` through
///   `cmd.exe` to read the version.
@Suite(
  "Installed agents found as from the desktop's menu",
  .enabled(if: ProcessInfo.processInfo.environment["VIBE_AGENT_DISCOVERY"] != nil),
  .timeLimit(.minutes(3)))
struct InstalledAgentDiscoveryTests {
  private static var menuEnvironment: [String: String] {
    let inherited = ProcessInfo.processInfo.environment
    #if os(Windows)
      var environment = inherited
      for key in environment.keys where key.caseInsensitiveCompare("PATH") == .orderedSame {
        environment[key] = environment[key]?.split(separator: ";")
          .filter { !$0.lowercased().hasSuffix(#"\npm"#) && !$0.lowercased().hasSuffix(#"\npm\"#) }
          .joined(separator: ";")
      }
      return environment
    #else
      // What a desktop launcher hands over: the session's PATH, no SHELL, no NVM_DIR.
      return [
        "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "HOME": inherited["HOME"] ?? NSHomeDirectory(),
        "LANG": "C.UTF-8",
      ]
    #endif
  }

  private func availability(of binary: String) async -> AgentAvailability {
    let environment = Self.menuEnvironment
    let shell = LoginShellEnvironment(inherited: environment, probe: SystemProcessProbe())
    return binary == "claude"
      ? await ClaudeCodeAgentProvider.make(environment: environment, shellEnvironment: shell)
        .availability(forceRefresh: true)
      : await CodexAgentProvider.make(environment: environment, shellEnvironment: shell)
        .availability(forceRefresh: true)
  }

  @Test("Claude Code and Codex are found, and their version read", arguments: ["claude", "codex"])
  func found(binary: String) async throws {
    let availability = await availability(of: binary)
    let installation = try #require(availability.installation, "\(availability.state)")
    #if os(Windows)
      #expect(installation.executablePath.lowercased().hasSuffix(#"\npm\\#(binary).cmd"#))
      #expect(installation.source == .candidateDirectory)
    #else
      #expect(installation.executablePath.contains("/.nvm/versions/node/"))
      #expect(installation.source == .loginShell)
    #endif
    #if os(Linux)
      // `codex` is a node script: from the menu's `PATH`, which has no nvm, its version cannot be
      // read — on the Mac either. The launch gets the login shell's `PATH` and runs it (ADR 0047).
      if binary == "codex" { return }
    #endif
    #expect(installation.version != nil, "\(installation.rawVersionOutput ?? "")")
  }

  #if os(Linux)
    @Test("The agent gets nvm's PATH from the login shell")
    func shellPath() async throws {
      let shell = LoginShellEnvironment(
        inherited: Self.menuEnvironment, probe: SystemProcessProbe())
      let path = try #require(await shell.environment()?["PATH"])
      #expect(path.contains("/.nvm/versions/node/"))
    }
  #endif
}
