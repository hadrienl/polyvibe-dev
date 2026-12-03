import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePersistence

@Suite("Keeping the sessions that wait for their quota (#681)")
struct QuotaResumeStoreTests {
  @Test("Waits are kept across a relaunch, and taken away one by one")
  func waits() async {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("quota-resume-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FileQuotaResumeStore(directory: folder)
    let first = SessionID()
    let second = SessionID()
    let wait = QuotaWait(
      providerID: "codex", windowIDs: ["300"], resetsAt: Date(timeIntervalSince1970: 1_000),
      resumesAt: Date(timeIntervalSince1970: 1_180))
    await store.setWait(wait, for: first)
    await store.setWait(wait, for: second)
    await store.setWait(nil, for: second)
    #expect(await FileQuotaResumeStore(directory: folder).waits() == [first: wait])
  }
}
