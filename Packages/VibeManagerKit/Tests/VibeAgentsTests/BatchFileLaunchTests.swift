import Foundation
import Testing
import VibeApplication
import VibeProcess

@testable import VibeAgents

/// Agents npm installed on Windows, which `cmd.exe` runs (#505). The text of the launches: Windows
/// alone runs them (`DesktopAgentsTests`).
@Suite("Launching an agent that is a batch file")
struct BatchFileLaunchTests {
  private static let program = #"C:\Users\Someone Quite Long\AppData\Roaming\npm\"#
  private let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("vibe-launch-\(UUID().uuidString)", isDirectory: true)

  private func plan(_ id: AgentProviderID, _ name: String) -> AgentLaunchPlan {
    AgentLaunchPlan(
      providerID: id, executablePath: Self.program + name, arguments: ["-C", #"C:\dev\project"#],
      environment: ["CODEX_HOME": directory.path], workingDirectoryPath: #"C:\dev\project"#,
      promptDelivery: .none, version: AgentVersion(major: 2, minor: 1, patch: 337))
  }

  private let servers = [
    AgentToolServer(
      name: "vibe-sessions", executablePath: #"C:\Program Files\Polyvibe\Polyvibe.exe"#,
      arguments: ["--browser-bridge", #"\\.\pipe\"# + String(repeating: "x", count: 120)])
  ]
  private let form = AgentActivityHookForm.program(#"C:\Program Files\Polyvibe\Polyvibe.exe"#)

  @Test("Only what cmd.exe cannot pass on is typed")
  func delivery() throws {
    let descriptor = ClaudeCodeAgentProvider.descriptor
    func delivery(_ prompt: String, _ path: String) throws -> PromptDelivery {
      try AgentLaunchValidation.promptDelivery(
        for: prompt, descriptor: descriptor, executablePath: path)
    }
    let batch = Self.program + "claude.cmd"
    #expect(try delivery("Fix it & go", batch) == .argument)
    #expect(try delivery("One\nTwo", batch) == .typedMessageOnceReady("One\nTwo"))
    let long = String(repeating: "word ", count: 1_000)
    #expect(try delivery(long, batch) == .typedMessageOnceReady(long))
    #expect(try delivery("/mcp", batch) == .typedOnceReady("/mcp"))
    #expect(try delivery("One\nTwo", Self.program + "claude.exe") == .argument)
    #expect(try delivery("One\nTwo", "/usr/local/bin/claude") == .argument)
  }

  @Test("Claude Code reads its hooks and its instructions from files")
  func claudeCode() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let provider = ClaudeCodeAgentProvider.make(environment: ["HOME": "/Users/a"])
    let log = URL(fileURLWithPath: "/data/s.log")
    let whole = provider.instructing(
      CoordinatorInstructions.text,
      to: provider.providingTools(
        servers,
        to: provider.reportingActivity(
          plan(ClaudeCodeAgentProvider.id, "claude.cmd"), to: log, form: form)))
    #expect(!BatchFileLaunch.fits(whole))
    let fitted = try provider.fittingLaunch(whole, filesIn: directory)
    #expect(BatchFileLaunch.fits(fitted))
    let instructions = try #require(fitted.arguments.firstIndex(of: "--append-system-prompt-file"))
    #expect(
      try String(contentsOfFile: fitted.arguments[instructions + 1], encoding: .utf8)
        == CoordinatorInstructions.text)
    let settings = try #require(fitted.arguments.firstIndex(of: "--settings"))
    #expect(
      try String(contentsOfFile: fitted.arguments[settings + 1], encoding: .utf8)
        == ClaudeCodeActivityHooks.settings(form: form))
    // An agent that is a program keeps its plan as it is.
    let native = whole.replacing(arguments: whole.arguments)
    let program = AgentLaunchPlan(
      providerID: native.providerID, executablePath: "/usr/local/bin/claude",
      arguments: native.arguments, environment: native.environment,
      workingDirectoryPath: native.workingDirectoryPath, promptDelivery: .none)
    #expect(try provider.fittingLaunch(program, filesIn: directory) == program)
  }

  @Test("What a one-shot run asks of Claude Code crosses cmd.exe whole (#900)")
  func oneShot() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let asked = [
      (
        ThemeInstructions.systemPrompt(language: "fr"),
        ConversationThemeSchema.forAgent(isDark: true)
      ),
      (AlertSoundInstructions.systemPrompt(language: "fr"), AlertSoundSchema.forAgent()),
      (ArchiveRuleInstructions.systemPrompt(context: .sample), ArchiveRuleSchema.forAgent()),
      (
        ArchiveSynthesisInstructions.systemPrompt(language: "fr"),
        ArchiveSynthesisSchema.forAgent()
      ),
    ]
    let batch = Self.program + "claude.cmd"
    for (prompt, schema) in asked {
      let arguments = StructuredAnswerCommand.claude(
        model: "sonnet", systemPrompt: prompt, schema: schema)
      #expect(throws: BatchFileCommandLine.Failure.self) {
        try BatchFileCommandLine.make(script: batch, arguments: arguments)
      }
      let fitted = try BatchFileLaunch.fittingAnswer(arguments, to: batch, filesIn: directory)
      let line = try BatchFileCommandLine.make(script: batch, arguments: fitted)
      #expect(line.utf16.count <= BatchFileCommandLine.maximumLength - 1_024)
      #expect(!fitted.contains("--system-prompt"))
      let file = try #require(fitted.firstIndex(of: "--system-prompt-file"))
      #expect(try String(contentsOfFile: fitted[file + 1], encoding: .utf8) == prompt)
      let option = try #require(fitted.firstIndex(of: "--json-schema"))
      let whole = try #require(
        try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
      let sent = try #require(
        try JSONSerialization.jsonObject(with: Data(fitted[option + 1].utf8)) as? [String: Any])
      #expect(sent["required"] as? [String] == whole["required"] as? [String])
      #expect(
        (sent["properties"] as? [String: Any])?.keys.sorted()
          == (whole["properties"] as? [String: Any])?.keys.sorted())
      #expect(
        try BatchFileLaunch.fittingAnswer(
          arguments, to: "/usr/local/bin/claude", filesIn: directory) == arguments)
    }
  }

  @Test("Codex is told where its instructions are once they are too long for its command line")
  func codex() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let provider = CodexAgentProvider.make(environment: ["HOME": "/Users/a"])
    let log = URL(fileURLWithPath: "/data/s.log")
    let reported = provider.providingTools(
      servers,
      to: provider.reportingActivity(plan(CodexAgentProvider.id, "codex.cmd"), to: log, form: form))
    let short = provider.instructing("One\nTwo", to: reported)
    #expect(BatchFileLaunch.fits(short))
    #expect(try provider.fittingLaunch(short, filesIn: directory) == short)

    let text = CoordinatorInstructions.text + "\n\n" + CoordinatorInstructions.text
    let whole = provider.instructing(text, to: reported)
    #expect(!BatchFileLaunch.fits(whole))
    let fitted = try provider.fittingLaunch(whole, filesIn: directory)
    #expect(BatchFileLaunch.fits(fitted))
    let file = directory.appendingPathComponent("instructions.md")
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
    #expect(fitted.arguments.contains { $0.contains("instructions.md") })
  }
}
