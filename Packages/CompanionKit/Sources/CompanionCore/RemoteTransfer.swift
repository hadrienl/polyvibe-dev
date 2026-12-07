import Foundation

/// A message's files sent ahead of it, in chunks (#698): a video weighs far more than one frame
/// holds. The phone sends each file's chunks, the Mac writes them to disk as they come and says how
/// many it has; once every file is whole there, the message names them by their transfer.
public enum RemoteTransfer {
  /// A chunk's bytes. In base64, with JSON escaping each `/` of it — twice the size at worst —
  /// 4 MB take under 11 MB of a frame: well within `RemoteFrame.maximumLength`, and the link's.
  public static let chunkLength = 4_000_000
  /// The most the files a phone sends at once may weigh together, on the Mac's disk until their
  /// message claims them: a few minutes of video.
  public static let maximumLength = 500_000_000
  /// The chunks sent and not yet acknowledged: two keep the link busy while the Mac writes, and
  /// neither end holds more than that in memory.
  public static let window = 2

  /// The chunks a file of `length` bytes is cut into: one, empty, for an empty file.
  public static func chunkCount(length: Int, chunkLength: Int = chunkLength) -> Int {
    max(1, (length + chunkLength - 1) / chunkLength)
  }

  /// A name the phone gave, made one name of the folder it is written in: never a path, a hidden
  /// file, `.` or `..`, a control character, nor longer than a file system takes. Its extension is
  /// kept, the agent reads the file by it.
  public static func safeName(_ name: String, fallback: String = "file") -> String {
    let last = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init)
    var cleaned = String(
      String.UnicodeScalarView(
        (last ?? "").unicodeScalars.filter {
          $0 != ":" && $0 != "\\" && $0.properties.generalCategory != .control
        })
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    while cleaned.hasPrefix(".") { cleaned.removeFirst() }
    guard !cleaned.isEmpty else { return fallback }
    guard cleaned.utf8.count > 255 else { return cleaned }
    let pathExtension = (cleaned as NSString).pathExtension
    let suffix = pathExtension.isEmpty || pathExtension.utf8.count > 16 ? "" : "." + pathExtension
    var base = suffix.isEmpty ? cleaned : (cleaned as NSString).deletingPathExtension
    while base.utf8.count + suffix.utf8.count > 255 { base.removeLast() }
    return base + suffix
  }
}

/// A piece of a file sent ahead of its message. Every chunk repeats what the file is, so the Mac
/// checks each against the first.
public struct RemoteFileChunk: Codable, Hashable, Sendable {
  /// Chosen by the phone, a key of its own transfers alone: never part of a path on the Mac.
  public var transferID: String
  public var name: String
  /// The whole file's bytes.
  public var length: Int
  public var index: Int
  public var count: Int
  public var data: Data

  public init(
    transferID: String, name: String, length: Int, index: Int, count: Int, data: Data
  ) {
    self.transferID = transferID
    self.name = name
    self.length = length
    self.index = index
    self.count = count
    self.data = data
  }
}

/// A file joined in the phone's composer, until it is sent: a photo's bytes, or a copy on the
/// phone's disk — a video, a document — read a chunk at a time.
public struct RemoteOutgoingFile: Hashable, Sendable, Identifiable {
  public enum Content: Hashable, Sendable {
    case data(Data)
    case file(URL)
  }

  public let id: UUID
  public var name: String
  public var length: Int
  public var content: Content

  public init(name: String, data: Data) {
    id = UUID()
    self.name = name
    length = data.count
    content = .data(data)
  }

  public init(name: String, file: URL, length: Int) {
    id = UUID()
    self.name = name
    self.length = length
    content = .file(file)
  }

  /// `count` bytes from `offset`, fewer at the end.
  public func read(offset: Int, count: Int) throws -> Data {
    switch content {
    case .data(let data):
      let start = data.startIndex + min(offset, data.count)
      return data.subdata(in: start..<min(start + count, data.endIndex))
    case .file(let url):
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      try handle.seek(toOffset: UInt64(offset))
      return try handle.read(upToCount: count) ?? Data()
    }
  }

  /// Its bytes in one piece, for a Mac older than protocol 7.
  public func inline() throws -> RemoteFile {
    switch content {
    case .data(let data): RemoteFile(name: name, data: data)
    case .file(let url): RemoteFile(name: name, data: try Data(contentsOf: url))
    }
  }

  /// The most a message's files may weigh together for a Mac speaking `version`: chunked from
  /// protocol 7, one frame's worth before. A Mac not known yet is taken to be recent; the send
  /// checks again.
  public static func maximumTotalLength(forMac version: Int?) -> Int {
    version == nil || CompanionRemote.takesFileTransfers(version)
      ? RemoteTransfer.maximumLength : RemoteFile.maximumTotalLength
  }

