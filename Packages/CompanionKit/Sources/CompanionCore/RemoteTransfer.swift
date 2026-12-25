import Foundation

/// A message's files sent ahead of it, in chunks (#698): a video weighs far more than one frame
/// holds. The phone sends each file's chunks, the Mac writes them to disk as they come and says how
/// many it has; once every file is whole there, the message names them by their transfer.
public enum RemoteTransfer {
  /// A chunk's bytes: small enough for a slow link — a relay, a weak 4G — to acknowledge one well
  /// within the phone's patience, and in base64 at worst for JSON far within a frame.
  public static let chunkLength = 1_000_000
  /// The most the files one phone sends may weigh together on the Mac's disk until their messages
  /// claim them, all its conversations and connections counted: a few minutes of video.
  public static let maximumLength = 500_000_000
  /// The most every phone's files may weigh together on the Mac's disk.
  public static let maximumInboxLength = 1_000_000_000
  /// The transfers a phone may have open at once, whole or not.
  public static let maximumTransfers = 32
  /// What a transfer costs at least, an empty file included: a block of the disk.
  public static let blockLength = 4_096
  /// The free space a transfer must leave on the Mac's disk.
  public static let keptFreeSpace: Int64 = 2_000_000_000
  /// The chunks sent and not yet acknowledged: four keep the link busy while the Mac writes, and
  /// neither end holds more than that in memory.
  public static let window = 4
  /// Without an acknowledgement for this long, the Mac is no longer receiving.
  public static let stallLimit: TimeInterval = 60

  /// The chunks a file of `length` bytes is cut into: one, empty, for an empty file.
  public static func chunkCount(length: Int, chunkLength: Int = chunkLength) -> Int {
    max(1, (length + chunkLength - 1) / chunkLength)
  }

  /// A name the phone gave, made one name of the folder it is written in: never a path, a hidden
  /// file, `.` or `..`, a control or invisible formatting character — a right-to-left override
  /// would show `gpj.exe` as `exe.jpg` —, nor longer than a file system takes. Its extension is
  /// kept, the agent reads the file by it.
  public static func safeName(_ name: String, fallback: String = "file") -> String {
    let last = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init)
    let filtered = String(
      String.UnicodeScalarView(
        (last ?? "").unicodeScalars.filter {
          $0 != ":" && $0 != "\\" && $0.properties.generalCategory != .control
            && $0.properties.generalCategory != .format
        }))
    func tidy(_ text: String) -> String {
      var text = Substring(text)
      while let first = text.first, first == "." || first.isWhitespace { text.removeFirst() }
      return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var cleaned = tidy(filtered)
    guard !cleaned.isEmpty else { return fallback }
    if cleaned.utf8.count > 255 {
      cleaned = truncated(cleaned, suffix: "", to: 255)
      cleaned = tidy(cleaned)
    }
    return cleaned.isEmpty ? fallback : cleaned
  }

