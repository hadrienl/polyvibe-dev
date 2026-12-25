import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// One agent really installed on the CI's Windows, by one of its installers, and found from the
/// environment of an application started before that (#880). `Scripts/ci/agent-installations-windows.ps1`
/// installs them one after the other, not signed in, and says here what it did:
///
/// - `VIBE_AGENT_INSTALLATION`: `codex` or `claude`;
/// - `VIBE_AGENT_INSTALLATION_PATH`: a part of the path the program is expected at;
/// - `VIBE_AGENT_INSTALLATION_STALE_PATH`: the `Path` the application was started with.
@Suite(
  "An agent as its installer leaves it",
  .enabled(if: ProcessInfo.processInfo.environment["VIBE_AGENT_INSTALLATION"] != nil),
  .timeLimit(.minutes(3)))
struct RealInstallationTests {
  @Test("It is found, and answers")
  func found() async throws {
    let process = ProcessInfo.processInfo.environment
    let binary = try #require(process["VIBE_AGENT_INSTALLATION"])
    let expected = try #require(process["VIBE_AGENT_INSTALLATION_PATH"])
    let stale = try #require(process["VIBE_AGENT_INSTALLATION_STALE_PATH"])
    var environment = process.filter { $0.key.caseInsensitiveCompare("PATH") != .orderedSame }
    environment["Path"] = stale

    let shell = LoginShellEnvironment(inherited: environment, probe: SystemProcessProbe())
    let availability =
      binary == "claude"
      ? await ClaudeCodeAgentProvider.make(environment: environment, shellEnvironment: shell)
        .availability(forceRefresh: true)
      : await CodexAgentProvider.make(environment: environment, shellEnvironment: shell)
        .availability(forceRefresh: true)

    print("DETECTED \(binary): \(availability.diagnostic.exportText())")
    let installation = try #require(availability.installation, "\(availability.state)")
    #expect(availability.isUsable, "\(availability.state)")
    #expect(
      installation.executablePath.lowercased().contains(expected.lowercased()),
      "\(installation.executablePath)")
    #expect(installation.version != nil)
  }
}
