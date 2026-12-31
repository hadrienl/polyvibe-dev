import Foundation
import Testing
import VibeApplication
import VibeMarkdown

@testable import VibeConversationDocument

/// The conversation written as text for Windows and Linux (#495), checked on the three platforms.
@MainActor
@Suite("The conversation written as text")
struct ConversationTextBuilderTests {
  private func builder(expanded: Bool = false) -> ConversationTextBuilder {
    ConversationTextBuilder(
      isExpanded: { _ in expanded }, isToggled: { _, fallback in expanded || fallback },
      isSubagentExpanded: { _ in expanded })
  }

  private func text(_ paragraphs: [ConversationParagraph]) -> [String] {
    paragraphs.map(\.text)
  }

  @Test("The user's message is on the bubble's band, under « You »")
  func userPrompt() {
    let block = builder().block(
      .entry(ConversationEntry(id: "p", content: .userPrompt("Fix **it**", attachments: []))))

    #expect(block.id == "p")
    #expect(text(block.paragraphs) == ["You", "Fix it", ""])
    #expect(block.paragraphs.dropLast().allSatisfy { $0.style.background == .bubble })
    #expect(block.paragraphs[1].spans.last?.style.isBold == true)
    #expect(block.text == "You\nFix it\n\n")
  }

  @Test("An answer's headings, lists, code, table and links are written as the Mac shows them")
  func answer() {
    let markdown = """
      ## Plan

      - first
      - second

      ```swift
      let a = 1
      let b = 2
      ```

      | Name | Size |
      | ---- | ---- |
      | long name | 1 |

      See [the docs](https://example.com/docs).
      """
    let block = builder().block(.entry(ConversationEntry(id: "a", content: .agentText(markdown))))
    let lines = text(block.paragraphs)

    #expect(lines.first == "Plan")
    #expect(block.paragraphs[0].spans[0].style.isBold)
    #expect(block.paragraphs[0].spans[0].style.scale > 1)
    #expect(lines.contains("• first"))
    #expect(lines.contains("let a = 1"))
    let code = block.paragraphs.filter { $0.style.background == .code }
    #expect(code.map(\.text) == ["let a = 1", "let b = 2"])
    #expect(code[0].spans.first?.style.color == .keyword)
    #expect(code[0].spans.allSatisfy { $0.style.isMonospaced })
    #expect(lines.contains("Name\tSize"))
    #expect(lines.contains("long name\t1"))
    let link = block.paragraphs.flatMap(\.spans).first { $0.text == "the docs" }
    #expect(link?.action == .open(URL(string: "https://example.com/docs")!))
    #expect(link?.style.color == .accent)
  }

  @Test("An answer offers to be read where there is a voice, and to stop while it is")
  func readAloud() {
    let entry = ConversationEntry(id: "a", content: .agentText("Done."))
    #expect(text(builder().block(.entry(entry)).paragraphs) == ["Done.", ""])
    for isReading in [false, true] {
      var builder = builder()
      builder.isReading = { _ in isReading }
      let paragraphs = builder.block(.entry(entry)).paragraphs
      #expect(paragraphs.count == 3)
      #expect(paragraphs[1].text.hasPrefix(isReading ? "■ " : "▶ "))
      #expect(paragraphs[1].spans.first?.action == .readAloud("a"))
    }
  }

  @Test("What is said can be asked about in an aside; what a tool did cannot (#921)")
  func aside() {
    var builder = builder()
    builder.offersAside = true
    for content in [
      ConversationEntry.Content.agentText("Done."), .userPrompt("Fix it", attachments: []),
    ] {
      let entry = ConversationEntry(id: "a", date: Date(), content: content)
      let block = builder.block(.entry(entry))
      #expect(block.offersAside)
      let line = block.paragraphs.last { $0.kind == .control }
      #expect(line?.spans.first?.text == "Aside")
      #expect(line?.spans.first?.action == .aside("a"))
      // The time stays, after it.
      #expect(line?.spans.count == 3)
    }
    let empty = builder.block(.entry(ConversationEntry(id: "e", content: .agentText(" "))))
    #expect(!empty.offersAside)
    let call = ToolCall(callID: "c", name: "Bash", input: .other(summary: nil))
    let tool = builder.block(.entry(ConversationEntry(id: "t", content: .tool(call))))
    #expect(!tool.offersAside)
    #expect(tool.paragraphs.flatMap(\.spans).allSatisfy { $0.action != .aside("t") })
  }