  /// `name` with `suffix` before its extension, its base cut for the whole to take `limit` bytes.
  static func truncated(_ name: String, suffix: String, to limit: Int) -> String {
    let pathExtension = (name as NSString).pathExtension
    let keepsExtension = !pathExtension.isEmpty && pathExtension.utf8.count <= 16
    let tail = suffix + (keepsExtension ? "." + pathExtension : "")
    var base = keepsExtension ? (name as NSString).deletingPathExtension : name
    while !base.isEmpty, base.utf8.count + tail.utf8.count > limit { base.removeLast() }
    return base + tail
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

/// One message's files on their way from the phone: the chunks to send, the Mac's answers, and
/// how it ends. The channel sends what `next` gives and feeds back what the Mac says.
public struct RemoteUploadRun: Sendable {
  public enum Failure: Equatable, Sendable {
    /// The Mac would not take a file.
    case refused(RemoteFailure)
    case connectionLost
    /// No acknowledgement for `RemoteTransfer.stallLimit`.
    case stalled
    /// A file of the phone could not be read: its name.
    case unreadable(String)
  }

  public enum Outcome: Equatable, Sendable {
    /// Every file whole on the Mac: the transfers the message names.
    case sent([String])
    case failed(Failure)
    case cancelled
  }

  public private(set) var upload: RemoteTransferUpload
  public private(set) var outcome: Outcome?
  private var lastProgress: Date
  private let stallLimit: TimeInterval

  public init(
    files: [RemoteOutgoingFile], now: Date = Date(),
    chunkLength: Int = RemoteTransfer.chunkLength, window: Int = RemoteTransfer.window,
    stallLimit: TimeInterval = RemoteTransfer.stallLimit,
    makeID: () -> String = { UUID().uuidString }
  ) {
    upload = RemoteTransferUpload(
      files: files, chunkLength: chunkLength, window: window, makeID: makeID)
    lastProgress = now
    self.stallLimit = stallLimit
    settle()
  }

  public var fractionReceived: Double { upload.fractionReceived }

  /// The transfers to cancel on the Mac once the run failed or was cancelled: those it may hold.
  public var transfersToCancel: [String] {
    switch outcome {
    case .failed, .cancelled: upload.startedTransferIDs
    case .sent, nil: []
    }
  }

  /// The next chunk to send; `nil` once over, or while the window is full.
  public mutating func next() -> RemoteTransferUpload.Piece? {
    outcome == nil ? upload.next() : nil
  }

  /// The Mac acknowledged chunks of a transfer; whether that transfer is this run's.
  @discardableResult
  public mutating func received(_ transferID: String, chunks: Int, at now: Date = Date()) -> Bool {
    guard outcome == nil, upload.holds(transferID) else { return false }
    let before = upload.fractionReceived
    upload.received(transferID, chunks: chunks)
    if upload.fractionReceived > before || upload.isComplete { lastProgress = now }
    settle()
    return true
  }

  /// The Mac refused a transfer; whether it is this run's.
  @discardableResult
  public mutating func refused(_ transferID: String, _ failure: RemoteFailure) -> Bool {
    guard upload.holds(transferID) else { return false }
    fail(.refused(failure))
    return true
  }

  public mutating func connectionLost() { fail(.connectionLost) }

  public mutating func unreadable(_ name: String) { fail(.unreadable(name)) }

  public mutating func cancel() {
    if outcome == nil { outcome = .cancelled }
  }

  /// Ends the run when the Mac has acknowledged nothing for too long; whether it did.
  @discardableResult
  public mutating func checkStall(at now: Date = Date()) -> Bool {
    guard outcome == nil, now.timeIntervalSince(lastProgress) >= stallLimit else { return false }
    fail(.stalled)
    return true
  }

  private mutating func fail(_ failure: Failure) {
    if outcome == nil { outcome = .failed(failure) }
  }

  private mutating func settle() {
    if outcome == nil, upload.isComplete { outcome = .sent(upload.transferIDs) }
  }
}

/// The Mac's side: the files phones send ahead of their messages, written to disk as their chunks
/// come, under a folder of its own and by names it chose. A file is held until its message claims
/// it; dropped when its phone cancels it, leaves, or says nothing for `expiry`. Nothing a phone
/// says ever becomes a path: its transfer identifiers are keys, its names are sanitized.
///
/// What it holds is bounded per phone — by its endpoint, across its connections — in bytes and in
/// transfers, in all, and by the disk's free space.
public actor RemoteTransferInbox {
  public struct Limits: Sendable {
    public var perPhone = RemoteTransfer.maximumLength
    public var total = RemoteTransfer.maximumInboxLength
    public var transfersPerPhone = RemoteTransfer.maximumTransfers
    public var block = RemoteTransfer.blockLength
    public var keptFreeSpace = RemoteTransfer.keptFreeSpace
    public var chunkLength = RemoteTransfer.chunkLength
    public var expiry: TimeInterval = 600

    public init() {}
  }

  /// What `claim` gives.
  public enum Claim: Equatable, Sendable {
    case files([URL])
    /// One of the transfers is not whole here, or is another phone's.
    case missing
    /// They were, but could not be moved for the agent.
    case notStored
  }

  private struct Key: Hashable {
    var peer: String
    var transferID: String
  }

  private struct Transfer {
    var owner: String
    var name: String
    var length: Int
    var count: Int
    var received = 0
    var written = 0
    var folder: URL
    var file: URL
    var isWhole: Bool { received == count }
  }

  private let folder: URL
  private let limits: Limits
  private let freeSpace: @Sendable (URL) -> Int64?
  private let now: @Sendable () -> Date
  private var transfers: [Key: Transfer] = [:]
  /// The endpoint each connection is, which budgets are kept by.
  private var owners: [String: String] = [:]
  /// When each connection last said anything of its transfers.
  private var activity: [String: Date] = [:]

  /// What `folder` holds is deleted: the leftovers of a run that ended mid-transfer.
  public init(
    folder: URL, limits: Limits = Limits(),
    freeSpace: @escaping @Sendable (URL) -> Int64? = RemoteTransferInbox.availableCapacity,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.folder = folder
    self.limits = limits
    self.freeSpace = freeSpace
    self.now = now
    try? FileManager.default.removeItem(at: folder)
  }

  /// The space left on the volume of `url`, or of its nearest existing folder.
  public static func availableCapacity(at url: URL) -> Int64? {
    var url = url
    while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
      url = url.deletingLastPathComponent()
    }
    return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
      .volumeAvailableCapacityForImportantUsage
  }

  /// The transfers held, whole or not.
  public var heldCount: Int { transfers.count }

  /// The endpoint a connection is: its phone's budget is the same on every connection.
  public func identify(_ peer: String, as owner: String) {
    owners[peer] = owner
  }

  private func owner(of peer: String) -> String { owners[peer] ?? peer }

  /// What a transfer weighs against the limits: its blocks, one at least.
  private func cost(_ length: Int) -> Int {
    max(1, (length + limits.block - 1) / limits.block) * limits.block
  }

  /// Writes a chunk; what to answer the phone.
  public func receive(_ chunk: RemoteFileChunk, from peer: String) -> RemoteMessage {
    dropExpired()
    activity[peer] = now()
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
      if let failure = admission(of: chunk, from: peer) { return refused(failure) }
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
        owner: owner(of: peer), name: name, length: chunk.length, count: chunk.count,
        folder: transferFolder, file: file)
    }
    guard var transfer = transfers[key] else { return refused(.filesMissing) }
    let isLast = chunk.index == transfer.count - 1
    let expected = isLast ? transfer.length - transfer.written : limits.chunkLength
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
    transfers[key] = transfer
    return .transferReceived(transferID: chunk.transferID, chunks: transfer.received)
  }

  /// Why a new transfer can't be taken, if it can't.
  private func admission(of chunk: RemoteFileChunk, from peer: String) -> RemoteFailure? {
    guard chunk.length >= 0, chunk.length <= limits.perPhone else { return .fileTooLarge }
    guard
      chunk.count
        == RemoteTransfer.chunkCount(length: chunk.length, chunkLength: limits.chunkLength)
    else { return .fileNotReceived }
    let owner = owner(of: peer)
    let own = transfers.values.filter { $0.owner == owner }
    guard own.count < limits.transfersPerPhone else { return .tooManyFiles }
    let cost = cost(chunk.length)
    guard own.reduce(cost, { $0 + self.cost($1.length) }) <= limits.perPhone else {
      return .fileTooLarge
    }
    guard transfers.values.reduce(cost, { $0 + self.cost($1.length) }) <= limits.total else {
      return .macCannotStore
    }
    if let free = freeSpace(folder) {
      let pending = transfers.values.reduce(Int64(chunk.length)) {
        $0 + Int64($1.length - $1.written)
      }
      guard free - pending >= limits.keptFreeSpace else { return .macCannotStore }
    }
    return nil
  }

  /// The phone no longer sends it.
  public func cancel(_ transferID: String, from peer: String) {
    activity[peer] = now()
    discard(Key(peer: peer, transferID: transferID))
  }

  /// Everything of a connection that closed.
  public func drop(_ peer: String) {
    for key in transfers.keys where key.peer == peer { discard(key) }
    owners[peer] = nil
    activity[peer] = nil
  }

  /// Everything: the link to the phones is gone.
  public func dropAll() {
    for key in transfers.keys { discard(key) }
    owners = [:]
    activity = [:]
  }

  /// Deletes what no phone has spoken of for `expiry`.
  public func sweep() {
    dropExpired()
  }

  /// The files a message names, moved into `destination` for the agent, in order. Nothing is
  /// kept unless all are: when one of them is not whole here — never sent, cancelled, or another
  /// phone's — or can't be moved, the message is not sent and the phone sends them again.
  public func claim(_ transferIDs: [String], from peer: String, into destination: URL) -> Claim {
    dropExpired()
    activity[peer] = now()
    let keys = transferIDs.map { Key(peer: peer, transferID: $0) }
    guard !keys.isEmpty, Set(keys).count == keys.count,
      keys.allSatisfy({ transfers[$0]?.isWhole == true })
    else {
      for key in keys { discard(key) }
      return .missing
    }
    var urls: [URL] = []
    var taken: Set<String> = []
    do {
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      for key in keys {
        guard let transfer = transfers[key] else { throw CocoaError(.fileNoSuchFile) }
        urls.append(
          try Self.move(transfer.file, named: transfer.name, into: destination, taken: &taken))
      }
    } catch {
      for key in keys { discard(key) }
      try? FileManager.default.removeItem(at: destination)
      return .notStored
    }
    for key in keys { discard(key) }
    return .files(urls)
  }

  /// Moves a file under its name, or « clip 2.mov » when two files of one message share it, the
  /// base cut for the name to stay within 255 bytes; the next number when one is taken anyway.
  static func move(
    _ file: URL, named name: String, into destination: URL, taken: inout Set<String>
  ) throws -> URL {
    var number = 1
    while true {
      let candidate =
        number == 1 ? name : RemoteTransfer.truncated(name, suffix: " \(number)", to: 255)
      number += 1
      guard !taken.contains(candidate.lowercased()) else { continue }
      let target = destination.appendingPathComponent(candidate)
      do {
        try FileManager.default.moveItem(at: file, to: target)
        taken.insert(candidate.lowercased())
        return target
      } catch CocoaError.fileWriteFileExists where number < 100 {
        continue
      }
    }
  }

  private func discard(_ key: Key) {
    guard let transfer = transfers.removeValue(forKey: key) else { return }
    try? FileManager.default.removeItem(at: transfer.folder)
  }

  /// Transfers of connections silent for `expiry`: any word of a connection keeps all its
  /// transfers, so a file finished early waits for the next ones.
  private func dropExpired() {
    let limit = now().addingTimeInterval(-limits.expiry)
    for (peer, last) in activity where last < limit {
      for key in transfers.keys where key.peer == peer { discard(key) }
      activity[peer] = nil
    }
  }
}
