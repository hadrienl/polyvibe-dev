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

    let inbox = RemoteTransferInbox(folder: incoming, chunkLength: 4)
    var replay = RemoteTransferUpload(files: [video, photo], chunkLength: 4, window: 2)
    let answers = try await deliver(&replay, to: inbox, from: "phone")
    #expect(answers.count == 4)
    #expect(replay.isComplete)
    #expect(replay.fractionReceived == 1)
    #expect(await inbox.heldCount == 2)

    let destination = root.appendingPathComponent("Message", isDirectory: true)
    let urls = try #require(
      await inbox.claim(replay.transferIDs, from: "phone", into: destination))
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
    let inbox = RemoteTransferInbox(folder: incoming, chunkLength: 4)
    var upload = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "big.mov", data: Data(count: 12))], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "phone", stopAfter: 1)
    #expect(await inbox.heldCount == 1)
    #expect(!contents(of: incoming).isEmpty)

    await inbox.drop("phone")
    #expect(await inbox.heldCount == 0)
    #expect(contents(of: incoming).isEmpty)
    // A message naming it afterwards is refused.
    let claimed = await inbox.claim(
      upload.transferIDs, from: "phone", into: root.appendingPathComponent("M"))
    #expect(claimed == nil)
  }

  @Test("A message naming a file the Mac does not hold whole is refused, and keeps nothing")
  func unknownTransfer() async throws {
    let inbox = RemoteTransferInbox(folder: incoming, chunkLength: 4)
    var whole = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "a.txt", data: Data("abc".utf8))], chunkLength: 4)
    try await deliver(&whole, to: inbox, from: "phone")
    var half = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "b.txt", data: Data(count: 8))], chunkLength: 4)
    try await deliver(&half, to: inbox, from: "phone", stopAfter: 1)
    let destination = root.appendingPathComponent("Message", isDirectory: true)

    // Unknown.
    #expect(
      await inbox.claim(whole.transferIDs + ["nope"], from: "phone", into: destination) == nil)
    // Refused whole: the file that was there is gone too, the phone sends it again.
    #expect(await inbox.heldCount == 1)
    // Half received.
    #expect(await inbox.claim(half.transferIDs, from: "phone", into: destination) == nil)
    #expect(await inbox.heldCount == 0)
    #expect(!FileManager.default.fileExists(atPath: destination.path))

    // Another phone's file is not this one's.
    var other = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "c.txt", data: Data("c".utf8))], chunkLength: 4)
    try await deliver(&other, to: inbox, from: "phone-2")
    #expect(await inbox.claim(other.transferIDs, from: "phone", into: destination) == nil)
  }

  @Test("Chunks out of order, too long, or for no transfer are refused and leave nothing")
  func malformedChunks() async throws {
    let inbox = RemoteTransferInbox(folder: incoming, chunkLength: 4)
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

  @Test("A phone's files are held up to the limit, together")
  func sizeLimit() async throws {
    let inbox = RemoteTransferInbox(folder: incoming, maximumLength: 10, chunkLength: 4)
    func first(_ id: String, length: Int) -> RemoteFileChunk {
      RemoteFileChunk(
        transferID: id, name: "f", length: length, index: 0,
        count: RemoteTransfer.chunkCount(length: length, chunkLength: 4),
        data: Data(count: min(4, length)))
    }
    #expect(
      await inbox.receive(first("A", length: 11), from: "p")
        == .transferRefused(transferID: "A", .fileTooLarge))
    #expect(
      await inbox.receive(first("B", length: 8), from: "p")
        == .transferReceived(transferID: "B", chunks: 1))
    #expect(
      await inbox.receive(first("C", length: 3), from: "p")
        == .transferRefused(transferID: "C", .fileTooLarge))
    // Another phone has its own allowance.
    #expect(
      await inbox.receive(first("C", length: 3), from: "q")
        == .transferReceived(transferID: "C", chunks: 1))
    #expect(RemoteTransfer.maximumLength == 500_000_000)
  }

  @Test("A transfer nobody names in time is deleted, as are a previous run's leftovers")
  func expiry() async throws {
    let leftover = incoming.appendingPathComponent("old", isDirectory: true)
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
    let clock = Clock()
    let inbox = RemoteTransferInbox(
      folder: incoming, chunkLength: 4, expiry: 60, now: { clock.now })
    #expect(!FileManager.default.fileExists(atPath: leftover.path))

    var upload = RemoteTransferUpload(
      files: [RemoteOutgoingFile(name: "a", data: Data("a".utf8))], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "p")
    clock.now += 61
    await inbox.cancel("unrelated", from: "p")
    #expect(await inbox.claim(upload.transferIDs, from: "p", into: root) == nil)
    #expect(contents(of: incoming).isEmpty)
  }

  @Test("A cancelled transfer is deleted")
  func cancelled() async throws {
    let inbox = RemoteTransferInbox(folder: incoming, chunkLength: 4)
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
    let long = RemoteTransfer.safeName(String(repeating: "é", count: 300) + ".mp4")
    #expect(long.utf8.count <= 255)
    #expect(long.hasSuffix(".mp4"))
  }

  @Test("Two files of one message with the same name are both kept")
  func sameNames() async throws {
    let inbox = RemoteTransferInbox(folder: incoming, chunkLength: 4)
    var upload = RemoteTransferUpload(
      files: [
        RemoteOutgoingFile(name: "clip.mov", data: Data("1".utf8)),
        RemoteOutgoingFile(name: "clip.mov", data: Data("2".utf8)),
      ], chunkLength: 4)
    try await deliver(&upload, to: inbox, from: "p")
    let urls = try #require(
      await inbox.claim(upload.transferIDs, from: "p", into: root.appendingPathComponent("M")))
    #expect(urls.map(\.lastPathComponent) == ["clip.mov", "clip 2.mov"])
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

/// A time the test moves on.
private final class Clock: @unchecked Sendable {
  private let lock = NSLock()
  private var value = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }
}
