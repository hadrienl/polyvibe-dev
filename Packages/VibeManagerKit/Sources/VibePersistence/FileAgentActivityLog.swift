import Foundation
import VibeApplication
import VibeDomain

/// `AgentActivity/<session id>.log`: where each session's agent appends what it does (#45).
///
/// A file rather than a socket, because an agent can outlive the application (ADR 0017): what it
/// does while nobody listens is precisely what has to be read back at the next launch. Appending
/// never blocks the hook that writes, and nothing has to be running for the write to succeed.
///
/// The application only ever renames or removes a log, never truncates one: a hook may hold it
/// open at any moment, and a truncation would land its line in the middle of nothing.
public actor FileAgentActivityLog: AgentActivityLogStore {
  /// Past this size, once everything in it has been read, a log is moved aside and started anew.
  public static let rotationThreshold: UInt64 = 1024 * 1024

  private let directory: URL
  private let rotationThreshold: UInt64
  private let rotationGrace: Duration

  /// - Parameter rotationGrace: how long a log moved aside is still read, for the hooks that
  ///   opened it before the rename.
  public init(
    directory: URL = FileAgentActivityLog.defaultDirectory(),
    rotationThreshold: UInt64 = FileAgentActivityLog.rotationThreshold,
    rotationGrace: Duration = .milliseconds(500)
  ) {
    self.directory = directory
    self.rotationThreshold = rotationThreshold
    self.rotationGrace = rotationGrace
  }

  public static func defaultDirectory() -> URL {
    FileSessionRepository.defaultStoreURL().deletingLastPathComponent()
      .appendingPathComponent("AgentActivity", isDirectory: true)
  }

  public func prepareLog(for id: SessionID) throws -> URL {
    let url = logURL(for: id)
    let manager = FileManager.default
    if !manager.fileExists(atPath: directory.path) {
      try manager.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    // What a previous process reported is over: its reader was stopped with it.
    try? manager.removeItem(at: Self.rotatedURL(of: url))
    #if os(Linux)
      // Created beside the old log and renamed over it (#488): a file created once the old one is
      // deleted often gets its inode back on Linux, and a reader would resume in it as in the old.
      let fresh = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
      guard
        manager.createFile(
          atPath: fresh.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw CocoaError(.fileWriteNoPermission) }
      guard PlatformFiles.rename(fresh.path, to: url.path) else {
        try? manager.removeItem(at: fresh)
        throw CocoaError(.fileWriteNoPermission)
      }
    #else
      try? manager.removeItem(at: url)
      guard
        manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw CocoaError(.fileWriteNoPermission) }
    #endif
    return url
  }

  public func existingLog(for id: SessionID) -> URL? {
    let url = logURL(for: id)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  public func events(
    for id: SessionID,
    from position: AgentActivityLogPosition?
  ) -> AsyncStream<(AgentActivityEvent, AgentActivityLogPosition)> {
    let (stream, continuation) = AsyncStream<(AgentActivityEvent, AgentActivityLogPosition)>
      .makeStream(bufferingPolicy: .unbounded)
    let follower = AgentActivityLogFollower(
      url: logURL(for: id), rotationThreshold: rotationThreshold, rotationGrace: rotationGrace,
      continuation: continuation)
    continuation.onTermination = { _ in follower.stop() }
    follower.start(from: position)
    return stream
  }

  /// The log's size now, or the size of the one moved aside while it is still read and no hook
  /// has started the next.
  public func end(for id: SessionID) -> AgentActivityLogPosition? {
    let url = logURL(for: id)
    for candidate in [url, Self.rotatedURL(of: url)] {
      if let (identity, size) = FollowedFile.identityAndSize(of: candidate) {
        return AgentActivityLogPosition(fileIdentifier: identity, offset: size)
      }
    }
    return nil
  }

  public func removeLog(for id: SessionID) {
    let url = logURL(for: id)
    try? FileManager.default.removeItem(at: url)
    try? FileManager.default.removeItem(at: Self.rotatedURL(of: url))
  }

  private func logURL(for id: SessionID) -> URL {
    directory.appendingPathComponent("\(id.rawValue.uuidString).log", isDirectory: false)
  }

  static func rotatedURL(of url: URL) -> URL {
    url.appendingPathExtension("1")
  }
}

/// Reads one log as it grows, across its rotations. Everything it does happens on its own queue.
final class AgentActivityLogFollower: @unchecked Sendable {
  /// A line longer than this is not one a hook wrote: it is dropped rather than accumulated.
  static let maximumLineLength = 64 * 1024
  /// How often a log that is not there yet — or not there any more — is looked for again.
  static let retryInterval: DispatchTimeInterval = .milliseconds(250)
  /// How often the log is looked at where the system reports nothing of a file's changes: outside
  /// the Mac, libdispatch has no file system sources (#488).
  static let pollInterval: DispatchTimeInterval = .milliseconds(100)

  private let url: URL
  private let rotationThreshold: UInt64
  private let rotationGrace: Duration
  private let continuation: AsyncStream<(AgentActivityEvent, AgentActivityLogPosition)>.Continuation
  private let queue = DispatchQueue(label: "com.hadrienl.VibeManager.agent-activity-log")

  private var file: FollowedFile?
  private var fileIdentifier: UInt64 = 0
  private var offset: UInt64 = 0
  private var pending = Data()
  #if canImport(Darwin)
    private var source: (any DispatchSourceFileSystemObject)?
  #else
    private var source: (any DispatchSourceTimer)?
    /// Which timer is the current one: the timer is no class outside the Mac, to compare by identity.
    private var generation = 0
  #endif
  private var isStopped = false

  init(
    url: URL,
    rotationThreshold: UInt64,
    rotationGrace: Duration,
    continuation: AsyncStream<(AgentActivityEvent, AgentActivityLogPosition)>.Continuation
  ) {
    self.url = url
    self.rotationThreshold = rotationThreshold
    self.rotationGrace = rotationGrace
    self.continuation = continuation
  }

  func start(from position: AgentActivityLogPosition?) {
    queue.async { self.open(resumingAt: position) }
  }

  func stop() {
    queue.async {
      self.isStopped = true
      self.close()
    }
  }

  private func open(resumingAt position: AgentActivityLogPosition?) {
    guard !isStopped else { return }
    guard let file = FollowedFile.open(url) else {
      queue.asyncAfter(deadline: .now() + Self.retryInterval) { self.open(resumingAt: nil) }
      return
    }
    guard let (identity, size) = file.identityAndSize() else {
      file.close()
      queue.asyncAfter(deadline: .now() + Self.retryInterval) { self.open(resumingAt: nil) }
      return
    }
    self.file = file
    fileIdentifier = identity
    file.restrictToOwner()
    pending = Data()
    // A position is only good for the file it was taken in, and only if the file still reaches it.
    if let position, position.fileIdentifier == fileIdentifier, position.offset <= size {
      offset = position.offset
    } else {
      offset = 0
    }

    #if canImport(Darwin)
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: file.descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke],
        queue: queue)
      // The descriptor is closed once the source lets go of it, never under it.
      source.setCancelHandler { file.close() }
      source.setEventHandler { [weak self, weak source] in
        // An event still queued for a source already let go of says nothing about the current file.
        guard let self, let source, source === self.source else { return }
        self.drain()
        let event = source.data
        if !event.intersection([.delete, .rename, .revoke]).isEmpty {
          self.reopen()
        } else {
          self.rotateIfNeeded()
        }
      }
    #else
      let source = DispatchSource.makeTimerSource(queue: queue)
      source.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval)
      source.setCancelHandler { file.close() }
      generation += 1
      let current = generation
      source.setEventHandler { [weak self] in
        // A tick still queued for a timer already let go of says nothing about the current file.
        guard let self, current == self.generation, self.source != nil else { return }
        self.drain()
        // The name no longer leading to this file is its rename or its removal.
        if FollowedFile.identityAndSize(of: self.url)?.identity != self.fileIdentifier {
          self.reopen()
        } else {
          self.rotateIfNeeded()
        }
      }
    #endif
    self.source = source
    source.resume()
    drain()
    rotateIfNeeded()
  }

  /// The file was moved aside or removed: what it still held has been read, and the next one —
  /// created by the next hook — is followed from its start.
  private func reopen() {
    let rotated = AgentActivityLogFollower.rotatedURL(of: url)
    // No more events from this file, but it stays readable: a hook that opened it before the
    // rename may still be writing to it, and its line is read once it has had a moment to land.
    let kept = file?.duplicate()
    close()
    let (seconds, attoseconds) = rotationGrace.components
    let grace = DispatchTimeInterval.milliseconds(
      Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000))
    queue.asyncAfter(deadline: .now() + grace) {
      if let kept {
        self.drain(kept)
        kept.close()
      }
      try? FileManager.default.removeItem(at: rotated)
      self.open(resumingAt: nil)
    }
  }

  private func rotateIfNeeded() {
    guard file != nil, offset >= rotationThreshold, pending.isEmpty else { return }
    // Taken from there at once, rather than when the rename is reported: the follower moved the
    // file itself, and the event is not reported everywhere.
    guard
      (try? FileManager.default.moveItem(
        at: url, to: AgentActivityLogFollower.rotatedURL(of: url))) != nil
    else { return }
    reopen()
  }

  private func close() {
    if let source {
      // Its cancel handler closes the descriptor.
      source.cancel()
      self.source = nil
    } else {
      file?.close()
    }
    file = nil
  }

  private func drain() {
    if let file { drain(file) }
  }

  private func drain(_ file: FollowedFile) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes { bytes in
        file.read(into: bytes, at: offset + UInt64(pending.count))
      }
      guard count > 0 else { break }
      pending.append(contentsOf: buffer[0..<count])
      consumeLines()
    }
  }

  private func consumeLines() {
    // Walked through once, and the rest kept once: a log read back from its start holds thousands
    // of short lines.
    var start = pending.startIndex
    while let newline = pending[start...].firstIndex(of: 0x0A) {
      let line = pending[start..<newline]
      offset += UInt64(newline - start + 1)
      start = newline + 1
      if let event = Self.parse(line) {
        continuation.yield(
          (event, AgentActivityLogPosition(fileIdentifier: fileIdentifier, offset: offset)))
      }
    }
    if start > pending.startIndex { pending = Data(pending[start...]) }
    if pending.count > Self.maximumLineLength {
      offset += UInt64(pending.count)
      pending = Data()
    }
  }

  /// `name ⇥ seconds since 1970 ⇥ payload`. Anything else is not a line a hook wrote.
  static func parse(_ line: Data) -> AgentActivityEvent? {
    let fields = line.split(separator: 0x09, maxSplits: 2, omittingEmptySubsequences: false)
    guard fields.count >= 2,
      let name = String(data: fields[0], encoding: .utf8), !name.isEmpty,
      let seconds = String(data: fields[1], encoding: .utf8).flatMap(TimeInterval.init)
    else { return nil }
    let payload = fields.count == 3 && !fields[2].isEmpty ? Data(fields[2]) : nil
    return AgentActivityEvent(
      name: name, date: Date(timeIntervalSince1970: seconds), payload: payload)
  }

  static func rotatedURL(of url: URL) -> URL {
    FileAgentActivityLog.rotatedURL(of: url)
  }
}