  /// Whether `length` more bytes can join `files` in one message to a Mac speaking `version`.
  public static func fits(_ length: Int, joining files: [RemoteOutgoingFile], forMac version: Int?)
    -> Bool
  {
    files.reduce(length) { $0 + $1.length } <= maximumTotalLength(forMac: version)
  }
}

/// The phone's side of a message's files: which chunk goes next, and how much of the files the Mac
/// has acknowledged. No more than `window` chunks are on their way at once.
public struct RemoteTransferUpload: Sendable {
  /// A chunk to send, read from its file only when it goes.
  public struct Piece: Sendable {
    public var transferID: String
    public var file: RemoteOutgoingFile
    public var index: Int
    public var count: Int
    public var chunkLength: Int

    public func load() throws -> RemoteFileChunk {
      RemoteFileChunk(
        transferID: transferID, name: file.name, length: file.length, index: index, count: count,
        data: try file.read(offset: index * chunkLength, count: chunkLength))
    }
  }

  private struct Item: Sendable {
    var transferID: String
    var file: RemoteOutgoingFile
    var count: Int
    var sent = 0
    var acknowledged = 0
  }

  private var items: [Item]
  private let chunkLength: Int
  private let window: Int

  public init(
    files: [RemoteOutgoingFile], chunkLength: Int = RemoteTransfer.chunkLength,
    window: Int = RemoteTransfer.window, makeID: () -> String = { UUID().uuidString }
  ) {
    self.chunkLength = chunkLength
    self.window = max(1, window)
    items = files.map {
      Item(
        transferID: makeID(), file: $0,
        count: RemoteTransfer.chunkCount(length: $0.length, chunkLength: chunkLength))
    }
  }

  /// What the message names, in the order of its files.
  public var transferIDs: [String] { items.map(\.transferID) }

  /// The transfers a chunk of went: what the Mac may hold.
  public var startedTransferIDs: [String] { items.filter { $0.sent > 0 }.map(\.transferID) }

  public func holds(_ transferID: String) -> Bool {
    items.contains { $0.transferID == transferID }
  }

  /// Every file whole on the Mac.
  public var isComplete: Bool { items.allSatisfy { $0.acknowledged == $0.count } }

  /// How much of the files the Mac has, from 0 to 1.
  public var fractionReceived: Double {
    let total = items.reduce(0) { $0 + $1.file.length }
    guard total > 0 else {
      let chunks = items.reduce(0) { $0 + $1.count }
      return chunks == 0 ? 1 : Double(items.reduce(0) { $0 + $1.acknowledged }) / Double(chunks)
    }
    let received = items.reduce(0) {
      $0 + min($1.acknowledged * chunkLength, $1.file.length)
    }
    return Double(received) / Double(total)
  }

  private var inFlight: Int { items.reduce(0) { $0 + $1.sent - $1.acknowledged } }

  /// The next chunk to send, counted as sent; `nil` while `window` chunks wait for the Mac, or
  /// once all went.
  public mutating func next() -> Piece? {
    guard inFlight < window, let index = items.firstIndex(where: { $0.sent < $0.count }) else {
      return nil
    }
    let item = items[index]
    items[index].sent += 1
    return Piece(
      transferID: item.transferID, file: item.file, index: item.sent, count: item.count,
      chunkLength: chunkLength)
  }

  /// The Mac has `chunks` of a transfer; whether that transfer is one of these files.
  @discardableResult
  public mutating func received(_ transferID: String, chunks: Int) -> Bool {
    guard let index = items.firstIndex(where: { $0.transferID == transferID }) else {
      return false
    }
    let item = items[index]
    items[index].acknowledged = max(item.acknowledged, min(chunks, item.sent))
    return true
  }
}

