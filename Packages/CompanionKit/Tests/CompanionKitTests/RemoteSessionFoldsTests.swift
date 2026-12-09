import CompanionCore
import Foundation
import Testing

private func session(_ id: String, folder: String = "/a") -> RemoteSession {
  RemoteSession(
    id: id, name: id, folderPath: folder, folderName: folder, agentName: "Claude", status: .doing,
    activity: .idle, appearance: RemoteAppearance(symbol: "star", color: "#000000", iconID: nil),
    updatedAt: Date(timeIntervalSince1970: 0))
}

/// A suite of its own for each test, emptied once it is done.
private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
  let name = "RemoteSessionFoldsTests." + UUID().uuidString
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  try body(defaults)
}

@Test("What is folded on a Mac comes back for that Mac, and for no other")
func foldsKeptByMac() {
  withDefaults { defaults in
    let folds = RemoteSessionFolds(folders: ["/a"], coordinators: ["c"], shownDone: ["d"])
    folds.save(macID: "mac-1", to: defaults)
    #expect(RemoteSessionFolds.load(macID: "mac-1", from: defaults) == folds)
    #expect(RemoteSessionFolds.load(macID: "mac-2", from: defaults) == RemoteSessionFolds())
  }
}

@Test("A Mac forgotten forgets its folds; the others keep theirs")
func forgottenMac() {
  withDefaults { defaults in
    let first = RemoteSessionFolds(folders: ["/a"])
    let second = RemoteSessionFolds(coordinators: ["c"])
    first.save(macID: "mac-1", to: defaults)
    second.save(macID: "mac-2", to: defaults)
    RemoteSessionFolds.forget(macID: "mac-1", in: defaults)
    #expect(RemoteSessionFolds.load(macID: "mac-1", from: defaults) == RemoteSessionFolds())
    #expect(RemoteSessionFolds.load(macID: "mac-2", from: defaults) == second)
  }
}

@Test("Nothing folded leaves no key behind, and a value unread is nothing folded")
func emptyAndUnreadable() {
  withDefaults { defaults in
    RemoteSessionFolds(folders: ["/a"]).save(macID: "mac", to: defaults)
    RemoteSessionFolds().save(macID: "mac", to: defaults)
    #expect(defaults.object(forKey: "remoteSessionFolds.mac") == nil)
    defaults.set(Data("not json".utf8), forKey: "remoteSessionFolds.mac")
    #expect(RemoteSessionFolds.load(macID: "mac", from: defaults) == RemoteSessionFolds())
  }
}

@Test("Folders and sessions no longer listed are dropped")
func pruned() {
  let folds = RemoteSessionFolds(
    folders: ["/a", "/gone"], coordinators: ["c", "gone"], shownDone: ["c", "old"])
  let pruned = folds.pruned(to: [session("c", folder: "/a"), session("k", folder: "/b")])
  #expect(pruned == RemoteSessionFolds(folders: ["/a"], coordinators: ["c"], shownDone: ["c"]))
}

@Test("An empty list, as one still to come over a reconnection, drops nothing")
func emptyListKeepsAll() {
  let folds = RemoteSessionFolds(folders: ["/a"], coordinators: ["c"], shownDone: ["c"])
  #expect(folds.pruned(to: []) == folds)
}
