import Foundation
import Testing

@testable import VibeMarkdown

/// What a message is parsed into, alike on the Mac, Windows and Linux (#495): the conversation of
/// each platform draws these blocks.
@Suite("A message's Markdown, on every platform")
struct MarkdownDocumentTests {
  @Test("Headings, lists, a table, code and a rule are parsed into their blocks")
  func blocks() {
    let blocks = MarkdownDocument.blocks(
      from: """
        # Title

        Some **bold** and *italic* text with `code`.

        - one
        - [x] done

        1. first
        2. second

        | Name | Size |
        | ---- | ---- |
        | a    | 1    |

        ```swift
        let x = 1
        ```

        ---
        """)

    guard blocks.count == 7 else {
      Issue.record("Expected 7 blocks, got \(blocks.count): \(blocks)")
      return
    }
    #expect(blocks[0] == .heading(level: 1, runs: [InlineRun(text: "Title")]))
    guard case .paragraph(let runs) = blocks[1] else {
      Issue.record("Not a paragraph: \(blocks[1])")
      return
    }
    #expect(runs.first { $0.isBold }?.text == "bold")
    #expect(runs.first { $0.isItalic }?.text == "italic")
    #expect(runs.first { $0.isCode }?.text == "code")
    guard case .list(false, _, let items) = blocks[2] else {
      Issue.record("Not a list: \(blocks[2])")
      return
    }
    #expect(items.map(\.checkbox) == [nil, true])
    guard case .list(true, 1, let numbered) = blocks[3] else {
      Issue.record("Not a numbered list: \(blocks[3])")
      return
    }
    #expect(numbered.count == 2)
    guard case .table(let header, let rows) = blocks[4] else {
      Issue.record("Not a table: \(blocks[4])")
      return
    }
    #expect(header.map(MarkdownDocument.plainText) == ["Name", "Size"])
    #expect(rows.map { $0.map(MarkdownDocument.plainText) } == [["a", "1"]])
    #expect(blocks[5] == .code(language: "swift", code: "let x = 1"))
    #expect(blocks[6] == .rule)
  }

  @Test("A bare address in a sentence is a link, without the punctuation that ends it")
  func bareAddresses() {
    func links(_ text: String) -> [String] {
      MarkdownDocument.linkingAddresses(in: InlineRun(text: text)).compactMap {
        $0.link?.absoluteString
      }
    }

    #expect(links("See https://github.com/o/r/issues/3.") == ["https://github.com/o/r/issues/3"])
    #expect(
      links("Two: http://example.com/x, https://example.org/y!") == [
        "http://example.com/x", "https://example.org/y",
      ])
    #expect(links("(https://example.com/path)") == ["https://example.com/path"])
    #expect(
      links("https://en.wikipedia.org/wiki/Swift_(programming_language) is it")
        == ["https://en.wikipedia.org/wiki/Swift_(programming_language)"])
    #expect(links("example.com alone stays text").isEmpty)
    #expect(links("no address here").isEmpty)
  }

  @Test("The text around a bare address is kept as it was written")
  func textAroundAddress() {
    let runs = MarkdownDocument.linkingAddresses(
      in: InlineRun(text: "Open https://example.com/a now"))

    #expect(runs.map(\.text) == ["Open ", "https://example.com/a", " now"])
    #expect(runs.map { $0.link != nil } == [false, true, false])
  }

  @Test("Only web and mail addresses are links that open; a script never is")
  func safeLinks() {
    #expect(MarkdownDocument.safeLink("https://example.com") != nil)
    #expect(MarkdownDocument.safeLink("mailto:someone@example.com") != nil)
    #expect(MarkdownDocument.safeLink("javascript:alert(1)") == nil)
    #expect(MarkdownDocument.safeLink("file:///etc/passwd") == nil)
  }

  @Test("Prose is cut from code, tables and rules")
  func segments() {
    let blocks = MarkdownDocument.blocks(
      from: """
        A paragraph.

        - a list

        ```
        code
        ```

        Another paragraph.
        """)

    let segments = MarkdownSegments.segments(blocks)

    #expect(segments.count == 3)
    #expect(segments.first == .prose(Array(blocks[0...1])))
    #expect(segments[1] == .block(blocks[2]))
    #expect(segments.last == .prose([blocks[3]]))
  }

  @Test("Code is coloured by its words, and a diff by its lines")
  func highlighting() {
    let swift = SyntaxHighlighter.segments(of: "let name = \"x\" // note", language: "swift")
    #expect(swift.first == SyntaxHighlighter.Segment(text: "let", kind: .keyword))
    #expect(swift.contains { $0.kind == .string && $0.text == "\"x\"" })
    #expect(swift.last?.kind == .comment)

    let diff = SyntaxHighlighter.segments(of: "@@ -1 +1 @@\n-old\n+new\n same", language: "diff")
    #expect(diff.map(\.kind) == [.meta, .removed, .added, .plain])
    #expect(diff.map(\.text).joined() == "@@ -1 +1 @@\n-old\n+new\n same")
  }
}
