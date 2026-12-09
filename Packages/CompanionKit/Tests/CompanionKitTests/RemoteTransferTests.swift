import CompanionCore
import Foundation
import Testing

@testable import CompanionWire

/// A message's files sent ahead of it, in chunks (#698): the phone's side and the Mac's, on a
/// temporary folder, without a channel between them.
@Suite("Files sent ahead of their message")
struct RemoteTransferTests {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "RemoteTransferTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  private var incoming: URL { root.appendingPathComponent("Incoming", isDirectory: true) }

  private func contents(of folder: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
  }

  /// An inbox of 4-byte chunks and 1-byte blocks, whose disk never fills unless told.
  private func inbox(
    freeSpace: Int64? = nil, clock: Clock = Clock(),
    _ configure: (inout RemoteTransferInbox.Limits) -> Void = { _ in }
  ) -> RemoteTransferInbox {
    var limits = RemoteTransferInbox.Limits()
    limits.chunkLength = 4
    limits.block = 1
    configure(&limits)
    return RemoteTransferInbox(
      folder: incoming, limits: limits, freeSpace: { _ in freeSpace }, now: { clock.now })
  }

  private func first(_ id: String, length: Int) -> RemoteFileChunk {
    RemoteFileChunk(
      transferID: id, name: "f", length: length, index: 0,
      count: RemoteTransfer.chunkCount(length: length, chunkLength: 4),
      data: Data(count: min(4, length)))
  }

  /// Sends `upload`'s chunks to `inbox` as the channel would: `window` at most on their way, each
  /// acknowledgement letting the next go. What the Mac answered, in order.
  @discardableResult
  private func deliver(
    _ upload: inout RemoteTransferUpload, to inbox: RemoteTransferInbox, from peer: String,
    stopAfter limit: Int = .max
  ) async throws -> [RemoteMessage] {
    var answers: [RemoteMessage] = []
    var inFlight: [RemoteFileChunk] = []
    while answers.count < limit {
      while let piece = upload.next() { inFlight.append(try piece.load()) }
      guard !inFlight.isEmpty else { break }
      let answer = await inbox.receive(inFlight.removeFirst(), from: peer)
      answers.append(answer)
      if case .transferReceived(let id, let chunks) = answer {
        upload.received(id, chunks: chunks)
      }
    }
    return answers
  }

