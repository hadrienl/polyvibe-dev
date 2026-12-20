import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePersistence

@Suite("Keeping coordinators and their children in the store")
struct SessionCoordinationStoreTests {
  private func session(
    _ name: String, id: SessionID = SessionID(), coordination: SessionCoordination? = nil
  ) -> WorkSession {
    WorkSession(
      id: id, name: name, createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), coordination: coordination)
  }

  @Test("A v10 store keeps a coordinator, its children and the ordinary sessions")
  func roundTrip() throws {
    let codec = SessionStoreCodec()
    let parent = SessionID()
    let sessions = [
      session("V2", id: parent, coordination: .coordinator),
      session("#351", coordination: .child(of: parent)),
      session("Alone"),
    ]

    let decoded = try codec.decode(try codec.encode(sessions: sessions))

    #expect(!decoded.requiresRewrite)
    #expect(decoded.sessions.map(\.coordination) == [.coordinator, .child(of: parent), nil])
  }

  @Test("A child kept without artifacts stays so, and nothing is written for the others (#725)")
  func withoutArtifacts() throws {
    let codec = SessionStoreCodec()
    let parent = SessionID()
    let lean = WorkSession(
      name: "#351", createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), coordination: .child(of: parent),
      withoutArtifacts: true)
    let data = try codec.encode(sessions: [lean, session("Alone")])
    let decoded = try codec.decode(data)
    #expect(decoded.sessions.map(\.withoutArtifacts) == [true, false])
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.components(separatedBy: "withoutArtifacts").count - 1 == 1)
  }

  @Test("A v9 store has ordinary sessions only, and is rewritten in v10")
  func v9IsMigrated() throws {
    let codec = SessionStoreCodec()
    let v10 = String(
      decoding: try codec.encode(sessions: [session("A"), session("B")]), as: UTF8.self)
    #expect(v10.contains(#""schemaVersion" : 11"#))
    let v9 = v10.replacingOccurrences(of: #""schemaVersion" : 11"#, with: #""schemaVersion" : 9"#)

    let decoded = try codec.decode(Data(v9.utf8))

    #expect(decoded.requiresRewrite)
    #expect(decoded.sessions.map(\.coordination) == [nil, nil])
  }

  @Test("A role written by a later build reads as an ordinary session instead of failing the store")
  func unknownRoleIsIgnored() throws {
    let codec = SessionStoreCodec()
    let text = String(
      decoding: try codec.encode(sessions: [session("A", coordination: .coordinator)]),
      as: UTF8.self
    )
    .replacingOccurrences(of: #""role" : "coordinator""#, with: #""role" : "conductor""#)

    let decoded = try codec.decode(Data(text.utf8))

    #expect(decoded.sessions.map(\.coordination) == [nil])
  }

  @Test("A child said to be its own reads as an ordinary session")
  func selfChildIsIgnored() throws {
    let codec = SessionStoreCodec()
    let id = SessionID()
    let other = SessionID()
    let text = String(
      decoding: try codec.encode(sessions: [session("A", id: id, coordination: .child(of: other))]),
      as: UTF8.self
    )
    .replacingOccurrences(
      of: other.rawValue.uuidString, with: id.rawValue.uuidString)

    let decoded = try codec.decode(Data(text.utf8))

    #expect(decoded.sessions.map(\.coordination) == [nil])
  }

  @Test("A session cannot be validated as its own child")
  func selfChildIsInvalid() {
    let id = SessionID()
    #expect(throws: WorkSessionValidationError.selfCoordinated) {
      try session("A", id: id, coordination: .child(of: id)).validate()
    }
  }
}

@Suite("Keeping what coordinators asked for")
struct FileCoordinationStoreTests {
  private func directory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("coordination-\(UUID().uuidString)", isDirectory: true)
  }

  @Test("Wake-ups are kept across a relaunch, and taken away one by one")
  func wakes() async {
    let folder = directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FileCoordinationStore(directory: folder)
    let first = SessionID()
    let second = SessionID()
    let wake = CoordinationWake(date: Date(timeIntervalSince1970: 1_000), reason: "check #351")
    await store.setWake(wake, for: first)
    await store.setWake(CoordinationWake(date: Date(), reason: "x"), for: second)
    await store.setWake(nil, for: second)
    #expect(await FileCoordinationStore(directory: folder).wakes() == [first: wake])
  }

  @Test("Validated transfers survive restart and stay pending until integration is confirmed")
  func obligations() async throws {
    let folder = directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let coordinator = SessionID()
    let source = SessionID()
    let destination = SessionID()
    let obligation = CoordinationObligation(
      destination: destination, source: source, commit: "6c7ae1d5", action: "Integrate in PR #233")
    let store = FileCoordinationStore(directory: folder)
    try await store.record(obligation, for: coordinator)
    let validation = CoordinationBuildValidation(
      buildSHA: "6c7ae1d5", confirmation: "iPhone fix validated")
    try await store.updateObligation(
      obligation.id, for: coordinator, validation: validation, evidence: nil)
    let reopened = FileCoordinationStore(directory: folder)
    let pending = try #require(try await reopened.obligations(for: coordinator).first)
    #expect(pending.validation == validation)
    #expect(pending.concerns(destination))
    #expect(pending.concerns(source))
    #expect(try await reopened.obligations(for: SessionID()).isEmpty)
    try await reopened.updateObligation(
      obligation.id, for: coordinator, validation: nil,
      evidence: "Verified PR #233 contains fix and regression test at different SHA")
    let completed = try #require(
      try await FileCoordinationStore(directory: folder).obligations(for: coordinator).first)
    #expect(completed.validation == validation)
    #expect(!completed.concerns(destination))
    #expect(completed.evidence != nil)
  }

  @Test("An unreadable document is an empty one")
  func unreadable() async throws {
    let folder = directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{".utf8).write(to: folder.appendingPathComponent("wakes.json"))
    #expect(await FileCoordinationStore(directory: folder).wakes().isEmpty)
  }
}

@MainActor
@Suite("Settings › Coordination, kept on this Mac")
struct UserDefaultsCoordinationPreferencesTests {
  @Test("A child publishes artifacts only when asked, until the user lets every one (#725)")
  func childrenPublishArtifacts() {
    let suite = "vibe.manager.tests.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let preferences = UserDefaultsCoordinationPreferences(suiteName: suite)
    #expect(!preferences.childrenPublishArtifacts)
    preferences.childrenPublishArtifacts = true
    #expect(UserDefaultsCoordinationPreferences(suiteName: suite).childrenPublishArtifacts)
  }

  @Test("A coordinator is compacted at rest until the user turns it off (#690)")
  func compactsCoordinators() {
    let suite = "vibe.manager.tests.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let preferences = UserDefaultsCoordinationPreferences(suiteName: suite)
    #expect(preferences.compactsCoordinators)
    preferences.compactsCoordinators = false
    #expect(!UserDefaultsCoordinationPreferences(suiteName: suite).compactsCoordinators)
    #expect(
      UserDefaultsCoordinationPreferences(suiteName: suite).maximumRunningChildren
        == CoordinationLimits.defaultRunningChildren)
  }
}
