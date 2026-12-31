import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeAgents

/// What a launch in Manual or in Auto holds Codex to (#915), read from the user's configuration: no
/// limit written there is taken away, and in Manual none is widened. Each form of the options was
/// tried on Codex 0.153 and 0.179, reading a forbidden file for real.
@Suite("The sandbox of a Codex session")
struct CodexLaunchSandboxTests {
  private func sandbox(
    _ mode: AgentApprovalMode = .manual, user: [String], project: [String] = []
  ) -> CodexLaunchSandbox {
    CodexLaunchSandbox(
      for: mode,
      CodexConfigurationFiles(
        user: user.map(CodexConfiguration.init(toml:)),
        project: project.map(CodexConfiguration.init(toml:))))
  }

  private let named = #"default_permissions="dev""#
  private let select = "default_permissions = \"dev\"\n"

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

  @Test("What is added to the workspace is left out, what is taken out of it stays out")
  func workspaceTable() {
    let table = "[sandbox_workspace_write]\n"
    for line in ["writable_roots = [\"/\"]", "network_access = true"] {
      for mode in AgentApprovalMode.allCases {
        #expect(sandbox(mode, user: [table + line]) == .workspace, "\(line)")
        #expect(sandbox(mode, user: [], project: [table + line]) == .workspace, "\(line)")
      }
      let both = table + "exclude_slash_tmp = true\n" + line
      #expect(sandbox(user: [both]) == .readOnly, "\(line)")
      #expect(sandbox(.autoReview, user: [both]) == .configuredWorkspace, "\(line)")
    }
    let narrow = "writable_roots = [ ]\nnetwork_access = false\n"
    for text in [
      table + narrow + "exclude_slash_tmp = true", table + "exclude_tmpdir_env_var = true",
      "sandbox_workspace_write = { exclude_slash_tmp = true }",
    ] {
      for mode in AgentApprovalMode.allCases {
        #expect(sandbox(mode, user: [text]) == .configuredWorkspace, "\(text)")
      }
    }
    #expect(sandbox(user: [table + narrow + "exclude_slash_tmp = false"]) == .workspace)
  }

  @Test("Whatever way it is written")
  func forms() {
    for text in [
      "\u{FEFF}sandbox_mode = \"read-only\"",
      "profile = \"safe\"\nprofiles.safe.sandbox_mode = \"read-only\"",
      "list = [\n  [\"a\"],\n  [\"b\"]\n]\nsandbox_mode = \"read-only\"",
      "list = [ # a [ comment\n\"]\" # another\n]\nsandbox_mode = 'read-only' # mine",
      "sandbox_mode = \"\"\"\nread-only\"\"\"",
    ] {
      #expect(sandbox(user: [text]) == .readOnly, "\(text)")
    }
  }