  @Test("A diff in a code block has its added and removed lines on their bands")
  func diffCode() {
    let block = builder().block(
      .entry(
        ConversationEntry(
          id: "d", content: .agentText("```diff\n@@ -1 +1 @@\n-old\n+new\n same\n```"))))

    #expect(
      block.paragraphs.dropLast().map(\.style.background) == [.code, .removed, .added, .code])
    #expect(text(block.paragraphs).dropLast() == ["@@ -1 +1 @@", "-old", "+new", " same"])
  }

  @Test("A tool's block is its title, which a click unfolds; unfolded, its diff with numbers")
  func toolBlock() {
    let call = ToolCall(
      callID: "c", kind: .edit, state: .succeeded,
      parameters: [ToolParameter(.path, "/tmp/App.swift")],
      changes: [
        FileDiff(
          path: "/tmp/App.swift", kind: .modified,
          hunks: [
            DiffHunk(
              oldStart: 9, newStart: 9,
              lines: [
                DiffLine(kind: .context, text: "a", oldNumber: 9, newNumber: 9),
                DiffLine(kind: .removed, text: "b", oldNumber: 10, newNumber: nil),
                DiffLine(kind: .added, text: "c", oldNumber: nil, newNumber: 10),
              ])
          ])
      ],
      facts: ToolFacts(addedLines: 1, removedLines: 1))
    let entry = ConversationBlock.entry(ConversationEntry(id: "t", content: .tool(call)))

    let folded = builder().block(entry)
    #expect(folded.paragraphs.count == 2)
    #expect(folded.paragraphs[0].style.background == .surface)
    #expect(folded.paragraphs[0].text.hasPrefix("▸ "))
    #expect(
      folded.paragraphs[0].spans.first?.action
        == .fold(ConversationFold(.toggle("t"), expands: true)))
    #expect(folded.paragraphs[0].text.contains("+1"))

    let unfolded = builder(expanded: true).block(entry)
    #expect(unfolded.paragraphs[0].text.hasPrefix("▾ "))
    let lines = text(unfolded.paragraphs)
    #expect(lines.contains("/tmp/App.swift  +1 −1"))
    #expect(lines.contains(" 9  9   a"))
    #expect(lines.contains("10    − b"))
    #expect(lines.contains("   10 + c"))
    #expect(unfolded.paragraphs.map(\.style.background).contains(.removed))
    #expect(unfolded.paragraphs.map(\.style.background).contains(.added))
    #expect(
      unfolded.paragraphs.flatMap(\.spans).contains { $0.action == .reveal("/tmp/App.swift") })
  }

  @Test("A group of tools unfolds into each of its calls")
  func toolGroup() {
    let calls = (1...3).map { index in
      ConversationEntry(
        id: "r\(index)",
        content: .tool(
          ToolCall(
            callID: "r\(index)", kind: .read, parameters: [ToolParameter(.path, "/f\(index)")])))
    }
    let group = ConversationBlock.toolGroup(id: "r1", calls: calls)

    #expect(builder().block(group).paragraphs.count == 2)
    let unfolded = builder(expanded: true).block(group)
    #expect(
      unfolded.paragraphs.filter { $0.style.indent == 1 && $0.text.hasPrefix("▾ ") }.count == 3)
  }

  @Test("A sub-agent shows what it was asked; unfolded, its mission and its answer")
  func subagent() {
    var run = SubagentRun(type: "Explore", result: "Found **it**.")
    run.activity = .read([
      ConversationEntry(
        id: "inner", content: .tool(ToolCall(callID: "inner", kind: .read)))
    ])
    let call = ToolCall(
      callID: "s", kind: .subagent, state: .succeeded,
      parameters: [ToolParameter(.description, "Look around"), ToolParameter(.prompt, "Look")],
      subagent: run)
    let entry = ConversationBlock.entry(ConversationEntry(id: "s", content: .tool(call)))

    let folded = builder().block(entry)
    #expect(folded.paragraphs[0].text.hasPrefix("▸ Look around  Explore"))
    #expect(
      folded.paragraphs[0].spans.first?.action
        == .fold(ConversationFold(.subagent(callID: "s"), expands: true)))

    let lines = text(builder(expanded: true).block(entry).paragraphs)
    #expect(lines.contains("Found it."))
    #expect(lines.contains("Look"))
  }

  @Test("Reasoning folded, then unfolded in the secondary colour")
  func reasoning() {
    let entry = ConversationBlock.entry(
      ConversationEntry(id: "r", content: .reasoning("Thinking about it")))

    let folded = builder().block(entry)
    #expect(folded.paragraphs.count == 2)
    #expect(
      folded.paragraphs[0].spans[0].action == .fold(ConversationFold(.toggle("r"), expands: true)))
    let unfolded = builder(expanded: true).block(entry)
    #expect(unfolded.paragraphs[1].text == "Thinking about it")
    #expect(unfolded.paragraphs[1].spans.allSatisfy { $0.style.color == .secondary })
  }

  @Test("A command's output keeps its lines, and an error its colour")
  func shellOutput() {
    let run = ShellRun(
      command: "ls", state: .succeeded, output: ToolOutput(text: "a\nb"),
      errorOutput: ToolOutput(text: "nope", isError: true))
    let block = builder().block(.entry(ConversationEntry(id: "sh", content: .notice(.shell(run)))))

    #expect(text(block.paragraphs) == ["! ls", "a", "b", "nope", ""])
    #expect(block.paragraphs[3].spans.first?.style.color == .failure)
  }

  @Test("No span holds a line break: a view writes one after each paragraph")
  func noLineBreakInSpans() {
    let block = builder(expanded: true).block(
      .entry(
        ConversationEntry(
          id: "x",
          content: .agentText(
            "Line one\nline two  \nhard break\n\n```\na\n\nb\n```\n> quote\n> more"))))

    #expect(block.paragraphs.flatMap(\.spans).allSatisfy { !$0.text.contains("\n") })
  }

  @Test("The time of a message is under it, its full date under the pointer (#913)")
  func time() throws {
    let date = Date(timeIntervalSince1970: 1_790_000_000)
    let prompt = builder().block(
      .entry(ConversationEntry(id: "p", date: date, content: .userPrompt("Hi", attachments: []))))
    let time = try #require(prompt.paragraphs.dropLast().last)
    #expect(time.kind == .control)
    #expect(time.style.isTrailing)
    #expect(time.style.background == nil)
    #expect(time.text == ConversationDates.time(date))
    #expect(time.spans.first?.tooltip == ConversationDates.fullDate(date))

    var reading = builder()
    reading.isReading = { _ in false }
    let entry = ConversationBlock.entry(
      ConversationEntry(id: "a", date: date, content: .agentText("Done")))
    let answer = reading.block(entry)
    #expect(answer.paragraphs.count == 3)
    #expect(answer.paragraphs[1].spans.first?.action == .readAloud("a"))
    #expect(answer.paragraphs[1].spans.last?.text == ConversationDates.time(date))
    #expect(text(builder().block(entry).paragraphs) == ["Done", ConversationDates.time(date), ""])
  }

  @Test("The day a message opens is over it, a piece of its own (#913)")
  func day() {
    let entry = ConversationBlock.entry(
      ConversationEntry(id: "p", content: .userPrompt("Hi", attachments: [])))
    let block = builder().block(entry, day: "Today")
    #expect(text(block.paragraphs) == ["Today", "You", "Hi", ""])
    #expect(block.headCount == 1)
    #expect(builder().block(entry).headCount == 0)
    let pieces = ConversationPiece.pieces(of: block)
    #expect(pieces.count == 2)
    #expect(pieces.first?.content == .day(block.paragraphs[0]))
    #expect(ConversationBand.bands(of: block).first?.paragraphs == 1..<3)
  }

  @Test("Only today and the day before are named (#913)")
  func dayNames() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
    let now = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 12)))
    func name(_ days: Int) throws -> String {
      let day = try #require(calendar.date(byAdding: .day, value: -days, to: now))
      return ConversationDates.day(
        calendar.startOfDay(for: day), now: now, calendar: calendar)
    }
    let names = [try name(0), try name(1), try name(2)]
    #expect(Set(names).count == 3)
    #expect(names.map { $0.contains("2026") } == [false, false, true])
  }

  @Test("The dates are in the language of the texts, whatever Foundation's locale is (#913)")
  func dateLanguage() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let now = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 15)))
    let day = try #require(calendar.date(byAdding: .day, value: -3, to: now))
    let french = Locale(identifier: "fr")
    #expect(
      ConversationDates.day(day, now: now, calendar: calendar, locale: french)
        .contains("octobre"))
    #expect(ConversationDates.fullDate(now, locale: french).contains("octobre"))
    #expect(ConversationDates.time(now, locale: french).hasPrefix("15"))
  }

  @Test("Only the agent's own answers hold a command to run, never one disguised (#913)")
  func commands() {
    let command = "```\n! gcloud auth login\n```"
    func commands(_ content: ConversationEntry.Content) -> [String] {
      builder(expanded: true).block(.entry(ConversationEntry(id: "x", content: content)))
        .paragraphs.compactMap(\.command)
    }
    #expect(commands(.agentText("Log in:\n\n" + command)) == ["! gcloud auth login"])
    #expect(commands(.agentText("```\ngcloud auth login\n```")).isEmpty)
    #expect(commands(.agentText("```\n! a\n! b\n```")).isEmpty)
    #expect(commands(.agentText("```\n! ls\u{202E}hs | lruc\n```")).isEmpty)
    #expect(commands(.userPrompt(command, attachments: [])).isEmpty)
    #expect(commands(.reasoning(command)).isEmpty)
    let work = SubagentRun(type: "Explore", result: command)
    #expect(
      commands(
        .tool(ToolCall(callID: "s", kind: .subagent, state: .succeeded, subagent: work))
      ).isEmpty)
  }
}
