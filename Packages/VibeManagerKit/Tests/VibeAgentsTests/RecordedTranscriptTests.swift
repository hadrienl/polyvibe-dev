import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeAgents

/// Stub-model recordings (#487): transcripts the published Claude Code 2.1.337 and Codex 0.174.0,
/// installed by npm on GitHub's Windows and Linux runners, wrote against
/// `Scripts/ci/stub-model-api.py`, with no account signed in. What they wrote around the answers is
/// theirs; the answers, and the one tool call, are the stub's. Not real sessions: none has been
/// recorded outside the Mac. In `Fixtures/Transcripts/<platform>`, each with a `provenance.json`
/// that says where, when and from which run. Claude Code was asked to write `hello.txt`, Codex to
/// say hi.
///
/// The conversation reads the same everywhere. What the application takes for a path — the
/// working directory, the file a tool wrote — is read as absolute only where the platform writes
/// it so: the Windows transcripts on Windows, the Linux ones on the Mac and Linux.
@Suite("Stub-model recordings from Windows and Linux")
struct RecordedTranscriptTests {
  struct Recording: Sendable, CustomTestStringConvertible {
    let platform: String
    var testDescription: String { platform }

    var root: URL {
      URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Transcripts/\(platform)", isDirectory: true)
    }

    var provenance: [String: Any] {
      get throws {
        let data = try Data(contentsOf: root.appendingPathComponent("provenance.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      }
    }

    func files(under folder: String) -> [URL] {
      let base = root.appendingPathComponent(folder, isDirectory: true)
      let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
      return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "jsonl" }
    }

    /// Whether this platform writes its paths as the recording's.
    var readsPathsHere: Bool {
      #if os(Windows)
        platform == "windows"
      #else
        platform == "linux"
      #endif
    }
  }

  static let recordings = [Recording(platform: "windows"), Recording(platform: "linux")]

  private func lines(of file: URL) throws -> [Data] {
    try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")).map { Data($0) }
  }

  @Test("Claude Code's transcript reads as the conversation it was", arguments: recordings)
  func claudeConversation(recording: Recording) throws {
    let file = try #require(recording.files(under: "claude/projects").first)
    let decoder = ClaudeCodeConversationDecoder()
    for line in try lines(of: file) { decoder.consume(line) }
    let contents = decoder.entries.map(\.content)
    #expect(contents.first == .userPrompt("Write hello.txt", attachments: []))
    #expect(contents.contains(.agentText("Hello from the stub model.")))
    let write = try #require(decoder.entries.compactMap(\.toolCall).first)
    #expect(write.kind == .create || write.kind == .edit)
    #expect(write.state == .succeeded)
  }

  @Test("Codex's rollout reads as the conversation it was", arguments: recordings)
  func codexConversation(recording: Recording) throws {
    let file = try #require(recording.files(under: "codex/sessions").first)
    let decoder = CodexConversationDecoder()
    for line in try lines(of: file) { decoder.consume(line) }
    let contents = decoder.entries.map(\.content)
    #expect(contents.contains(.userPrompt("Say hi", attachments: [])))
    #expect(contents.contains(.agentText("Hello from the stub model.")))
  }

  @Test(
    "Claude Code names the project's folder after its path, every other character a dash",
    arguments: recordings)
  func claudeProjectFolder(recording: Recording) throws {
    let provenance = try recording.provenance
    let project = try #require(provenance["projectPath"] as? String)
    let folders = try #require(provenance["claudeProjectFolders"] as? [String])
    let encoded = String(
      project.unicodeScalars.map {
        $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) ? Character($0) : "-"
      })
    #expect(folders == [encoded])
  }

  @Test("The session is found in its folder, and its activity read where its paths are this platform's",
    arguments: recordings)
  func activity(recording: Recording) async throws {
    let provenance = try recording.provenance
    let project = try #require(provenance["projectPath"] as? String)
    let written = try #require(provenance["writtenFile"] as? String)
    let claude = try #require(recording.files(under: "claude/projects").first)
    let codex = try #require(recording.files(under: "codex/sessions").first)
    let claudeIdentifier = claude.deletingPathExtension().lastPathComponent
    let codexIdentifier = String(codex.deletingPathExtension().lastPathComponent.suffix(36))
    let stamp = try #require(provenance["recordedAt"] as? String)
    let recordedAt = try #require(ISO8601DateFormatter().date(from: stamp))

    let locator = AgentTranscriptLocator(
      claudeProjects: recording.root.appendingPathComponent("claude/projects"),
      codexSessions: recording.root.appendingPathComponent("codex/sessions"))
    #expect(locator.claudeTranscripts(for: claudeIdentifier).map(\.lastPathComponent)
      == [claude.lastPathComponent])
    #expect(
      locator.codexRollouts(for: codexIdentifier, since: recordedAt, until: recordedAt)
        .map(\.lastPathComponent) == [codex.lastPathComponent])

    let reader = AgentTranscriptReader(
      claudeProjects: recording.root.appendingPathComponent("claude/projects"),
      codexSessions: recording.root.appendingPathComponent("codex/sessions"))
    let claudeActivity = await reader.activity(
      for: WorkSession(
        name: "Recorded",
        agent: SessionAgentConfiguration(
          providerID: "claude-code", resumeIdentifier: claudeIdentifier),
        createdAt: recordedAt))
    let codexActivity = await reader.activity(
      for: WorkSession(
        name: "Recorded",
        agent: SessionAgentConfiguration(providerID: "codex", resumeIdentifier: codexIdentifier),
        createdAt: recordedAt))
    if recording.readsPathsHere {
      #expect(claudeActivity?.workingDirectories == [project])
      #expect(claudeActivity?.editedPaths == [written])
      #expect(codexActivity?.workingDirectories == [project])
    } else {
      // Another platform's paths are not this one's: none is taken for a folder here.
      #expect(claudeActivity?.workingDirectories.isEmpty ?? true)
      #expect(claudeActivity?.editedPaths.isEmpty ?? true)
    }
  }
}