  @Test("A file is cut in chunks, never more than the window on their way, and written back whole")
  func roundTrip() async throws {
    // 10 bytes in chunks of 4: three of them, the last short.
    let source = root.appendingPathComponent("clip.mov")
    let bytes = Data((0..<10).map { UInt8($0) })
    try bytes.write(to: source)
    let video = RemoteOutgoingFile(name: "clip.mov", file: source, length: bytes.count)
    let photo = RemoteOutgoingFile(name: "photo.jpg", data: Data([0xFF, 0xD8]))
    var upload = RemoteTransferUpload(files: [video, photo], chunkLength: 4, window: 2)
    #expect(upload.transferIDs.count == 2)
    #expect(!upload.isComplete)

    let pieces = [upload.next(), upload.next()]
    let first = try #require(pieces[0]).load()
    let second = try #require(pieces[1]).load()
    // The window is full until the Mac answers.
    let blocked = upload.next()
    #expect(blocked == nil)
    #expect(first.data == Data([0, 1, 2, 3]))
    #expect(second.data == Data([4, 5, 6, 7]))
    #expect(first.count == 3)
    upload.received(first.transferID, chunks: 1)
    let next = upload.next()
    let third = try #require(next).load()
    #expect(third.data == Data([8, 9]))

    let inbox = inbox()
    var replay = RemoteTransferUpload(files: [video, photo], chunkLength: 4, window: 2)
    let answers = try await deliver(&replay, to: inbox, from: "phone")
    #expect(answers.count == 4)
    #expect(replay.isComplete)
    #expect(replay.fractionReceived == 1)
    #expect(await inbox.heldCount == 2)

    let destination = root.appendingPathComponent("Message", isDirectory: true)
    let claim = await inbox.claim(replay.transferIDs, from: "phone", into: destination)
    guard case .files(let urls) = claim else {
      Issue.record("not claimed: \(claim)")
      return
    }
    #expect(urls.map(\.lastPathComponent) == ["clip.mov", "photo.jpg"])
    #expect(try Data(contentsOf: urls[0]) == bytes)
    #expect(try Data(contentsOf: urls[1]) == Data([0xFF, 0xD8]))
    // Claimed, they are the message's: nothing is left in the inbox.
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("The share received follows the Mac's acknowledgements, not what was sent")
  func progress() throws {
    let file = RemoteOutgoingFile(name: "a.bin", data: Data(count: 10))
    var upload = RemoteTransferUpload(
      files: [file], chunkLength: 4, window: 3, makeID: { "T" })
    _ = upload.next()
    _ = upload.next()
    #expect(upload.fractionReceived == 0)
    upload.received("T", chunks: 1)
    #expect(upload.fractionReceived == 0.4)
    // An acknowledgement of chunks never sent counts for nothing more.
    upload.received("T", chunks: 3)
    #expect(upload.fractionReceived == 0.8)
    let known = upload.received("other", chunks: 1)
    #expect(!known)
  }

  @Test("A lost connection mid-transfer deletes what the Mac had of it")
  func lostConnection() async throws {
    let inbox = inbox()
    var upload = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "big.mov", data: Data(count: 12))], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "phone", stopAfter: 1)
    #expect(await inbox.heldCount == 1)
    #expect(!contents(of: incoming).isEmpty)

    await inbox.drop("phone")
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
    // A message naming it afterwards is refused.
    let claim = await inbox.claim(
      upload.transferIDs, from: "phone", into: root.appendingPathComponent("M"))
    #expect(claim == .missing)
  }

  @Test("The link to the phones lost, every transfer goes")
  func linkLost() async throws {
    let inbox = inbox()
    _ = await inbox.receive(first("A", length: 8), from: "p")
    _ = await inbox.receive(first("B", length: 8), from: "q")
    #expect(await inbox.heldCount == 2)
    await inbox.dropAll()
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("A message naming a file the Mac does not hold whole is refused, and keeps nothing")
  func unknownTransfer() async throws {
    let inbox = inbox()
    var whole = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "a.txt", data: Data("abc".utf8))], chunkLength: 4)
    try await deliver(&whole, to: inbox, from: "phone")
    var half = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "b.txt", data: Data(count: 8))], chunkLength: 4)
    try await deliver(&half, to: inbox, from: "phone", stopAfter: 1)
    let destination = root.appendingPathComponent("Message", isDirectory: true)

    // Unknown.
    #expect(
      await inbox.claim(whole.transferIDs + ["nope"], from: "phone", into: destination)
        == .missing)
    // Refused whole: the file that was there is gone too, the phone sends it again.
    #expect(await inbox.heldCount == 1)
    // Half received.
    #expect(await inbox.claim(half.transferIDs, from: "phone", into: destination) == .missing)
    #expect(await inbox.heldCount == 0)
    #expect(!FileManager.default.fileExists(atPath: destination.path))

    // Another connection's file is not this one's.
    var other = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "c.txt", data: Data("c".utf8))], chunkLength: 4)
    try await deliver(&other, to: inbox, from: "phone-2")
    #expect(await inbox.claim(other.transferIDs, from: "phone", into: destination) == .missing)
  }

  @Test("A claim whose move fails partway keeps none of the files, and says so")
  func moveFails() async throws {
    let inbox = inbox()
    var upload = RemoteTransferUpload(
      files: [
        RemoteOutgoingFile(name: "a.txt", data: Data("a".utf8)),
        RemoteOutgoingFile(name: "b.txt", data: Data("b".utf8)),
      ], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "p")
    // The second file vanished from the disk after it was received whole.
    let second = try #require(
      FileManager.default.subpaths(atPath: incoming.path)?.first { $0.hasSuffix("b.txt") })
    try FileManager.default.removeItem(at: incoming.appendingPathComponent(second))
    let destination = root.appendingPathComponent("Message", isDirectory: true)
    #expect(await inbox.claim(upload.transferIDs, from: "p", into: destination) == .notStored)
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("Chunks out of order, too long, or for no transfer are refused and leave nothing")
  func malformedChunks() async throws {
    let inbox = inbox()
    let start = RemoteFileChunk(
      transferID: "T", name: "a.bin", length: 8, index: 0, count: 2, data: Data(count: 4))
    #expect(await inbox.receive(start, from: "p") == .transferReceived(transferID: "T", chunks: 1))
    var skipped = start
    skipped.index = 2
    #expect(
      await inbox.receive(skipped, from: "p") == .transferRefused(transferID: "T", .fileNotReceived)
    )
    #expect(await inbox.heldCount == 0)

    var orphan = start
    orphan.index = 1
    #expect(
      await inbox.receive(orphan, from: "p") == .transferRefused(transferID: "T", .filesMissing))

    var lying = start
    lying.count = 5
    #expect(
      await inbox.receive(lying, from: "p") == .transferRefused(transferID: "T", .fileNotReceived))

    var longer = start
    longer.data = Data(count: 5)
    #expect(
      await inbox.receive(longer, from: "p") == .transferRefused(transferID: "T", .fileNotReceived)
    )
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("A phone's files are held up to its limit, across its connections")
  func phoneLimit() async throws {
    let inbox = inbox { $0.perPhone = 10 }
    await inbox.identify("p-1", as: "endpoint")
    await inbox.identify("p-2", as: "endpoint")
    #expect(
      await inbox.receive(first("A", length: 11), from: "p-1")
        == .transferRefused(transferID: "A", .fileTooLarge))
    #expect(
      await inbox.receive(first("B", length: 8), from: "p-1")
        == .transferReceived(transferID: "B", chunks: 1))
    // A second connection of the same phone shares its budget.
    #expect(
      await inbox.receive(first("C", length: 3), from: "p-2")
        == .transferRefused(transferID: "C", .fileTooLarge))
    // Another phone has its own.
    #expect(
      await inbox.receive(first("C", length: 3), from: "q")
        == .transferReceived(transferID: "C", chunks: 1))
    #expect(RemoteTransfer.maximumLength == 500_000_000)
  }

  @Test("Many tiny transfers are bounded: each costs a block, and a phone opens so many at most")
  func tinyTransfers() async throws {
    let blocks = inbox {
      $0.block = 4
      $0.perPhone = 8
    }
    #expect(
      await blocks.receive(first("A", length: 0), from: "p")
        == .transferReceived(transferID: "A", chunks: 1))
    #expect(
      await blocks.receive(first("B", length: 1), from: "p")
        == .transferReceived(transferID: "B", chunks: 1))
    // Two blocks taken by an empty file and a byte: no room for a third.
    #expect(
      await blocks.receive(first("C", length: 0), from: "p")
        == .transferRefused(transferID: "C", .fileTooLarge))

    let counted = inbox { $0.transfersPerPhone = 3 }
    for id in ["1", "2", "3"] {
      #expect(
        await counted.receive(first(id, length: 0), from: "p")
          == .transferReceived(transferID: id, chunks: 1))
    }
    #expect(
      await counted.receive(first("4", length: 0), from: "p")
        == .transferRefused(transferID: "4", .tooManyFiles))
    #expect(RemoteTransfer.maximumTransfers == 32)
  }

  @Test("Every phone's files together are bounded, and the Mac's disk is never filled")
  func macLimits() async throws {
    let total = inbox { $0.total = 10 }
    #expect(
      await total.receive(first("A", length: 8), from: "p")
        == .transferReceived(transferID: "A", chunks: 1))
    #expect(
      await total.receive(first("B", length: 3), from: "q")
        == .transferRefused(transferID: "B", .macCannotStore))

    // 2 GB and 5 bytes free: what still has to be written must leave 2 GB.
    let disk = inbox(freeSpace: RemoteTransfer.keptFreeSpace + 5)
    #expect(
      await disk.receive(first("A", length: 6), from: "p")
        == .transferRefused(transferID: "A", .macCannotStore))
    #expect(
      await disk.receive(first("B", length: 5), from: "p")
        == .transferReceived(transferID: "B", chunks: 1))
  }

  @Test("A file finished early is kept while the next one comes; a silent phone's are deleted")
  func expiry() async throws {
    let leftover = incoming.appendingPathComponent("old", isDirectory: true)
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
    let clock = Clock()
    let inbox = inbox(clock: clock) { $0.expiry = 60 }
    #expect(!FileManager.default.fileExists(atPath: leftover.path))

    var upload = RemoteTransferUpload(
      files: [
        RemoteOutgoingFile(name: "a", data: Data("a".utf8)),
        RemoteOutgoingFile(name: "b", data: Data(count: 8)),
      ], chunkLength: 4, window: 1)
    // The first file whole, the second's first chunk.
    try await deliver(&upload, to: inbox, from: "p", stopAfter: 2)
    clock.now += 50
    try await deliver(&upload, to: inbox, from: "p")
    // 100 s after the first file was whole, 50 after the phone last spoke.
    clock.now += 50
    await inbox.sweep()
    #expect(await inbox.heldCount == 2)
    let destination = root.appendingPathComponent("M", isDirectory: true)
    #expect(await inbox.claim(upload.transferIDs, from: "p", into: destination) != .missing)

    var silent = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "c", data: Data("c".utf8))], chunkLength: 4)
    try await deliver(&silent, to: inbox, from: "p")
    clock.now += 61
    await inbox.sweep()
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("A cancelled transfer is deleted")
  func cancelled() async throws {
    let inbox = inbox()
    var upload = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "a", data: Data(count: 8))], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "p", stopAfter: 1)
    await inbox.cancel(upload.transferIDs[0], from: "p")
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("A phone's name is one name of the Mac's folder, its extension kept")
  func safeNames() {
    #expect(RemoteTransfer.safeName("clip.MOV") == "clip.MOV")
    #expect(RemoteTransfer.safeName("../../.ssh/authorized_keys") == "authorized_keys")
    #expect(RemoteTransfer.safeName("..") == "file")
    #expect(RemoteTransfer.safeName(".") == "file")
    #expect(RemoteTransfer.safeName("dir/") == "file")
    #expect(RemoteTransfer.safeName(".hidden") == "hidden")
    #expect(RemoteTransfer.safeName("a\u{0}b:c\\d\n.txt") == "abcd.txt")
    // A right-to-left override and a zero-width space would disguise the extension.
    #expect(RemoteTransfer.safeName("photo\u{202E}gpj.exe") == "photogpj.exe")
    #expect(RemoteTransfer.safeName("\u{200B}.env") == "env")
    #expect(RemoteTransfer.safeName("\u{200B}\u{FEFF}") == "file")
    let long = RemoteTransfer.safeName(String(repeating: "é", count: 300) + ".mp4")
    #expect(long.utf8.count <= 255)
    #expect(long.hasSuffix(".mp4"))
    // Cut, a name of dots and spaces is still no hidden file.
    let dots = RemoteTransfer.safeName(String(repeating: ". ", count: 200))
    #expect(dots == "file")
  }

  @Test("Two files of one message with the same name are both kept, even at the longest name")
  func sameNames() async throws {
    let inbox = inbox()
    let longest = String(repeating: "x", count: 251) + ".mov"
    var upload = RemoteTransferUpload(
      files: [
        RemoteOutgoingFile(name: "clip.mov", data: Data("1".utf8)),
        RemoteOutgoingFile(name: "clip.mov", data: Data("2".utf8)),
        RemoteOutgoingFile(name: longest, data: Data("3".utf8)),
        RemoteOutgoingFile(name: longest, data: Data("4".utf8)),
      ], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "p")
    let claim = await inbox.claim(
      upload.transferIDs, from: "p", into: root.appendingPathComponent("M"))
    guard case .files(let urls) = claim else {
      Issue.record("not claimed: \(claim)")
      return
    }
    let names = urls.map(\.lastPathComponent)
    #expect(names[0...1] == ["clip.mov", "clip 2.mov"])
    #expect(names[2] == longest)
    #expect(names[3].hasSuffix(" 2.mov"))
    #expect(names[3].utf8.count <= 255)
  }

  @Test("A Mac before protocol 7 takes 12 MB inline; a recent one, or one not known yet, 500 MB")
  func olderMac() throws {
    #expect(!CompanionRemote.takesFileTransfers(6))
    #expect(!CompanionRemote.takesFileTransfers(nil))
    #expect(CompanionRemote.takesFileTransfers(CompanionRemote.protocolVersion))
    #expect(RemoteOutgoingFile.maximumTotalLength(forMac: 6) == RemoteFile.maximumTotalLength)
    #expect(RemoteOutgoingFile.maximumTotalLength(forMac: 7) == RemoteTransfer.maximumLength)
    #expect(RemoteOutgoingFile.maximumTotalLength(forMac: nil) == RemoteTransfer.maximumLength)
    let video = RemoteOutgoingFile(
      name: "v.mov", file: root.appendingPathComponent("v.mov"), length: 20_000_000)
    #expect(!RemoteOutgoingFile.fits(0, joining: [video], forMac: 6))
    #expect(RemoteOutgoingFile.fits(0, joining: [video], forMac: 7))

    // Inline, a file on disk is read whole, as a Mac of protocol 6 reads `sendFiles`.
    let source = root.appendingPathComponent("note.txt")
    try Data("hello".utf8).write(to: source)
    let file = RemoteOutgoingFile(name: "note.txt", file: source, length: 5)
    #expect(try file.inline() == RemoteFile(name: "note.txt", data: Data("hello".utf8)))
  }

  @Test("A full chunk, the worst for JSON, fits a frame and then the link")
  func chunkFitsTheLink() {
    let chunk = RemoteFileChunk(
      transferID: UUID().uuidString, name: String(repeating: "\"", count: 255),
      length: RemoteTransfer.maximumLength, index: 0,
      count: RemoteTransfer.chunkCount(length: RemoteTransfer.maximumLength),
      data: Data(repeating: 0xFF, count: RemoteTransfer.chunkLength))
    let message = RemoteMessage.fileChunk(chunk)
    #expect(RemoteFrame.encode(message).count - 4 <= RemoteFrame.maximumLength)
    let wrapped = CompanionLinkFrame.encode(.remoteReceived(peer: "abcdefghij-12345", message))
    #expect(
      wrapped.count - CompanionLinkWire.headerLength <= CompanionLinkWire.maximumPayloadLength)
  }
}

