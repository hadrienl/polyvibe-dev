import Foundation
import Testing
import VibeAgents
import VibeApplication

@testable import VibeDesktopComposition
@testable import VibePresentation

@MainActor
@Suite("The library of alert sounds outside the Mac")
struct DesktopAlertSoundsTests {
  @Test("An export that fails says so, and the log says at which step")
  func exportFailed() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("AlertSounds-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let suite = "polyvibe-alert-sounds-tests-\(UUID().uuidString)"
    defer {
      UserDefaults.standard.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let log = RecordingDiagnosticLog()
    let sounds = DesktopEnvironment.alertSounds(
      in: folder, defaultsSuite: suite, agents: AgentProviderRegistry(providers: []),
      player: StandInSoundPlayer(), diagnostics: log)
    let file = folder.appendingPathComponent("Ding.wav")
    try AlertSoundWave.encode([Float](repeating: 0.5, count: 4_410), sampleRate: 44_100)
      .write(to: file)
    await sounds.importFile(file)
    let id = try #require(sounds.entries.first?.id)

    let missing = folder.appendingPathComponent("missing", isDirectory: true)
    await sounds.export(id, to: missing.appendingPathComponent("Ding.wav"))
    #expect(sounds.problem == .exporting)
    await sounds.remove(id)
    await sounds.export(id, to: folder.appendingPathComponent("Exported.wav"))
    #expect(sounds.problem == .exporting)
    #expect(
      log.events(named: "alertSound.exportFailed").map { $0.value(of: "step") } == [
        .token("write"), .token("library"),
      ])
  }
}
