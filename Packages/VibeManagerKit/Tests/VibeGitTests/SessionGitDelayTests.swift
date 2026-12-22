import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeGit

/// The two seconds of #498, "a file changed on disk appears in less than 2 s". The list the ticket
/// named is gone (#578): the delay is held on the Git data the platforms share, read as the
/// handover summary reads them when it opens — `ReadSessionGit`, composed as the applications
/// compose it, with the real git.
@Suite("How soon a session's Git data say a file changed", .serialized)
struct SessionGitDelayTests {
  @Test("A file modified, created then deleted on disk is in the next reading, within 2 s")
  func withinTwoSeconds() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    let repository = sandbox.path("dépôt à lire")
    try await makeRepository(at: repository)
    let session = WorkSession(
      name: "Reading", status: .active, createdAt: Date(), updatedAt: Date(), startedAt: Date(),
      repositories: [RepositoryContext(path: repository)])
    let read = ReadSessionGit(
      branches: ReadSessionBranchReport(reader: GitActivityReader()), statuses: GitStatusReader())
    let before = try #require(await read(for: session).statuses.values.first)
    #expect(before.counts.unstaged == 0 && before.counts.untracked == 0)

    let readme = URL(fileURLWithPath: repository).appendingPathComponent("README")
    let note = URL(fileURLWithPath: repository).appendingPathComponent("note d’été.txt")
    let steps: [(what: String, unstaged: Int, untracked: Int, act: () throws -> Void)] = [
      ("modified", 1, 0, { try Data("hello, longer\n".utf8).write(to: readme) }),
      ("created", 1, 1, { try Data("new\n".utf8).write(to: note) }),
      ("deleted", 1, 0, { try FileManager.default.removeItem(at: note) }),
    ]
    var delays: [Duration] = []
    for step in steps {
      try step.act()
      let start = ContinuousClock.now
      let status = try #require(await read(for: session).statuses.values.first)
      delays.append(ContinuousClock.now - start)
      // The first reading after the change says it: nothing kept from the one before.
      #expect(status.counts.unstaged == step.unstaged, "\(step.what)")
      #expect(status.counts.untracked == step.untracked, "\(step.what)")
    }
    // The median: one reading in three may meet a runner frozen meanwhile (#490), not two.
    #expect(delays.sorted()[1] < .seconds(2), "The readings took \(delays)")
  }
}
