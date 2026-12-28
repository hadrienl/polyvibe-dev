import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// What a launch in Manual holds Codex to (#915), read from the user's configuration: never wider
/// than the workspace, nor than what the user set. Each was tried on Codex 0.153 and 0.179.
@Suite("The sandbox of a Codex session in Manual")
struct CodexManualSandboxTests {
  @Test("Full access is never handed on, and nothing said is the workspace")
  func workspace() {
    #expect(CodexManualSandbox.strictest(user: []) == .workspace)
    #expect(CodexManualSandbox.strictest(user: ["model = \"gpt-5.2\""]) == .workspace)
    for line in [
      #"sandbox_mode = "danger-full-access""#, #"sandbox_mode='workspace-write' # mine"#,
      #"default_permissions = ":danger-full-access""#, #"default_permissions = ":workspace""#,
    ] {
      #expect(CodexManualSandbox.strictest(user: [line]) == .workspace, "\(line)")
    }
  }

  @Test("A read-only sandbox stays one, wherever it is said")
  func readOnly() {
    let line = #"sandbox_mode = "read-only""#
    #expect(CodexManualSandbox.strictest(user: [line]) == .readOnly)
    #expect(
      CodexManualSandbox.strictest(user: [#"default_permissions = ":read-only""#]) == .readOnly)
    #expect(
      CodexManualSandbox.strictest(user: [#"sandbox_mode = "danger-full-access""#], project: [line])
        == .readOnly)
    #expect(
      CodexManualSandbox.strictest(user: ["profile = \"safe\"\r\n[profiles.safe]\r\n" + line])
        == .readOnly)
  }

  @Test("What is not in force does not count")
  func ignored() {
    for text in [
      "[profiles.safe]\nsandbox_mode = \"read-only\"",
      "developer_instructions = \"\"\"\nsandbox_mode = \"read-only\"\n\"\"\"",
      "# sandbox_mode = \"read-only\"",
    ] {
      #expect(CodexManualSandbox.strictest(user: [text]) == .workspace, "\(text)")
    }
  }

  @Test("The user's own permission profile is named; a project's, or a value unknown, is not")
  func profiles() {
    let own = "default_permissions = \"dev\"\n[permissions.dev.filesystem]\n\":minimal\" = \"read\""
    #expect(CodexManualSandbox.strictest(user: [own]) == .profile("dev"))
    #expect(CodexManualSandbox.profile("dev").option == #"default_permissions="dev""#)
    #expect(CodexManualSandbox.strictest(user: [], project: [own]) == .readOnly)
    for line in [
      #"sandbox_mode = "something-new""#, "sandbox_mode = 3", #"default_permissions = "a b""#,
    ] {
      #expect(CodexManualSandbox.strictest(user: [line]) == .readOnly, "\(line)")
    }
  }

  @Test("Read from the folder of Codex and from the repository's; unreadable, it is read-only")
  func files() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let work = root.appendingPathComponent("repository/package")
    for folder in [
      home, work, root.appendingPathComponent("repository/.git"),
      root.appendingPathComponent("repository/.codex"),
    ] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func sandbox() -> CodexManualSandbox {
      CodexManualSandbox.configured(home: home, workingDirectoryPath: work.path)
    }
    let file = home.appendingPathComponent("config.toml")
    try Data(#"sandbox_mode = "danger-full-access""#.utf8).write(to: file)
    #expect(sandbox() == .workspace)
    try Data([0x73, 0xFF, 0xFE, 0xC3]).write(to: file)
    #expect(sandbox() == .readOnly)
    try FileManager.default.removeItem(at: file)
    #expect(sandbox() == .workspace)
    try Data(#"sandbox_mode = "read-only""#.utf8).write(
      to: root.appendingPathComponent("repository/.codex/config.toml"))
    #expect(sandbox() == .readOnly)
  }

  @Test("Only the option of the launch is replaced, never the user's words")
  func applied() {
    let plan = AgentLaunchPlan(
      providerID: CodexAgentProvider.id, executablePath: "/usr/bin/codex",
      arguments: [
        "-c", CodexManualSandbox.workspaceOption, "--", CodexManualSandbox.workspaceOption,
      ],
      environment: [:], workingDirectoryPath: "/tmp", promptDelivery: .argument)
    #expect(CodexManualSandbox.workspace.applied(to: plan) == plan)
    #expect(
      CodexManualSandbox.readOnly.applied(to: plan).arguments
        == ["-c", #"sandbox_mode="read-only""#, "--", CodexManualSandbox.workspaceOption])
  }
}
