import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

@Suite("The sessions charged to a project folder (#673)")
struct ProjectUsageMembershipTests {
  private func session(
    _ path: String?, id: SessionID = SessionID(), parent: SessionID? = nil,
    main: String? = nil, archived: Bool = false
  ) -> WorkSession {
    WorkSession(
      id: id, name: "Task", status: archived ? .archived : .closed,
      repositories: path.map { [RepositoryContext(path: $0, mainRepositoryPath: main)] } ?? [],
      coordination: parent.map { .child(of: $0) })
  }

  private func members(_ sessions: [WorkSession], in path: String = "/project")
    -> ProjectUsageMembership
  {
    ProjectUsageMembership.resolve(
      folder: .lexical(path), sessions: sessions, resolution: SessionFolderResolution())
  }

  @Test("Includes archives and descendants, but not a similarly named folder or no folder")
  func paths() {
    let own = session("/project")
    let nested = session("/project/api", archived: true)
    let neighbor = session("/project-api")
    let unfiled = session(nil)
    #expect(members([own, nested, neighbor, unfiled]).ids == [own.id, nested.id])
    #expect(members([own, nested], in: "/").ids == [own.id, nested.id])
  }

  @Test("Delegation belongs to the root coordinator, once, even in another folder")
  func delegation() {
    let root = session("/project", archived: true)
    let child = session("/elsewhere", parent: root.id)
    let grandchild = session("/other-project", parent: child.id)
    let another = session("/outside")
    let foreignChild = session("/project", parent: another.id)
    let all = [grandchild, child, root, child, another, foreignChild]
    #expect(members(all).ids == [root.id, child.id, grandchild.id])
    #expect(members(all, in: "/elsewhere").ids.isEmpty)
  }

  @Test("Missing parents and cycles fall back to each session's folder and say so")
  func brokenLinks() {
    let a = SessionID(), b = SessionID()
    let first = session("/project", id: a, parent: b)
    let second = session("/outside", id: b, parent: a)
    let orphan = session("/project", parent: SessionID())
    let result = members([first, second, orphan])
    #expect(result.ids == [a, orphan.id])
    #expect(result.uncertain == result.ids)
    #expect(members([orphan, second, first]) == result)
  }

  @Test("Recorded worktree origins and canonical resolutions are reused")
  func canonicalPaths() {
    let worktree = session("/outside/worktree", main: "/project")
    let linked = session("/symlink")
    let missing = session("/project/gone")
    let result = ProjectUsageMembership.resolve(
      folder: .lexical("/project"), sessions: [worktree, linked, missing],
      resolution: SessionFolderResolution(
        keys: ["/symlink": .lexical("/project/api")], missing: [.lexical("/project/gone")]))
    #expect(result.ids == [worktree.id, linked.id, missing.id])
    #expect(result.uncertain.isEmpty)
  }

  @Test("A provisional Claude worktree is attributed to its repository")
  func provisionalWorktree() {
    let worktree = session("/project/.claude/worktrees/task")
    #expect(members([worktree]).ids == [worktree.id])
  }
}
