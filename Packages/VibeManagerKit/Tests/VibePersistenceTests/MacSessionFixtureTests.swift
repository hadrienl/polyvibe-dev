import Foundation
import Testing
import VibeDomain

@testable import VibePersistence

@Suite("A session file written on a Mac, read on every platform (#488)")
struct MacSessionFixtureTests {
  private static var fixture: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures", isDirectory: true)
      .appendingPathComponent(MacSessionFixture.fileName)
  }

  @Test("The Mac's sessions.json reads as the sessions it holds")
  func readsTheMacFile() async throws {
    // A copy: reading may write the store back, and the fixture must stay as the Mac wrote it.
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeMacFixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = directory.appendingPathComponent("sessions.json")
    try FileManager.default.copyItem(at: Self.fixture, to: store)

    let sessions = try await FileSessionRepository(storeURL: store).sessions()

    #expect(Set(sessions) == Set(MacSessionFixture.sessions))
  }

  #if canImport(Darwin)
    @Test(
      "Writes the fixture, on a Mac, when asked",
      .enabled(if: ProcessInfo.processInfo.environment["VIBE_WRITE_MAC_SESSION_FIXTURE"] == "1"))
    func writesTheFixture() async throws {
      try? FileManager.default.removeItem(at: Self.fixture)
      let repository = FileSessionRepository(storeURL: Self.fixture)
      for session in MacSessionFixture.sessions.reversed() {
        try await repository.save(session)
      }
    }
  #endif
}
