import Foundation
import VibeApplication

/// What a watch gathered since it last spoke, said the way `FSEventsFileChangeObserver` says it.
///
/// FSEvents groups what happens within its latency into one callback, and with `NoDefer` delivers
/// the first event after a quiet spell at once. The observers of Windows and Linux (#486) read
/// their events one by one and gather them here, so that whoever listens hears the same rhythm on
/// the three platforms: folders that moved, then that everything must be read again, then the paths
/// that changed.
struct FileChangeBatch {
  private(set) var changed: [String] = []
  private var seen: Set<String> = []
  private var roots: [String] = []
  private var rescan = false
  private var firstAt: ContinuousClock.Instant?
  private var lastDeliveredAt: ContinuousClock.Instant?

  var isEmpty: Bool { firstAt == nil }

  mutating func change(_ path: String, at now: ContinuousClock.Instant) {
    note(now)
    if seen.insert(path).inserted { changed.append(path) }
  }

  mutating func rootChanged(_ root: String, at now: ContinuousClock.Instant) {
    note(now)
    if !roots.contains(root) { roots.append(root) }
  }

  mutating func mustRescan(at now: ContinuousClock.Instant) {
    note(now)
    rescan = true
  }

  /// When what was gathered is due: at once after a quiet spell, `latency` after the previous
  /// delivery otherwise. `nil` when there is nothing to say.
  func deadline(latency: Duration) -> ContinuousClock.Instant? {
    guard let firstAt else { return nil }
    guard let lastDeliveredAt else { return firstAt }
    return max(firstAt, lastDeliveredAt + latency)
  }

  /// The signals gathered, in FSEvents' order, and an empty batch.
  mutating func take(at now: ContinuousClock.Instant) -> [FileChangeSignal] {
    var signals = roots.map(FileChangeSignal.rootChanged)
    if rescan { signals.append(.mustRescan) }
    if !changed.isEmpty { signals.append(.changed(changed)) }
    self = FileChangeBatch()
    lastDeliveredAt = now
    return signals
  }

  private mutating func note(_ now: ContinuousClock.Instant) {
    if firstAt == nil { firstAt = now }
  }
}

/// A folder's tree as it stands, to be compared with what it was: how an observer that cannot be
/// told what changed (#486, a Linux whose `max_user_watches` is used up) finds out by looking.
///
/// Read without following links, as FSEvents watches: a link to a folder is a file here.
struct DirectorySnapshot: Equatable {
  struct Entry: Equatable {
    var isDirectory: Bool
    var size: UInt64
    var modified: Date?
    var identity: UInt64?
  }

  private(set) var entries: [String: Entry]

  /// `nil` when `root` is not a folder.
  static func take(of root: String) -> DirectorySnapshot? {
    let manager = FileManager.default
    // The watched folder itself may be reached through a link, as FSEvents reaches it.
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
      return nil
    }
    var entries: [String: Entry] = [:]
    var pending = [root]
    while let folder = pending.popLast() {
      guard let names = try? manager.contentsOfDirectory(atPath: folder) else { continue }
      for name in names {
        let path = joined(folder, name)
        guard let entry = entry(at: path, manager: manager) else { continue }
        entries[path] = entry
        if entry.isDirectory { pending.append(path) }
      }
    }
    return DirectorySnapshot(entries: entries)
  }

  /// The paths created, removed or modified from `self` to `newer`, sorted.
  func changes(to newer: DirectorySnapshot) -> [String] {
    var paths: [String] = []
    for (path, entry) in newer.entries where entries[path] != entry {
      paths.append(path)
    }
    for path in entries.keys where newer.entries[path] == nil {
      paths.append(path)
    }
    return paths.sorted()
  }

  static func joined(_ folder: String, _ name: String) -> String {
    #if os(Windows)
      let separator = "\\"
    #else
      let separator = "/"
    #endif
    return folder.hasSuffix("/") || folder.hasSuffix("\\")
      ? folder + name : folder + separator + name
  }

  private static func entry(at path: String, manager: FileManager) -> Entry? {
    guard let attributes = try? manager.attributesOfItem(atPath: path) else { return nil }
    return Entry(
      isDirectory: attributes[.type] as? FileAttributeType == .typeDirectory,
      size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
      modified: attributes[.modificationDate] as? Date,
      identity: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
  }
}
