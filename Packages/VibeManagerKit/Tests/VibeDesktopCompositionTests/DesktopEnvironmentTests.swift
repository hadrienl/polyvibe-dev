import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeDesktopComposition

/// The application of Windows and Linux, composed for real against a folder of its own (#493):
/// its file store, its runtime document, its layout. No terminal host is started and no agent is
/// offered: a test must not run the developer's Claude Code.
@MainActor
@Suite("The application composed outside the Mac")
struct DesktopEnvironmentTests {
  /// The sessions a Mac wrote with `FileSessionRepository` (#488), read from VibePersistenceTests.
  private static var macSessions: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("VibePersistenceTests/Fixtures", isDirectory: true)
      .appendingPathComponent("mac-sessions.json")
  }

  private static func configuration(data: URL, suite: String) -> DesktopEnvironment.Configuration {
    DesktopEnvironment.Configuration(
      environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
      hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite)
  }

  @Test(
    "The sessions a Mac wrote are shown, and the one selected is selected again at the next launch",
    .timeLimit(.minutes(2)))
  func showsAndRestores() async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeDesktop-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: data) }
    // A copy: loading may write the store back, and the fixture stays as the Mac wrote it.
    try FileManager.default.copyItem(
      at: Self.macSessions, to: data.appendingPathComponent("sessions.json"))
    let suite = "polyvibe-desktop-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    let first = DesktopEnvironment(configuration: Self.configuration(data: data, suite: suite))
    await first.appModel.load()
    let names = first.appModel.sessions.map(\.name)
    #expect(names.contains("Persistance hors Mac — données, droits, secrets 🗝️"))
    #expect(names.contains("Ancienne session"))
    // The fixture's other session is archived, and an archived selection is not restored, as on
    // the Mac: it is unarchived first, by the model's own command, its column shown, then it is
    // selected.
    let sessionA = try #require(
      first.appModel.sessions.first { $0.id == first.appModel.selectedSessionID })
    let draftA = String(repeating: "日本語", count: 2_000)
    first.appModel.conversations.show(sessionA).draft = draftA
    let initial = first.appModel.selectedSessionID
    let target = try #require(first.appModel.sessions.first { $0.id != initial })
    if target.status == .archived { await first.appModel.restore(target.id) }
    // The sidebar shows one column of status at a time: the restored session's is shown.
    let column = try #require(first.appModel.sessions.first { $0.id == target.id }).taskStatus
    first.appModel.setColumn(column)
    #expect(first.appModel.displayedSessions.contains { $0.id == target.id })
    first.appModel.select(target.id)
    #expect(first.appModel.selectedSessionID == target.id)
    let composerB = first.appModel.conversations.show(target)
    #expect(composerB.draft.isEmpty)
    composerB.draft = "autre session"
    #expect(first.appModel.conversations.show(sessionA).draft == draftA)
    await first.shutdown(keepingAgentsRunning: false)

    let second = DesktopEnvironment(configuration: Self.configuration(data: data, suite: suite))
    #expect(await second.storedSelection() == target.id)
    await second.appModel.load()
    #expect(second.appModel.selectedSessionID == target.id)
    #expect(Set(second.appModel.sessions.map(\.id)) == Set(first.appModel.sessions.map(\.id)))
    let restoredA = second.appModel.conversations.show(sessionA)
    #expect(restoredA.draft == draftA)
    #expect(restoredA.attachments.isEmpty)
    #expect(second.appModel.conversations.show(target).draft == "autre session")
    await second.shutdown(keepingAgentsRunning: false)
  }

  @Test("A data folder that is not an absolute path is not taken")
  func relativeDataFolder() {
    let standard = DesktopEnvironment.dataDirectory(environment: [:])
    let relative = DesktopEnvironment.dataDirectory(environment: ["VIBE_DATA_DIRECTORY": "data"])
    #expect(relative == standard)
  }

  @Test("The notes' plain text is edited in UTF-16, as the model counts")
  func plainNotesText() {
    let text = PlainNotesText()
    text.setString("é🗝️x")
    // "é" is one unit, "🗝️" three (a pair and a variation selector).
    text.insert("ab", at: 4)
    #expect(text.string == "é🗝️abx")
    text.deleteCharacters(in: NSRange(location: 1, length: 3))
    #expect(text.string == "éabx")
    text.deleteCharacters(in: NSRange(location: 3, length: 10))
    #expect(text.string == "éab")
  }
}