  @Test("The user's profile is kept under its name when it writes no further than the workspace")
  func keptProfiles() {
    for text in [
      "[permissions.dev]\nextends = \":workspace\"\n[permissions.dev.filesystem]\n\"~/secret\" = \"deny\"",
      "[permissions.dev.filesystem]\n\":minimal\" = \"read\"\n\":tmpdir\" = \"write\"",
      "[permissions.dev.filesystem.\":workspace_roots\"]\n\".\" = \"write\"\n\"docs\" = \"read\"",
      "[permissions]\ndev = { extends = \"base\", description = \"mine\" }\nbase = { extends = \":read-only\" }",
      "[permissions.dev]\nfilesystem = { glob_scan_max_depth = 3, \"~/a.b/**\" = \"none\" }",
    ] {
      for mode in AgentApprovalMode.allCases {
        #expect(
          sandbox(mode, user: [select + text]) == CodexLaunchSandbox(options: [named]), "\(text)")
      }
    }
  }

  @Test("What goes past the workspace is taken back, and nothing else of the profile")
  func heldProfiles() {
    for (text, held) in [
      (
        "[permissions.dev.filesystem]\n\":root\" = \"write\"\n\"~/secret\" = \"deny\"",
        "{'filesystem'={':root'=\"read\"}}"
      ),
      (
        "[permissions.dev.filesystem]\n\"~/a.b\" = \"write\"\n\":workspace_roots\" = \"write\"",
        "{'filesystem'={'~/a.b'=\"read\"}}"
      ),
      (
        "[permissions.dev.filesystem.\":workspace_roots\"]\n\"../..\" = \"write\"",
        "{'filesystem'={':workspace_roots'={'../..'=\"read\"}}}"
      ),
      (
        "[permissions.dev.filesystem]\n\"C:\\\\Work\" = \"write\"",
        "{'filesystem'={'C:\\Work'=\"read\"}}"
      ),
      (
        "[permissions.dev]\nextends = \":workspace\"\n[permissions.dev.workspace_roots]\n\"/\" = true",
        "{'workspace_roots'={'/'=false}}"
      ),
      (
        "[permissions.dev]\nextends = \":workspace\"\n[permissions.dev.network]\nenabled = true",
        "{'network'={'enabled'=false}}"
      ),
      (
        "[permissions.dev.filesystem.\":workspace_roots\"]\n\".\" = \"write\"\n\".git/hooks\" = \"write\"",
        "{'filesystem'={':workspace_roots'={'.git/hooks'=\"read\"}}}"
      ),
      // Forbidden in every folder of the workspace, so in the one taken out of it.
      (
        "[permissions.dev.workspace_roots]\n\"~/other\" = true\n[permissions.dev.filesystem.\":workspace_roots\"]\n\"**/.env\" = \"deny\"",
        "{'filesystem'={'~/other'={'**/.env'=\"deny\"}},'workspace_roots'={'~/other'=false}}"
      ),
      (
        "[permissions.dev.workspace_roots]\n\"~/other\" = true\n[permissions.dev.filesystem.\":workspace_roots\"]\n\"~notes\" = \"deny\"\n\"~/mail\" = \"deny\"",
        "{'filesystem'={'~/other'={'~notes'=\"deny\"}},'workspace_roots'={'~/other'=false}}"
      ),
      (
        "[permissions.dev.workspace_roots]\n\"../other\" = true",
        "{'workspace_roots'={'../other'=false}}"
      ),
      // What the profile says over the one it stands on is what counts.
      (
        "[permissions.dev]\nextends = \"base\"\nfilesystem = { \"/a\" = \"deny\" }\n[permissions.base.filesystem]\n\"/a\" = \"write\"\n\"/b\" = \"write\"",
        "{'filesystem'={'/b'=\"read\"}}"
      ),
    ] {
      #expect(
        sandbox(user: [select + text])
          == CodexLaunchSandbox(options: ["permissions.dev=" + held, named]), "\(text)")
    }
  }

  @Test("What is forbidden follows a folder only where Codex reads it as that very folder")
  func foldersHoldingLimits() {
    for folder in ["~", "~/other", "~/a b"] {
      for onWindows in [true, false] {
        #expect(CodexHeldProfile.holdsLimits(folder, onWindows: onWindows), "\(folder)")
      }
    }
    for folder in ["C:\\Work", "d:/Work", #"\\server\share"#, "~/a\\b"] {
      #expect(CodexHeldProfile.holdsLimits(folder, onWindows: true), "\(folder)")
      #expect(!CodexHeldProfile.holdsLimits(folder, onWindows: false), "\(folder)")
    }
    #expect(CodexHeldProfile.holdsLimits("/other", onWindows: false))
    #expect(!CodexHeldProfile.holdsLimits("/other", onWindows: true))
    for folder in [
      "", "other", "../other", "~other", "~\\other", "C:", "C:other", "//server/share\\a",
      "/app/[id]", "~/a*", "~/a?", "~/{a}", "C:\\[id]",
    ] {
      for onWindows in [true, false] {
        #expect(!CodexHeldProfile.holdsLimits(folder, onWindows: onWindows), "\(folder)")
      }
    }
    #expect(CodexHeldProfile.isInHome("~\\mail", onWindows: true))
    #expect(!CodexHeldProfile.isInHome("~\\mail", onWindows: false))
  }

  @Test("Read-only, the user's profile keeps what it forbids to read")
  func readOnlyProfile() {
    let own =
      select
      + "[permissions.dev]\nextends = \":workspace\"\n[permissions.dev.filesystem]\n\"~/secret\" = \"deny\""
    let held = CodexLaunchSandbox(options: [
      "permissions.dev={'filesystem'={':slash_tmp'=\"read\",':tmpdir'=\"read\",':workspace_roots'={'.'=\"read\"}}}",
      named,
    ])
    #expect(sandbox(user: [own], project: [#"sandbox_mode = "read-only""#]) == held)
    let files = CodexConfigurationFiles(user: [CodexConfiguration(toml: own)])
    let saved = CodexSavedPermissions(isReadOnly: true)
    #expect(CodexLaunchSandbox(for: .manual, files, saved: saved) == held)
    // Auto writes in the workspace, as the profile does.
    #expect(
      CodexLaunchSandbox(for: .autoReview, files, saved: saved)
        == CodexLaunchSandbox(options: [named]))
  }

  @Test("A profile not understood is read-only, and it is said")
  func unknownProfiles() {
    let lost = CodexLaunchSandbox(options: [#"sandbox_mode="read-only""#], losesLimits: true)
    for text in [
      "", "[permissions.dev]\nextends = \":danger-full-access\"",
      "[permissions.dev]\nextends = \"gone\"",
      "[permissions.dev]\nextends = \"dev\"", "[permissions.dev]\nnew_right = true",
      "[permissions.dev.filesystem]\n\"/a\" = \"execute\"",
      "[permissions.dev.workspace_roots]\n\"../other\" = true\n[permissions.dev.filesystem.\":workspace_roots\"]\n\".env\" = \"deny\"",
      "[permissions.dev.workspace_roots]\n\"~/[id]\" = true\n[permissions.dev.filesystem.\":workspace_roots\"]\n\".env\" = \"deny\"",
      "[permissions.dev.workspace_roots]\n\"/other\" = true\n[permissions.dev.filesystem.\":project_roots\"]\n\".env\" = \"deny\"",
      "[permissions.dev.filesystem]\n\"/\\u0061\" = \"deny\"",
      "[permissions.dev.filesystem]\n\"/a&b\" = \"write\"", "list = [ # never closed",
    ] {
      for mode in AgentApprovalMode.allCases {
        #expect(sandbox(mode, user: [select + text]) == lost, "\(text)")
      }
    }
    #expect(sandbox(user: ["default_permissions = \"a b\""]) == lost)
  }

  @Test("A project neither widens the user's profile nor puts its own in place unsaid")
  func projectProfiles() {
    let own = select + "[permissions.dev.filesystem]\n\"/a\" = \"deny\""
    let project = "[permissions.dev.filesystem]\n\"/a\" = \"read\"\n\"/b\" = \"write\""
    #expect(
      sandbox(user: [own], project: [project])
        == CodexLaunchSandbox(options: [
          "permissions.dev={'filesystem'={'/a'=\"deny\",'/b'=\"deny\"}}", named,
        ]))
    // Opened by the project alone, a path is closed; Codex's own names are not guessed at.
    let reads = "[permissions.dev.filesystem]\n\"~/mail\" = \"read\""
    #expect(
      sandbox(user: [own], project: [reads])
        == CodexLaunchSandbox(options: [
          "permissions.dev={'filesystem'={'~/mail'=\"deny\"}}", named,
        ]))
    let lost = CodexLaunchSandbox(options: [#"sandbox_mode="read-only""#], losesLimits: true)
    for text in [
      "[permissions.dev.filesystem]\n\":root\" = \"read\"",
      "[permissions.dev.credentials]\nmask_files = false",
      "[permissions.dev.filesystem]\nglob_scan_max_depth = 1",
      "[permissions.dev]\nextends = \":workspace\"",
    ] {
      #expect(sandbox(user: [own], project: [text]) == lost, "\(text)")
    }
    // Forbidden whole by the project, in part by the user in every folder of the workspace.
    let roots =
      select
      + "[permissions.dev.workspace_roots]\n\"~/other\" = true\n[permissions.dev.filesystem.\":workspace_roots\"]\n\"**/.env\" = \"deny\""
    let whole = "[permissions.dev.filesystem]\n\"~/other\" = \"deny\""
    #expect(sandbox(user: [roots], project: [whole]) == lost)
    let everywhere = "[permissions.dev.filesystem.\":workspace_roots\"]\n\"secret\" = \"deny\""
    #expect(sandbox(user: [roots], project: [everywhere]) == lost)
    #expect(
      sandbox(user: [own], project: [everywhere])
        == CodexLaunchSandbox(options: [
          "permissions.dev={'filesystem'={':workspace_roots'={'secret'=\"deny\"}}}", named,
        ]))
    // What it forbids holds over what the user reads or writes there.
    for right in ["read", "write"] {
      #expect(
        sandbox(
          user: [select + "[permissions.dev.filesystem]\n\"/b\" = \"\(right)\""],
          project: ["[permissions.dev.filesystem]\n\"/b\" = \"deny\""])
          == CodexLaunchSandbox(options: [
            "permissions.dev={'filesystem'={'/b'=\"deny\"}}", named,
          ]), "\(right)")
    }
    // Forbidden whole, then opened in part, in either order.
    let based =
      select + "[permissions.dev]\nextends = \"base\"\n[permissions.base]\ndescription = \"\""
    let parts = [
      "[permissions.dev.filesystem]\n\"/x\" = \"deny\"\n",
      "[permissions.base.filesystem.\"/x\"]\n\"a\" = \"read\"\n",
    ]
    for text in [parts.joined(), parts.reversed().joined()] {
      #expect(sandbox(user: [based], project: [text]) == lost, "\(text)")
    }
    // The strongest file is the one followed, as Codex does.
    #expect(sandbox(user: [#"default_permissions = ":workspace""#, own]) == .workspace)
    #expect(sandbox(user: ["model = \"gpt-5.2\"", own]) == CodexLaunchSandbox(options: [named]))
    let other = "default_permissions = \"theirs\"\n[permissions.theirs]\nextends = \":workspace\""
    #expect(
      sandbox(user: [], project: [other])
        == CodexLaunchSandbox(options: [#"sandbox_mode="read-only""#], losesLimits: true))
    #expect(
      sandbox(user: [own], project: [other])
        == CodexLaunchSandbox(options: [named]))
  }

  @Test("A conversation left read-only is resumed so")
  func saved() throws {
    let turn =
      #"{"type":"turn_context","payload":{"approvals_reviewer":"auto_review","sandbox_policy":{"type":"read-only"}}}"#
    let saved = try #require(CodexEffortReader.savedPermissions(in: Data(turn.utf8)))
    #expect(saved == CodexSavedPermissions(isReadOnly: true, reviewsItself: true))
    #expect(
      CodexLaunchSandbox(for: .manual, CodexConfigurationFiles(user: []), saved: saved)
        == .readOnly)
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

  @Test("A sandbox not known is read-only in Manual")
  func unknownModes() {
    for line in [#"sandbox_mode = "something-new""#, "sandbox_mode = 3"] {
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
    func read() -> [String] {
      CodexLaunchSandbox(
        for: .manual,
        CodexConfigurationFiles(home: home, workingDirectoryPath: work.path, environment: [:])
      ).options
    }
    let file = home.appendingPathComponent("config.toml")
    try Data(#"sandbox_mode = "danger-full-access""#.utf8).write(to: file)
    #expect(read() == CodexLaunchSandbox.workspace.options)
    try Data([0x73, 0xFF, 0xFE, 0xC3]).write(to: file)
    #expect(read() == CodexLaunchSandbox.readOnly.options)
    try FileManager.default.removeItem(at: file)
    #expect(read() == CodexLaunchSandbox.workspace.options)
    try Data(#"sandbox_mode = "read-only""#.utf8).write(
      to: root.appendingPathComponent("repository/.codex/config.toml"))
    #expect(read() == CodexLaunchSandbox.readOnly.options)
  }

  @Test("Only the option of the launch is replaced, never the user's words")
  func applied() {
    let plan = AgentLaunchPlan(
      providerID: CodexAgentProvider.id, executablePath: "/usr/bin/codex",
      arguments: [
        "-c", CodexLaunchSandbox.workspaceOption, "--", CodexLaunchSandbox.workspaceOption,
      ],
      environment: [:], workingDirectoryPath: "/tmp", promptDelivery: .argument)
    #expect(CodexLaunchSandbox.workspace.applied(to: plan) == plan)
    #expect(
      CodexLaunchSandbox.readOnly.applied(to: plan).arguments
        == ["-c", #"sandbox_mode="read-only""#, "--", CodexLaunchSandbox.workspaceOption])
  }
}