/// The phone's run of one message's files: how it ends.
@Suite("A message's files on their way")
struct RemoteUploadRunTests {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func run(_ lengths: [Int] = [8]) -> RemoteUploadRun {
    var number = 0
    return RemoteUploadRun(
      files: lengths.map { RemoteOutgoingFile(name: "f", data: Data(count: $0)) }, now: start,
      chunkLength: 4, window: 4, stallLimit: 60,
      makeID: {
        number += 1
        return "T\(number)"
      })
  }

  @Test("Acknowledged whole, it gives the transfers to name")
  func sent() {
    var run = run([8, 2])
    let pieces = [run.next(), run.next(), run.next(), run.next()]
    #expect(pieces.map { $0?.index } == [0, 1, 0, nil])
    #expect(pieces[2]?.transferID == "T2")
    run.received("T1", chunks: 2)
    #expect(run.outcome == nil)
    let unknown = run.received("other", chunks: 1)
    #expect(!unknown)
    run.received("T2", chunks: 1)
    #expect(run.outcome == .sent(["T1", "T2"]))
    #expect(run.transfersToCancel.isEmpty)
    let after = run.next()
    #expect(after == nil)
  }

  @Test("Cancelled, it sends nothing more and cancels what the Mac may hold")
  func cancelled() {
    var run = run()
    _ = run.next()
    run.cancel()
    #expect(run.outcome == .cancelled)
    let after = run.next()
    #expect(after == nil)
    #expect(run.transfersToCancel == ["T1"])
    // An acknowledgement arriving late changes nothing.
    run.received("T1", chunks: 2)
    #expect(run.outcome == .cancelled)
  }

