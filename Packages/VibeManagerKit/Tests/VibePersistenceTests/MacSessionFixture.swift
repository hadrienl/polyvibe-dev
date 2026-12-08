import Foundation
import VibeDomain

/// The sessions `Fixtures/mac-sessions.json` holds (#488): written on a Mac by `FileSessionRepository`
/// with `VIBE_WRITE_MAC_SESSION_FIXTURE=1 swift test --filter MacSessionFixtureTests`, and read
/// back on Windows and Linux. Their dates are whole seconds, and their identifiers fixed, so that
/// the file and these values say the same thing anywhere.
enum MacSessionFixture {
  static let fileName = "mac-sessions.json"

  static let sessions: [WorkSession] = {
    let created = Date(timeIntervalSince1970: 1_790_000_000)
    let updated = Date(timeIntervalSince1970: 1_790_003_600)
    var running = WorkSession(
      id: SessionID(rawValue: uuid("6F1C2E1A-6B0A-4C35-9C1E-0D0F5A1B2C3D")),
      name: "Persistance hors Mac — données, droits, secrets 🗝️",
      initialPrompt: "Port VibePersistence to Windows and Linux.\nKeep the Mac's format.",
      agent: SessionAgentConfiguration(
        providerID: "claude", modelID: "claude-opus-5-5", resumeIdentifier: "conversation-488",
        effort: "high"),
      appearance: SessionAppearance(symbolName: "externaldrive.fill", colorHex: "#FF9500"),
      status: .active,
      createdAt: created,
      updatedAt: updated,
      startedAt: created,
      repositories: [
        RepositoryContext(
          id: RepositoryID(rawValue: uuid("DF664E6F-00BB-4A3A-B590-8A19729E64EB")),
          path: "/Users/someone/Projects/polyvibe",
          git: GitSnapshot(
            repositoryRootPath: "/Users/someone/Projects/polyvibe",
            worktreePath: "/Users/someone/Projects/polyvibe/.claude/worktrees/feat-488",
            branchName: "feat/488-persistence-outside-mac",
            headRevision: "ec973148",
            isDirty: true,
            capturedAt: updated
          )
        )
      ],
      template: PromptTemplateReference(id: "implement", name: "Implement", revision: "3")
    )
    let archived = WorkSession(
      id: SessionID(rawValue: uuid("0B7D9E44-2F61-4E8B-A3C5-7E9F1D2C3B4A")),
      name: "Ancienne session",
      initialPrompt: "",
      agent: SessionAgentConfiguration(providerID: "codex", modelID: "gpt-5"),
      status: .archived,
      createdAt: created,
      updatedAt: updated,
      closedAt: updated,
      archivedAt: updated,
      startedAt: created,
      legacyNotes: "Une note écrite à la main."
    )
    // The store gives a new session the place above the others: written last, it comes first.
    running.rank = -1
    return [running, archived]
  }()

  private static func uuid(_ text: String) -> UUID {
    guard let uuid = UUID(uuidString: text) else { preconditionFailure("not a UUID: \(text)") }
    return uuid
  }
}
