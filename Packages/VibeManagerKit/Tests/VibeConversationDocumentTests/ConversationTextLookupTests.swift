import Foundation
import Testing

@testable import VibeConversationDocument

/// The span under a position of a native view (#495), counted as GTK and WinUI count.
@Suite("The span under a position")
struct ConversationTextLookupTests {
  private let blocks = [
    ConversationTextBlock(
      id: "a",
      paragraphs: [
        ConversationParagraph(
          spans: [
            ConversationSpan("Open "),
            ConversationSpan("🌍 here", action: .open(URL(string: "https://example.com")!)),
          ]),
        ConversationParagraph(spans: []),
      ]),
    ConversationTextBlock(
      id: "b",
      paragraphs: [
        ConversationParagraph(spans: [ConversationSpan("x", action: .showEarlier)])
      ]),
  ]

  @Test("Positions in Unicode scalars, as GTK counts them")
  func scalars() {
    let count: (String) -> Int = { $0.unicodeScalars.count }
    let lengths = blocks.map { ConversationTextLookup.length(of: $0, count: count) }

    #expect(lengths == [5 + 6 + 1 + 1, 2])
    #expect(ConversationTextLookup.action(at: 4, in: blocks, lengths: lengths, count: count) == nil)
    #expect(
      ConversationTextLookup.action(at: 5, in: blocks, lengths: lengths, count: count)
        == .open(URL(string: "https://example.com")!))
    #expect(
      ConversationTextLookup.action(at: 11, in: blocks, lengths: lengths, count: count) == nil)
    #expect(
      ConversationTextLookup.action(at: 13, in: blocks, lengths: lengths, count: count)
        == .showEarlier)
    #expect(
      ConversationTextLookup.action(at: 14, in: blocks, lengths: lengths, count: count) == nil)
    #expect(
      ConversationTextLookup.action(at: 99, in: blocks, lengths: lengths, count: count) == nil)
  }

  @Test("Positions in UTF-16 code units, as WinUI counts them")
  func utf16() {
    let count: (String) -> Int = { $0.utf16.count }
    let lengths = blocks.map { ConversationTextLookup.length(of: $0, count: count) }

    #expect(lengths == [5 + 7 + 1 + 1, 2])
    #expect(
      ConversationTextLookup.action(at: 11, in: blocks, lengths: lengths, count: count)
        == .open(URL(string: "https://example.com")!))
    #expect(
      ConversationTextLookup.action(at: 14, in: blocks, lengths: lengths, count: count)
        == .showEarlier)
  }
}
