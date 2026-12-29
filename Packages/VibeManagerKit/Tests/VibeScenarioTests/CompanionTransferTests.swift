import CompanionCore
import Foundation
import Testing
import VibePersistence
import VibeUI

@testable import VibeComposition

/// A message's files sent ahead of it (#698), as the Mac's end of the channel takes them: written,
/// acknowledged, deleted when the phone leaves, and a message naming what the Mac does not hold
/// refused in words.
@Suite("The phone's files sent ahead")
@MainActor
struct CompanionTransferTests {
  /// What the phone was sent, from whichever actor sent it.
  private final class Phone: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [RemoteMessage] = []
    var received: [RemoteMessage] { lock.withLock { messages } }
    func receive(_ message: RemoteMessage) { lock.withLock { messages.append(message) } }
  }

  private let root: URL
  private let phone = Phone()
  private let server: CompanionRemoteServer

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "CompanionTransferTests-\(UUID().uuidString)", isDirectory: true)
    let phone = phone
    server = CompanionRemoteServer(
      appModel: AppModel(repository: InMemorySessionRepository()), macName: "Mac",
      attachmentsFolder: root.appendingPathComponent("Attachments", isDirectory: true),
      incomingFolder: root.appendingPathComponent("Incoming", isDirectory: true),
      send: { _, message in phone.receive(message) })
    server.receive(
      .hello(protocolVersion: CompanionRemote.protocolVersion, deviceName: "iPhone"), from: "p")
  }

  private func files(in folder: String) -> [String] {
    let url = root.appendingPathComponent(folder, isDirectory: true)
    return (try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []
  }

  private func chunk(_ index: Int, of id: String) -> RemoteFileChunk {
    let length = RemoteTransfer.chunkLength + 3
    return RemoteFileChunk(
      transferID: id, name: "clip.mov", length: length, index: index,
      count: RemoteTransfer.chunkCount(length: length),
      data: Data(count: index == 0 ? RemoteTransfer.chunkLength : 3))
  }

  @Test("Each chunk is acknowledged, and a phone that leaves mid-transfer leaves nothing behind")
  func lostConnection() async {
    server.receive(.fileChunk(chunk(0, of: "T")), from: "p")
    #expect(
      await eventually {
        phone.received.contains(.transferReceived(transferID: "T", chunks: 1))
      })
    #expect(await server.heldTransfers == 1)
    #expect(!files(in: "Incoming").isEmpty)

    server.closed("p")
    #expect(await server.heldTransfers == 0)
    #expect(files(in: "Incoming").isEmpty)
    #expect(files(in: "Attachments").isEmpty)
  }

  @Test("A message naming a transfer the Mac does not hold is refused explicitly, keeping nothing")
  func unknownTransfer() async {
    // One whole file, and one the message names that never came.
    server.receive(.fileChunk(chunk(0, of: "A")), from: "p")
    server.receive(.fileChunk(chunk(1, of: "A")), from: "p")
    #expect(
      await eventually {
        phone.received.contains(.transferReceived(transferID: "A", chunks: 2))
      })
    let session = UUID().uuidString
    server.receive(
      .sendTransferred(
        sessionID: session, requestID: "R", text: "Look", transferIDs: ["A", "never-sent"]),
      from: "p")
    #expect(
      await eventually {
        phone.received.contains(
          .transferredSent(
            sessionID: session, requestID: "R", sent: false, quoted: false,
            failure: .filesMissing))
      })
    #expect(await server.heldTransfers == 0)
    #expect(files(in: "Incoming").isEmpty)
    #expect(files(in: "Attachments").isEmpty)
  }

  @Test("A chunk from a phone that never said hello is ignored")
  func noHello() async {
    server.receive(.fileChunk(chunk(0, of: "T")), from: "stranger")
    #expect(await server.heldTransfers == 0)
  }

  @Test("Files a message claims for a session that is gone are deleted with it")
  func sessionGone() async {
    server.receive(.fileChunk(chunk(0, of: "A")), from: "p")
    server.receive(.fileChunk(chunk(1, of: "A")), from: "p")
    #expect(
      await eventually {
        phone.received.contains(.transferReceived(transferID: "A", chunks: 2))
      })
    let result = await server.type(
      "Look", into: UUID().uuidString, files: .transferred(["A"]), for: "p")
    #expect(!result.sent)
    #expect(result.failure == .sessionGone)
    #expect(await server.heldTransfers == 0)
    #expect(files(in: "Attachments").isEmpty)
  }

  @Test("A reply whose files were sent ahead is answered, with why it did not go")
  func replyTransferred() async {
    server.receive(.fileChunk(chunk(0, of: "A")), from: "p")
    let session = UUID().uuidString
    server.receive(
      .sendReplyTransferred(
        sessionID: session, requestID: "R", text: "This", transferIDs: ["A"],
        reply: RemoteReply(excerpt: "x", author: .agent, date: nil, sourceID: "s")),
      from: "p")
    // Half received: refused, and what came of it deleted.
    #expect(
      await eventually {
        phone.received.contains(
          .transferredSent(
            sessionID: session, requestID: "R", sent: false, quoted: false,
            failure: .filesMissing))
      })
    #expect(await server.heldTransfers == 0)
  }

  @Test("A phone sending far ahead of its acknowledgements has its extra chunks refused")
  func flood() async {
    // Received in one go, before any is written: twice the window waits, the next is refused.
    for index in 0..<(2 * RemoteTransfer.window + 1) {
      server.receive(.fileChunk(chunk(0, of: "T\(index)")), from: "p")
    }
    let last = "T\(2 * RemoteTransfer.window)"
    #expect(phone.received.contains(.transferRefused(transferID: last, .fileNotReceived)))
    #expect(
      await eventually {
        phone.received.contains(.transferReceived(transferID: "T0", chunks: 1))
      })
    #expect(await server.heldTransfers == 2 * RemoteTransfer.window)
  }

  @Test("The link to the companion's agent lost, every phone's files go")
  func linkLost() async {
    server.receive(.fileChunk(chunk(0, of: "T")), from: "p")
    server.linkLost()
    #expect(await server.heldTransfers == 0)
    #expect(files(in: "Incoming").isEmpty)
  }
}
