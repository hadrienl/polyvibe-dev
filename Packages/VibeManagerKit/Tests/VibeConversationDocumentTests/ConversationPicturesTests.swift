import Foundation
import Testing
import VibeApplication

@testable import VibeConversationDocument

@MainActor
@Suite("The images of the messages on Windows and Linux (#913)")
struct ConversationPicturesTests {
  private struct NotAnImage: Error {}

  /// The header of a PNG of that size.
  private nonisolated static func png(_ width: UInt8, _ height: UInt8) -> Data {
    Data([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82])
      + Data([0, 0, 0, width, 0, 0, 0, height])
  }

  private func settle(until condition: () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
  }

  @Test("An image is read once, its size known, and forgotten once off the page")
  func loads() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pictures-\(UUID().uuidString)")
    let file = folder.appendingPathComponent("shot.png")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("anything".utf8).write(to: file)
    let pictures = ConversationPictures(
      folder: folder.appendingPathComponent("copies"), writesFiles: true,
      encode: { _, _ in Self.png(200, 100) })
    var told: [String] = []
    pictures.changed = { told.append($0) }
    let attachment = MessageAttachment.file(file, id: "a")
    #expect(pictures.state(of: attachment) == .loading)
    #expect(pictures.state(of: attachment) == .loading)
    await settle { told.count == 1 }
    #expect(told == [ConversationPictures.key(of: attachment)])
    guard case .shown(let picture) = pictures.state(of: attachment) else {
      Issue.record("The image is not shown")
      return
    }
    #expect(picture.width == 200)
    #expect(picture.height == 100)
    let copy = try #require(picture.file)
    #expect(FileManager.default.fileExists(atPath: copy.path))
    pictures.keep([])
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    #expect(pictures.state(of: attachment) == .loading)
  }

  @Test("What is not an image, or is gone, leaves its name alone")
  func missing() async {
    let pictures = ConversationPictures(encode: { _, _ in throw NotAnImage() })
    let gone = MessageAttachment.file(URL(fileURLWithPath: "/nowhere/shot.png"), id: "a")
    #expect(pictures.state(of: gone) == .loading)
    await settle { pictures.state(of: gone) == .missing }
    #expect(pictures.state(of: gone) == .missing)
    let text = MessageAttachment.file(URL(fileURLWithPath: "/nowhere/notes.txt"), id: "b")
    #expect(pictures.state(of: text) == .missing)
  }

  @Test("A link is followed to a regular file, and no more than the limit is read")
  func bounds() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("pictures-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("large.png")
    try Data(count: 1_000).write(to: file)
    #expect(ConversationPictures.contents(of: file, limit: 1_000)?.count == 1_000)
    #expect(ConversationPictures.contents(of: file, limit: 999) == nil)
    #expect(ConversationPictures.contents(of: folder) == nil)
    #if !os(Windows)
      let link = folder.appendingPathComponent("link.png")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
      #expect(ConversationPictures.contents(of: link, limit: 999) == nil)
      #expect(ConversationPictures.contents(of: link, limit: 1_000)?.count == 1_000)
    #endif
    #expect(ConversationPictures.isOnNetwork(#"\\server\share\x.png"#))
    #expect(!ConversationPictures.isOnNetwork(#"C:\x.png"#))
  }

  @Test("An image keeps its shape: never taller than its room, nor made larger")
  func sizes() {
    func size(_ width: Int, _ height: Int) -> [Double] {
      let size = ConversationPictures.shownSize(
        of: .shown(.init(png: Data(), width: width, height: height)))
      return [size.width, size.height]
    }
    #expect(size(480, 240) == [240, 120])
    #expect(size(3_600, 600) == [360, 60])
    #expect(size(40, 30) == [40, 30])
    #expect(ConversationPictures.shownSize(of: .loading).height == 120)
  }

  @Test("A pasted image has its rank for a name, and stays with its line")
  func pasted() {
    let image = EmbeddedImage(
      line: TranscriptLineLocation(file: URL(fileURLWithPath: "/t"), offset: 0, length: 1),
      container: [], index: 0, mediaType: "image/png", encodedLength: 4)
    let attachment = MessageAttachment(id: "i", kind: .image, source: .embedded(image), name: nil)
    let block = ConversationTextBuilder(
      isExpanded: { _ in false }, isToggled: { $1 }, isSubagentExpanded: { _ in false }
    ).block(
      .entry(ConversationEntry(id: "p", content: .userPrompt("Look", attachments: [attachment]))))
    #expect(block.pictures == [attachment])
    #expect(block.paragraphs.contains { $0.kind == .attachment && $0.text.contains("1") })
  }
}