  @Test("Without an acknowledgement for a minute it fails; each one starts the minute again")
  func stalled() {
    var run = run([12])
    _ = run.next()
    let early = run.checkStall(at: start.addingTimeInterval(59))
    #expect(!early)
    run.received("T1", chunks: 1, at: start.addingTimeInterval(59))
    // A slow link: 100 s in all, but never a minute without news.
    let slow = run.checkStall(at: start.addingTimeInterval(100))
    #expect(!slow)
    // The same acknowledgement again is no progress.
    run.received("T1", chunks: 1, at: start.addingTimeInterval(110))
    let stalled = run.checkStall(at: start.addingTimeInterval(119))
    #expect(stalled)
    #expect(run.outcome == .failed(.stalled))
    #expect(run.transfersToCancel == ["T1"])
  }

  @Test("A refusal of the Mac, a lost connection or an unreadable file ends it")
  func failures() {
    var refused = run()
    _ = refused.next()
    let other = refused.refused("other", .fileTooLarge)
    let own = refused.refused("T1", .macCannotStore)
    #expect(!other)
    #expect(own)
    #expect(refused.outcome == .failed(.refused(.macCannotStore)))

    var lost = run()
    _ = lost.next()
    lost.connectionLost()
    #expect(lost.outcome == .failed(.connectionLost))
    // The first ending stays.
    lost.cancel()
    #expect(lost.outcome == .failed(.connectionLost))

    var unreadable = run()
    unreadable.unreadable("clip.mov")
    #expect(unreadable.outcome == .failed(.unreadable("clip.mov")))
    #expect(unreadable.transfersToCancel.isEmpty)
  }
}

/// A time the test moves on.
private final class Clock: @unchecked Sendable {
  private let lock = NSLock()
  private var value = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }
}
