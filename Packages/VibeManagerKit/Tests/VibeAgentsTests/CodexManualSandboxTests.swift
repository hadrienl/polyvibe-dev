import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// What a launch in Manual holds Codex to (#915), read from the user's configuration: never wider
/// than the workspace, nor than what the user set. Each was tried on Codex 0.153 and 0.179.
@Suite("The sandbox of a Codex session in Manual")
struct CodexManualSandboxTests {
  private func sandbox(
    user: [String], project: [String] = [], isWindows: Bool = false
  ) -> CodexManualSandbox {
    CodexManualSandbox.strictest(
      CodexConfigurationFiles(
        user: user.map(CodexConfiguration.init(toml:)),
        project: project.map(CodexConfiguration.init(toml:))), isWindows: isWindows)
  }

  @Test("Full access is never handed on, and nothing said is the workspace")
  func workspace() {
    #expect(sandbox(user: []) == .workspace)
    #expect(sandbox(user: ["model = \"gpt-5.2\""]) == .workspace)
    for line in [
      #"sandbox_mode = "danger-full-access""#, #"sandbox_mode='workspace-write' # mine"#,
      #"default_permissions = ":danger-full-access""#, #"default_permissions = ":workspace""#,
    ] {
      #expect(sandbox(user: [line]) == .workspace, "\(line)")
    }
  }

  @Test("A read-only sandbox stays one, wherever it is said")
  func readOnly() {
    let line = #"sandbox_mode = "read-only""#
    #expect(sandbox(user: [line]) == .readOnly)
    #expect(
      sandbox(user: [#"default_permissions = ":read-only""#]) == .readOnly)
    #expect(
      sandbox(user: [#"sandbox_mode = "danger-full-access""#], project: [line])
        == .readOnly)
    #expect(
      sandbox(user: ["profile = \"safe\"\r\n[profiles.safe]\r\n" + line])
        == .readOnly)
  }

  @Test("Folders and network added to the workspace are not handed on")
  func widenedWorkspace() {
    #expect(
      CodexManualSandbox.optionForWorkspace(isWindows: false)
        == #"default_permissions=":workspace""#)
    #expect(
      CodexManualSandbox.optionForWorkspace(isWindows: true) == #"sandbox_mode="workspace-write""#)
    for line in ["writable_roots = [\"/\"]", "network_access = true"] {
      for mode in ["", "default_permissions = \":workspace\"\n"] {
        let text = mode + "[sandbox_workspace_write]\n" + line
        #expect(sandbox(user: [text]) == .workspace, "\(text)")
        #expect(sandbox(user: [text], isWindows: true) == .readOnly, "\(text)")
        #expect(sandbox(user: [], project: [text], isWindows: true) == .readOnly, "\(text)")
      }
    }
    let narrow =
      "[sandbox_workspace_write]\nwritable_roots = [ ]\nnetwork_access = false\nexclude_slash_tmp = true"
    #expect(sandbox(user: [narrow], isWindows: true) == .workspace)
    // `:workspace` would give the temporary folder back.
    #expect(sandbox(user: [narrow]) == .readOnly)
    #expect(
      sandbox(user: ["[sandbox_workspace_write]\nexclude_tmpdir_env_var = true"]) == .readOnly)
    #expect(sandbox(user: ["sandbox_workspace_write = { exclude_slash_tmp = true }"]) == .readOnly)
  }

  @Test("Whatever way it is written")
  func forms() {
    for text in [
      "\u{FEFF}sandbox_mode = \"read-only\"",
      "profile = \"safe\"\nprofiles.safe.sandbox_mode = \"read-only\"",
      "list = [\n  [\"a\"],\n  [\"b\"]\n]\nsandbox_mode = \"read-only\"",
      "list = [ # a [ comment\n\"]\" # another\n]\nsandbox_mode = 'read-only' # mine",
      "sandbox_mode = \"\"\"\nread-only\"\"\"",
      "list = [ # never closed\n\"a\"\nsandbox_mode = \"workspace-write\"",
    ] {
      #expect(sandbox(user: [text]) == .readOnly, "\(text)")
    }
  }

  @Test("A conversation left read-only is resumed so")
  func saved() throws {
    let turn =
      #"{"type":"turn_context","payload":{"approvals_reviewer":"auto_review","sandbox_policy":{"type":"read-only"}}}"#
    let saved = try #require(CodexEffortReader.savedPermissions(in: Data(turn.utf8)))
    #expect(saved == CodexSavedPermissions(isReadOnly: true, reviewsItself: true))
    #expect(
      CodexManualSandbox.strictest(CodexConfigurationFiles(user: []), saved: saved) == .readOnly)
    let date = try #require(
      CodexEffortReader.creationDate(of: "01a25387-8e94-75b1-9886-7915f317f2d5"))
    #expect(abs(date.timeIntervalSince1970 - 1_796_697_722) < 86_400)
    #expect(CodexEffortReader.creationDate(of: "session-123") == nil)
  }

  @Test("Only a user's own setting for it leaves Codex its automatic review")
  func reviewer() {
    func reviews(_ text: String) -> Bool {
      CodexConfigurationFiles(user: [CodexConfiguration(toml: text)]).reviewsItself
    }
    #expect(reviews(#"approvals_reviewer = "auto_review""#))
    #expect(!reviews(#"approvals_reviewer = "user""#))
    #expect(!reviews("model = \"gpt-5.2\""))
  }

  @Test("What is not in force does not count")
  func ignored() {
    for text in [
      "[profiles.safe]\nsandbox_mode = \"read-only\"",
      "developer_instructions = \"\"\"\nsandbox_mode = \"read-only\"\n\"\"\"",
      "# sandbox_mode = \"read-only\"",
      "prompt = \"use ''' here\" # and \"\"\" there",
    ] {
      #expect(sandbox(user: [text]) == .workspace, "\(text)")
    }
  }

  @Test("A permission profile, or a value unknown, is read-only")
  func profiles() {
    let own = "default_permissions = \"dev\"\n[permissions.dev]\nextends = \":workspace\""
    for isWindows in [false, true] {
      #expect(sandbox(user: [own], isWindows: isWindows) == .readOnly)
      #expect(sandbox(user: [], project: [own], isWindows: isWindows) == .readOnly)
    }
    for line in [
      #"sandbox_mode = "something-new""#, "sandbox_mode = 3", #"default_permissions = "a b""#,
    ] {
      #expect(sandbox(user: [line]) == .readOnly, "\(line)")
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
    func read() -> CodexManualSandbox {
      CodexManualSandbox.strictest(
        CodexConfigurationFiles(home: home, workingDirectoryPath: work.path, environment: [:]))
    }
    let file = home.appendingPathComponent("config.toml")
    try Data(#"sandbox_mode = "danger-full-access""#.utf8).write(to: file)
    #expect(read() == .workspace)
    try Data([0x73, 0xFF, 0xFE, 0xC3]).write(to: file)
    #expect(read() == .readOnly)
    try FileManager.default.removeItem(at: file)
    #expect(read() == .workspace)
    try Data(#"sandbox_mode = "read-only""#.utf8).write(
      to: root.appendingPathComponent("repository/.codex/config.toml"))
    #expect(read() == .readOnly)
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
