import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

/// A long conversation made up for the interface proof and the tests (#495): every kind of block
/// the view writes, in turn — questions, answers in Markdown with headings, lists, a table and
/// code, a diff, commands with their output, reasoning, a sub-agent — so that a page of it shows
/// what a real one shows. A user is only shown `preview`.
public enum ConversationSample {
  /// `count` entries, the last one an answer.
  public static func entries(count: Int) -> [ConversationEntry] {
    (0..<count).map { index in
      ConversationEntry(id: "sample-\(index)", content: content(index))
    }
  }

  /// A model holding `count` entries, read as a transcript is read.
  @MainActor
  public static func model(count: Int, of session: SessionID = SessionID()) -> ConversationModel {
    let model = ConversationModel(sessionID: session, measureUnits: { _ in [] })
    var snapshot = ConversationSnapshot(entries: entries(count: count), availability: .available)
    snapshot.revision = 1
    model.apply(snapshot)
    return model
  }

  /// What the settings show the themes on: the Mac's own preview, in the words given.
  @MainActor
  public static func preview(prompt: String, answer: String) -> ConversationModel {
    let tests = ToolCall(
      callID: "tests", kind: .shell, state: .failed(exitCode: 1),
      parameters: [ToolParameter(.command, "swift test")],
      facts: ToolFacts(exitCode: 1, tests: TestOutcome(total: 9, failed: 1)))
    let entries = [
      ConversationEntry(id: "prompt", content: .userPrompt(prompt, attachments: [])),
      ConversationEntry(id: "tests", content: .tool(tests)),
      ConversationEntry(id: "answer", content: .agentText(answer)),
      ConversationEntry(
        id: "code", content: .agentText("```swift\nlet id = identifier(of: file) // inode\n```")),
    ]
    let model = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] })
    var snapshot = ConversationSnapshot(entries: entries, availability: .available)
    snapshot.revision = 1
    model.apply(snapshot)
    return model
  }

  private static func content(_ index: Int) -> ConversationEntry.Content {
    switch index % 8 {
    case 0:
      return .userPrompt("Question \(index / 8 + 1): can you check the parser?", attachments: [])
    case 1:
      return .reasoning("The parser reads lines; the failure is in its second branch.")
    case 2:
      return .tool(
        ToolCall(
          callID: "read-\(index)", kind: .read, state: .succeeded,
          parameters: [ToolParameter(.path, "/work/Sources/Parser.swift")],
          output: ToolOutput(text: "struct Parser {\n  var lines: [String]\n}")))
    case 3:
      return .tool(
        ToolCall(
          callID: "edit-\(index)", kind: .edit, state: .succeeded,
          parameters: [ToolParameter(.path, "/work/Sources/Parser.swift")],
          changes: [
            FileDiff(
              path: "/work/Sources/Parser.swift", kind: .modified,
              hunks: [
                DiffHunk(
                  oldStart: 12, newStart: 12,
                  lines: [
                    DiffLine(
                      kind: .context, text: "  func parse() {", oldNumber: 12, newNumber: 12),
                    DiffLine(
                      kind: .removed, text: "    lines.removeFirst()", oldNumber: 13, newNumber: nil
                    ),
                    DiffLine(
                      kind: .added, text: "    guard !lines.isEmpty else { return }",
                      oldNumber: nil, newNumber: 13),
                    DiffLine(
                      kind: .added, text: "    lines.removeFirst()", oldNumber: nil, newNumber: 14),
                  ])
              ])
          ],
          facts: ToolFacts(addedLines: 2, removedLines: 1)))
    case 4:
      return .tool(
        ToolCall(
          callID: "shell-\(index)", kind: .shell, state: .succeeded,
          parameters: [ToolParameter(.command, "swift test --filter ParserTests")],
          output: ToolOutput(
            text: "Test Suite 'ParserTests' passed.\nExecuted 12 tests, 0 failures")))
    case 5:
      return .tool(
        ToolCall(
          callID: "agent-\(index)", kind: .subagent, state: .succeeded,
          parameters: [
            ToolParameter(.description, "Find the other callers"),
            ToolParameter(.prompt, "Find every caller of `Parser.parse`."),
          ],
          subagent: SubagentRun(type: "Explore", result: "Two callers: `Reader` and `Importer`.")))
    case 6:
      return .agentText(
        """
        ## Fixed (\(index / 8 + 1))

        The parser no longer **crashes** on an empty file. What changed:

        - an empty file is read as *no lines*;
        - the tests cover it, see [the guide](https://example.com/guide).

        | File | Lines |
        | ---- | ----- |
        | Parser.swift | +2 −1 |

        ```swift
        let parser = Parser(lines: [])
        parser.parse() // returns at once
        ```
        """)
    default:
      return .agentText("Anything else? The other callers were checked: `Reader` and `Importer`.")
    }
  }
}