/// The Mac's side: the files phones send ahead of their messages, written to disk as their chunks
/// come, under a folder of its own and by names it chose. A file is held until its message claims
/// it; dropped when its phone cancels it, leaves, or names it nowhere for `expiry`. Nothing a
/// phone says ever becomes a path: its transfer identifiers are keys, its names are sanitized.
public actor RemoteTransferInbox {
  private struct Key: Hashable {
    var peer: String
    var transferID: String
  }

  private struct Transfer {
    var name: String
    var length: Int
    var count: Int
    var received = 0
    var written = 0
    var folder: URL
    var file: URL
    var touched: Date
    var isWhole: Bool { received == count }
  }

  private let folder: URL
  private let maximumLength: Int
  private let chunkLength: Int
  private let expiry: TimeInterval
  private let now: @Sendable () -> Date
  private var transfers: [Key: Transfer] = [:]

  /// What `folder` holds is deleted: the leftovers of a run that ended mid-transfer.
  public init(
    folder: URL, maximumLength: Int = RemoteTransfer.maximumLength,
    chunkLength: Int = RemoteTransfer.chunkLength, expiry: TimeInterval = 600,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.folder = folder
    self.maximumLength = maximumLength
    self.chunkLength = chunkLength
    self.expiry = expiry
    self.now = now
    try? FileManager.default.removeItem(at: folder)
  }

  /// The transfers held, whole or not.
  public var heldCount: Int { transfers.count }

  /// Writes a chunk; what to answer the phone.
  public func receive(_ chunk: RemoteFileChunk, from peer: String) -> RemoteMessage {
    dropExpired()
    let key = Key(peer: peer, transferID: chunk.transferID)
    let refused = { (failure: RemoteFailure) -> RemoteMessage in
      self.discard(key)
      return .transferRefused(transferID: chunk.transferID, failure)
    }
    guard !chunk.transferID.isEmpty, chunk.transferID.utf8.count <= 128 else {
      return refused(.fileNotReceived)
    }
    if chunk.index == 0 {
      // A transfer started again is a new one: what came of the old one goes.
      discard(key)
      guard chunk.length >= 0, chunk.length <= maximumLength else { return refused(.fileTooLarge) }
      let held = transfers.filter { $0.key.peer == peer }.reduce(0) { $0 + $1.value.length }
      guard held + chunk.length <= maximumLength else { return refused(.fileTooLarge) }
      guard chunk.count == RemoteTransfer.chunkCount(length: chunk.length, chunkLength: chunkLength)
      else { return refused(.fileNotReceived) }
      let name = RemoteTransfer.safeName(chunk.name)
      let transferFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
      let file = transferFolder.appendingPathComponent(name)
      do {
        try FileManager.default.createDirectory(
          at: transferFolder, withIntermediateDirectories: true)
      } catch {
        return refused(.fileNotReceived)
      }
      guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
        try? FileManager.default.removeItem(at: transferFolder)
        return refused(.fileNotReceived)
      }
      transfers[key] = Transfer(
        name: name, length: chunk.length, count: chunk.count, folder: transferFolder, file: file,
        touched: now())
    }
    guard var transfer = transfers[key] else { return refused(.filesMissing) }
    let isLast = chunk.index == transfer.count - 1
    let expected = isLast ? transfer.length - transfer.written : chunkLength
    guard chunk.index == transfer.received, chunk.count == transfer.count,
      chunk.length == transfer.length, chunk.data.count == expected
    else { return refused(.fileNotReceived) }
    do {
      let handle = try FileHandle(forWritingTo: transfer.file)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: chunk.data)
    } catch {
      return refused(.fileNotReceived)
    }
    transfer.received += 1
    transfer.written += chunk.data.count
    transfer.touched = now()
    transfers[key] = transfer
    return .transferReceived(transferID: chunk.transferID, chunks: transfer.received)
  }

  /// The phone no longer sends it.
  public func cancel(_ transferID: String, from peer: String) {
    discard(Key(peer: peer, transferID: transferID))
  }

  /// Everything of a phone that left.
  public func drop(_ peer: String) {
    for key in transfers.keys where key.peer == peer { discard(key) }
  }

  /// The files a message names, moved into `destination` for the agent, in order; `nil` when one
  /// of them is not whole here — never sent, cancelled, or another phone's — and then none is
  /// kept: the message is not sent, the phone sends them again.
  public func claim(_ transferIDs: [String], from peer: String, into destination: URL) -> [URL]? {
    dropExpired()
    let keys = transferIDs.map { Key(peer: peer, transferID: $0) }
    guard !keys.isEmpty, Set(keys).count == keys.count,
      keys.allSatisfy({ transfers[$0]?.isWhole == true })
    else {
      for key in keys { discard(key) }
      return nil
    }
    do {
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    } catch {
      for key in keys { discard(key) }
      return nil
    }
    var urls: [URL] = []
    var taken: Set<String> = []
    for key in keys {
      guard let transfer = transfers[key] else { continue }
      let name = Self.unique(transfer.name, taken: &taken)
      let target = destination.appendingPathComponent(name)
      do {
        try FileManager.default.moveItem(at: transfer.file, to: target)
      } catch {
        for key in keys { discard(key) }
        try? FileManager.default.removeItem(at: destination)
        return nil
      }
      urls.append(target)
      discard(key)
    }
    return urls
  }

  /// Two files of one message with the same name both kept: « clip 2.mov ».
  private static func unique(_ name: String, taken: inout Set<String>) -> String {
    var candidate = name
    var number = 2
    while taken.contains(candidate.lowercased()) {
      let base = (name as NSString).deletingPathExtension
      let pathExtension = (name as NSString).pathExtension
      candidate = pathExtension.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(pathExtension)"
      number += 1
    }
    taken.insert(candidate.lowercased())
    return candidate
  }

  private func discard(_ key: Key) {
    guard let transfer = transfers.removeValue(forKey: key) else { return }
    try? FileManager.default.removeItem(at: transfer.folder)
  }

  /// Files no message claimed in time: the phone gave up without a word.
  private func dropExpired() {
    let limit = now().addingTimeInterval(-expiry)
    for (key, transfer) in transfers where transfer.touched < limit { discard(key) }
  }
}
