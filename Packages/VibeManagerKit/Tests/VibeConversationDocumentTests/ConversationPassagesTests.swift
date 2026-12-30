import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeConversationDocument

/// The passages a bookmark is set on (#913), cut as the Mac's `MarkdownUnitsTests` says.
@MainActor
@Suite("The passages of a message")
struct ConversationPassagesTests {
  private func answer(_ text: String) -> ConversationBlock {
    .entry(ConversationEntry(id: "a", content: .agentText(text)))
  }

  private func builder(expanded: Bool = true) -> ConversationTextBuilder {
    ConversationTextBuilder(
      isExpanded: { _ in expanded }, isToggled: { _, _ in expanded },
      isSubagentExpanded: { _ in expanded })
  }

  @Test("A paragraph, an item, a line of code and a whole table are a passage each")
  func cut() {
    let text = """
      # Title

      Words **bold** here.

      - one
      - two

      ```
      a

      b
      ```

      ---

      | x | y |
      |---|---|
      | 1 | 2 |
      | 3 | 4 |

      End
      """
    let block = builder().block(answer(text), day: "Today")
    #expect(block.paragraphs.first?.passage == nil)
    #expect(block.paragraphs.last?.passage == nil)
    #expect(
      block.paragraphs.compactMap(\.passage) == [0, 1, 2, 3, 4, 5, 6, 7, 7, 7, 8])
    let units = ConversationPassages.units(in: answer(text))
    #expect(units.map(\.index) == Array(0...8))
    #expect(units[0].text == "Title")
    #expect(units[5].text == "")
    #expect(units[7].text == "x\ty\n1\t2\n3\t4")
    #expect(zip(units, units.dropFirst()).allSatisfy { NSMaxRange($0.range) < $1.range.location })
  }

  @Test("A message that grows keeps the numbers of its first passages")
  func grows() {
    let short = ConversationPassages.units(in: answer("One\n\nTwo"))
    let long = ConversationPassages.units(in: answer("One\n\nTwo\n\nThree"))
    #expect(Array(long.prefix(2)) == short)
  }

  @Test("Folded, every bookmark of a message is on its title, and a click takes one away")
  func folded() {
    let reasoning = ConversationBlock.entry(
      ConversationEntry(id: "r", content: .reasoning("One\n\nTwo\n\nThree")))
    var folded = builder(expanded: false).block(reasoning)
    folded.marked = [1, 2]
    #expect(folded.bookmarks.map(\.paragraph) == [0])
    #expect(folded.bookmark(beside: 0) == 1)
    var open = builder().block(reasoning)
    open.marked = [1, 2]
    #expect(open.bookmarks.map(\.passage) == [1, 2])
    #expect(open.bookmark(beside: 0) == nil)
    #expect(open.paragraphs[open.paragraph(ofPassage: 1)].text == "Two")
    #expect(open.passage(atParagraph: 0) == 0)
  }

  private func passages(ofPrompt text: String) -> [Int] {
    builder().block(
      .entry(ConversationEntry(id: "p", content: .userPrompt(text, attachments: [])))
    ).paragraphs.compactMap(\.passage)
  }

  @Test("A message typed is cut at its blank lines, as the Mac shows it")
  func typed() {
    #expect(passages(ofPrompt: "- a\n- b\n- c") == [0, 0, 0])
    #expect(passages(ofPrompt: "One\n\n- a\n- b\n\nTwo") == [0, 1, 1, 2])
    #expect(passages(ofPrompt: "See\n\n```\na\n\nb\n```\n\nEnd") == [0, 1, 1, 2, 3])
    // Several blank lines, or one of spaces, cut once.
    #expect(passages(ofPrompt: "```\na\n\n\nb\n\nc\n```") == [0, 0, 0, 1, 1, 2])
    #expect(passages(ofPrompt: "```\na\n  \nb\n```") == [0, 0, 1])
    // Code within a line is no fence.
    #expect(passages(ofPrompt: "```x```\n\nOne\n\nTwo") == [0, 1, 2])
    // Code opened on the line of a list's marker.
    let item = passages(ofPrompt: "- ```\n  a\n  ```\n\nOne\n\nTwo")
    #expect(item.suffix(2) == [1, 2])
  }

  @Test("A tool has no passage: its bookmark is its own")
  func tool() {
    let call = ToolCall(callID: "t", kind: .shell, state: .succeeded)
    let block = ConversationBlock.entry(ConversationEntry(id: "t", content: .tool(call)))
    #expect(ConversationPassages.units(in: block).isEmpty)
    #expect(builder().block(block).paragraphs.allSatisfy { $0.passage == nil })
  }
}
