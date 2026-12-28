import Foundation
import Testing
import VibeApplication

@testable import VibeConversationDocument

/// The blocks of the conversation cut into what a view with elements of its own draws (#881).
@MainActor
@Suite("The pieces of a block of the conversation")
struct ConversationPieceTests {
  private func pieces(_ content: ConversationEntry.Content, expanded: Bool = false)
    -> [ConversationPiece]
  {
    let builder = ConversationTextBuilder(
      isExpanded: { _ in expanded }, isToggled: { _, fallback in expanded || fallback },
      isSubagentExpanded: { _ in expanded })
    return ConversationPiece.pieces(
      of: builder.block(.entry(ConversationEntry(id: "e", content: content))))
  }

  @Test("The user's message is one bubble, its files after it")
  func message() throws {
    let file = MessageAttachment(
      id: "f", kind: .text, source: .file(URL(fileURLWithPath: "/tmp/notes.txt")),
      name: "notes.txt")
    let pieces = pieces(.userPrompt("Fix it\n\nNow", attachments: [file]))

    #expect(pieces.count == 2)
    guard case .message(let author, let body) = pieces[0].content else {
      Issue.record("not a message")
      return
    }
    #expect(author.text == "You")
    guard case .text(let lines) = body.first?.content else {
      Issue.record("no text")
      return
    }
    #expect(body.count == 1)
    #expect(lines.map(\.text) == ["Fix it", "Now"])
    guard case .attachment = pieces[1].content else {
      Issue.record("not an attachment")
      return
    }
  }

  @Test("An answer is prose, list items, a quote, code, a table and a rule, in their order")
  func answer() throws {
    let pieces = pieces(
      .agentText(
        """
        One

        Two

        - first
        - second

        > quoted

        ```
        a

        b
        ```

        | Name | Size |
        | ---- | ---- |
        | x | 1 |
        | y | 2 |

        ---
        """))
    let names = pieces.map { piece in
      switch piece.content {
      case .text(let lines): "text \(lines.count)"
      case .item(let line): "item " + line.text
      case .quote(let inner): "quote \(inner.count)"
      case .code(let lines): "code \(lines.count)"
      case .table(let rows): "table \(rows.count)"
      case .rule: "rule"
      default: "other"
      }
    }

    #expect(
      names == [
        "text 2", "item • first", "item • second", "quote 1", "code 3", "table 3", "rule",
      ])
    #expect(pieces.allSatisfy { $0.indent == 0 })
  }

  @Test("A block of code that starts a list's item keeps its first line")
  func codeInItem() {
    let pieces = pieces(.agentText("1. ```\n   cd app\n   npm install\n   ```"))
    let code = pieces.compactMap { piece -> String? in
      guard case .code(let lines) = piece.content else { return nil }
      return lines.map(\.text).joined(separator: "\n")
    }
    #expect(code == ["cd app\nnpm install"])
  }

  @Test(
    "Two blocks of code in a row stay two, each copied alone",
    arguments: ["", "> ", "  "])
  func codeInARow(prefix: String) {
    let lines = ["```", "a", "", "b", "```", "", "```", "c", "```"].map { prefix + $0 }
    let text = (prefix == "  " ? "- item\n\n" : "") + lines.joined(separator: "\n")
    let entry = ConversationEntry(id: "e", content: .agentText(text))
    let builder = ConversationTextBuilder(
      isExpanded: { _ in false }, isToggled: { $1 }, isSubagentExpanded: { _ in false })
    let block = builder.block(.entry(entry))
    func codes(_ pieces: [ConversationPiece]) -> [String] {
      pieces.flatMap { piece -> [String] in
        switch piece.content {
        case .code(let lines): [lines.map(\.text).joined(separator: "\n")]
        case .quote(let inner): codes(inner)
        default: []
        }
      }
    }
    #expect(codes(ConversationPiece.pieces(of: block)) == ["a\n\nb", "c"])
    let bands = ConversationBand.bands(of: block).filter { $0.kind == .code }
    #expect(bands.map(\.paragraphs.count) == [3, 1])
  }

  @Test(
    "A message says its first words whatever it starts with",
    arguments: [
      ("Fix *it*\n\nNow", "Fix it\nNow"), ("- one\n- two", "one"), ("> said", "said"),
      ("```\ncd app\n```", "cd app"), ("---\n\nAfter", "After"),
    ])
  func firstWords(text: String, words: String) {
    #expect(pieces(.agentText(text)).lazy.compactMap(\.firstWords).first == words)
  }

  @Test("A tool's title holds its details once unfolded, without the signs a text view needs")
  func section() throws {
    let call = ToolCall(
      callID: "c", kind: .shell, state: .succeeded,
      parameters: [ToolParameter(.command, "ls")], output: ToolOutput(text: "a\nb"))
    for expanded in [false, true] {
      let pieces = pieces(.tool(call), expanded: expanded)
      #expect(pieces.count == 1)
      guard case .section(let line, let title, let body) = pieces[0].content else {
        Issue.record("not a section")
        return
      }
      #expect(title.isExpanded == expanded)
      #expect(title.state == .succeeded)
      let words = line.words(of: title).map(\.text).joined()
      #expect(!words.contains("▸") && !words.contains("▾") && !words.contains("✓"))
      #expect(!words.isEmpty && line.text.contains(words))
      #expect(body.isEmpty != expanded)
      guard expanded else { continue }
      guard case .code(let lines) = body.last?.content else {
        Issue.record("no output")
        return
      }
      #expect(lines.map(\.text) == ["a", "b"])
      #expect(body.allSatisfy { $0.indent == 0 })
    }
  }

  @Test("A page written as one text has a ground behind messages, tools, code and a diff's lines")
  func bands() {
    let builder = ConversationTextBuilder(
      isExpanded: { _ in true }, isToggled: { _, _ in true }, isSubagentExpanded: { _ in true })
    func bands(_ content: ConversationEntry.Content) -> [ConversationBand] {
      ConversationBand.bands(
        of: builder.block(.entry(ConversationEntry(id: "e", content: content))))
    }

    let message = bands(.userPrompt("One\n\nTwo", attachments: []))
    #expect(message.map(\.kind) == [.message])
    #expect(message.first?.paragraphs == 0..<3)

    let answer = bands(.agentText("Text\n\n```diff\n-a\n+b\n+c\n d\n```\n\n> quoted"))
    #expect(answer.map(\.kind) == [.code, .lines, .lines, .quote])
    #expect(answer.map(\.paragraphs) == [1..<5, 1..<2, 2..<4, 5..<6])

    let table = bands(.agentText("| A | B |\n| - | - |\n| 1 | 2 |\n| 3 | 4 |"))
    #expect(table.map(\.kind) == [.table, .tableHeader, .tableRow, .tableRow])
    #expect(table.map(\.paragraphs) == [0..<3, 0..<1, 1..<2, 2..<3])

    let tool = bands(
      .tool(
        ToolCall(
          callID: "c", kind: .shell, state: .failed(exitCode: 1),
          parameters: [ToolParameter(.command, "ls")], output: ToolOutput(text: "a\nb"))))
    #expect(tool.map(\.kind) == [.card(.failed(exitCode: 1)), .code])
    #expect(tool.map(\.paragraphs) == [0..<4, 2..<4])
  }
}
