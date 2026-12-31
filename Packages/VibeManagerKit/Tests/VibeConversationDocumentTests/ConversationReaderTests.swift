import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeConversationDocument

/// The page of a conversation written into a text view on Windows and Linux (#495), and what
/// changes in it, checked against a model fed as a transcript feeds it.
@MainActor
@Suite("The conversation's page and its changes")
struct ConversationReaderTests {
  /// A text view that keeps what it is given, as the native ones do.
  @MainActor
  private final class TextView: ConversationTextView {
    var blocks: [ConversationTextBlock] = []
    var changes: [ConversationTextChange] = []

    func apply(_ change: ConversationTextChange) {
      blocks.replaceSubrange(change.range, with: change.blocks)
      changes.append(change)
    }
  }

  private static func messages(_ count: Int) -> [ConversationEntry] {
    (0..<count).map { index in
      ConversationEntry(
        id: "m\(index)",
        content: index.isMultiple(of: 2)
          ? .userPrompt("Question \(index)", attachments: [])
          : .agentText("Answer **\(index)**, with `code` and a [link](https://example.com)."))
    }
  }

  private static func model(_ entries: [ConversationEntry]) -> ConversationModel {
    let model = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] })
    model.apply(snapshot(entries, revision: 1))
    return model
  }

  private static func snapshot(
    _ entries: [ConversationEntry], revision: Int, isReadingHistory: Bool = false
  ) -> ConversationSnapshot {
    var snapshot = ConversationSnapshot(entries: entries, availability: .available)
    snapshot.revision = revision
    snapshot.unchangedPrefix = 0
    snapshot.isReadingHistory = isReadingHistory
    return snapshot
  }

  /// Lets the reader see the model's change, which it reads on the next turn of the main actor.
  private func settle(until condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  @Test("A long conversation opens on its last page, with a line over it for the earlier ones")
  func lastPage() {
    let view = TextView()
    let reader = ConversationReader(pageSize: 60)
    reader.view = view
    reader.show(Self.model(Self.messages(2_000)))

    #expect(view.blocks.count == 61)
    #expect(view.blocks.first?.id == "earlier")
    #expect(view.blocks.first?.paragraphs.first?.spans.first?.action == .showEarlier)
    #expect(view.blocks[1].id == "m1940")
    #expect(view.blocks.last?.id == "m1999")
    #expect(view.blocks == reader.shown)
  }

  @Test("A history read in pieces is written once, its last page alone (#924)")
  func historyInPieces() async {
    let entries = Self.messages(2_000)
    let model = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] })
    let view = TextView()
    let reader = ConversationReader(pageSize: 60)
    reader.view = view
    reader.show(model)
    for piece in 1...3 {
      model.apply(
        Self.snapshot(
          Array(entries[..<(piece * 500)]), revision: piece, isReadingHistory: true))
      // Long enough for the reader to have written it, if it did.
      try? await Task.sleep(for: .milliseconds(30))
      #expect(view.blocks.map(\.id) == ["status"])
    }
    #expect(view.changes.count == 1)

    model.apply(Self.snapshot(entries, revision: 4))
    await settle { view.blocks.count > 1 }

    #expect(view.changes.count == 2)
    #expect(view.blocks.count == 61)
    #expect(view.blocks.last?.id == "m1999")
  }

  @Test("2,000 messages are read and their page written well under two seconds")
  func twoThousandMessages() {
    let clock = ContinuousClock()
    let view = TextView()
    let elapsed = clock.measure {
      let reader = ConversationReader()
      reader.view = view
      reader.show(ConversationSample.model(count: 2_000))
    }
    // The model's grouping and a page of 60 blocks written. The bound is the ticket's, for the
    // whole opening; the log keeps the time the runner took.
    print("2,000 messages read and their page written in \(elapsed)")
    #expect(elapsed < .seconds(2))
    #expect(view.blocks.count == ConversationReader.defaultPageSize + 1)
    #expect(
      view.blocks.flatMap(\.paragraphs).flatMap(\.spans).allSatisfy { !$0.text.contains("\n") })
  }

  @Test("Earlier messages come a page at a time, at the start, and the line goes at the first")
  func earlier() {
    let view = TextView()
    let reader = ConversationReader(pageSize: 60)
    reader.view = view
    reader.show(Self.model(Self.messages(100)))

    reader.perform(.showEarlier)

    #expect(view.changes.last?.kind == .start)
    #expect(view.blocks.count == 100)
    #expect(view.blocks.first?.id == "m0")
    #expect(view.blocks == reader.shown)
  }

  @Test("A message being written changes the last block alone, at the end")
  func streaming() async {
    var entries = Self.messages(10)
    let model = Self.model(entries)
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(model)
    let before = view.changes.count

    entries[9] = ConversationEntry(id: "m9", content: .agentText("Answer 9, longer now"))
    model.apply(Self.snapshot(entries, revision: 2))
    await settle { view.changes.count > before }

    #expect(
      view.changes.last
        == ConversationTextChange(range: 9..<10, blocks: [view.blocks[9]], kind: .end))
    #expect(view.blocks[9].text.contains("longer now"))

    entries.append(ConversationEntry(id: "m10", content: .agentText("A new one")))
    model.apply(Self.snapshot(entries, revision: 3))
    await settle { view.blocks.count == 11 }

    #expect(view.changes.last?.range == 10..<10)
    #expect(view.changes.last?.kind == .end)
    #expect(view.blocks == reader.shown)
  }

  @Test("A click on a tool's title unfolds it in the model, and only its block is written again")
  func fold() async throws {
    let entries =
      Self.messages(4) + [
        ConversationEntry(
          id: "t",
          content: .tool(
            ToolCall(
              callID: "t", kind: .shell, state: .succeeded,
              parameters: [ToolParameter(.command, "ls")], output: ToolOutput(text: "a")))),
        ConversationEntry(id: "after", content: .agentText("Done.")),
      ]
    let model = Self.model(entries)
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(model)
    let tool = try #require(view.blocks.firstIndex { $0.id == "t" })
    let action = try #require(view.blocks[tool].paragraphs[0].spans[0].action)

    #expect(action == .fold(ConversationFold(.toggle("t"), expands: true)))
    reader.perform(action)
    await settle { view.changes.count > 1 }

    #expect(model.isExpanded(id: "t", default: false))
    #expect(view.changes.last?.range == tool..<(tool + 1))
    #expect(view.changes.last?.kind == .middle)
    #expect(view.blocks[tool].paragraphs.contains { $0.text == "a" })
  }

  @Test("Links open only web and mail addresses; files are revealed, in the session's folder")
  func links() {
    let reader = ConversationReader()
    var opened: [URL] = []
    var revealed: [String] = []
    reader.openURL = { opened.append($0) }
    reader.reveal = { revealed.append($0) }
    let drives = ConversationFileLink.usesDrivePaths
    reader.show(nil, workingDirectory: drives ? #"C:\work"# : "/work")

    reader.perform(.open(URL(string: "https://example.com")!))
    reader.perform(.open(URL(string: "file:///etc/passwd")!))
    reader.perform(.open(URL(string: SessionLink.address(of: SessionID()))!))
    reader.perform(.reveal("Sources/App.swift:42"))
    reader.perform(.reveal("x\" C:/evil.exe"))

    #expect(opened == [URL(string: "https://example.com")!])
    #expect(revealed == [drives ? #"C:\work\Sources\App.swift"# : "/work/Sources/App.swift"])
  }

  @Test("Another conversation replaces the page: the view opens it on its end")
  func replaced() {
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(Self.model(Self.messages(3)))
    reader.show(Self.model(Self.messages(5)))

    #expect(view.changes.map(\.kind) == [.replaced, .replaced])
    #expect(view.blocks == reader.shown)
  }

  @Test("The setting that unfolds edits writes the edits shown again")
  func unfoldEditsSetting() async throws {
    let edit = ToolCall(
      callID: "t", kind: .edit, state: .succeeded,
      parameters: [ToolParameter(.path, "/tmp/App.swift")],
      changes: [
        FileDiff(
          path: "/tmp/App.swift", kind: .modified,
          hunks: [
            DiffHunk(
              oldStart: 1, newStart: 1,
              lines: [DiffLine(kind: .added, text: "c", oldNumber: nil, newNumber: 1)])
          ])
      ],
      facts: ToolFacts(addedLines: 1, removedLines: 0))
    let model = Self.model(
      Self.messages(2) + [ConversationEntry(id: "t", content: .tool(edit))])
    model.appearance.expandsEdits = false
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(model)
    let tool = try #require(view.blocks.firstIndex { $0.id == "t" })
    let folded = view.blocks[tool].paragraphs.count

    model.appearance.expandsEdits = true
    await settle { view.blocks[tool].paragraphs.count != folded }

    #expect(view.blocks[tool].paragraphs.count > folded)
    #expect(view.changes.last?.range == tool..<(tool + 1))
  }

  @Test("Any part of the conversation can be shown, with a line for what is before and after it")
  func anyPart() async {
    var entries = Self.messages(500)
    let model = Self.model(entries)
    let view = TextView()
    let reader = ConversationReader(pageSize: 60)
    reader.view = view
    reader.show(model)

    reader.show(blocks: 100..<130)

    #expect(view.changes.last?.kind == .jumped)
    #expect(view.blocks.map(\.id) == ["earlier"] + (100..<130).map { "m\($0)" } + ["later"])
    #expect(view.blocks.last?.paragraphs.first?.spans.first?.action == .showLater)
    #expect(view.blocks == reader.shown)
    #expect(reader.shownRange == 100..<130)

    // What arrives at the end is not in the page: only the count of what follows changes.
    entries.append(ConversationEntry(id: "new", content: .agentText("New")))
    model.apply(Self.snapshot(entries, revision: 2))
    await settle { view.changes.last?.kind == .later }
    #expect(view.changes.last?.kind == .later)
    #expect(view.changes.last?.blocks.map(\.id) == ["later"])
    #expect(reader.shownRange == 100..<130)

    reader.perform(.showLater)
    #expect(view.changes.last?.kind == .later)
    #expect(reader.shownRange == 100..<190)

    reader.showEnd()
    #expect(view.changes.last?.kind == .jumped)
    #expect(view.blocks.last?.id == "new")
    #expect(reader.endShown == nil)
    #expect(reader.shownRange == 441..<501)
  }

  @Test("A page brought to the last messages follows the end again")
  func laterToTheEnd() async {
    var entries = Self.messages(100)
    let model = Self.model(entries)
    let view = TextView()
    let reader = ConversationReader(pageSize: 60)
    reader.view = view
    reader.show(model)
    reader.show(blocks: 0..<50)

    reader.perform(.showLater)
    #expect(reader.endShown == nil)
    #expect(view.blocks.last?.id == "m99")

    entries.append(ConversationEntry(id: "new", content: .agentText("New")))
    model.apply(Self.snapshot(entries, revision: 2))
    await settle { view.blocks.last?.id == "new" }
    #expect(view.changes.last?.kind == .end)
  }

  @Test("A page in the middle stays on its messages when those before it are fewer")
  func keepsPlace() async {
    let entries = Self.messages(200)
    let model = Self.model(entries)
    let view = TextView()
    let reader = ConversationReader(pageSize: 60)
    reader.view = view
    reader.show(model)
    reader.show(blocks: 80..<100)

    model.apply(Self.snapshot(Array(entries[10...]), revision: 2))
    await settle { reader.shownRange == 70..<90 }
    #expect(reader.shownRange == 70..<90)
    #expect(view.blocks.dropFirst().first?.id == "m80")
    #expect(view.blocks.dropLast().last?.id == "m99")
    // Another page asked for is not taken for a change of the messages.
    reader.showEarlier()
    #expect(reader.shownRange == 10..<90)
  }

  @Test("A bookmark set from the page writes its block again, alone; none without the overview")
  func bookmarks() async {
    let model = Self.model(Self.messages(4))
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(model)
    #expect(view.blocks.map(\.mark) == [.offered, .offered, .offered, .offered])

    reader.perform(.toggleBookmark("m1"))
    await settle { view.changes.count == 2 }
    #expect(view.changes.last?.range == 1..<2)
    #expect(view.blocks.map(\.mark) == [.offered, .set, .offered, .offered])
    #expect(view.blocks[1].marked == [0])

    // Taken away, it leaves nothing for a click to find.
    reader.perform(.toggleBookmark("m1"))
    await settle { view.blocks[1].mark == .offered }
    #expect(view.blocks[1].marked.isEmpty)
    reader.perform(.toggleBookmark("m1"))
    await settle { view.blocks[1].mark == .set }

    let shown = view.blocks
    model.appearance.showsOverview = false
    await settle { view.blocks[1].mark == nil }
    #expect(view.blocks.allSatisfy { $0.mark == nil })
    // Their text is as it was: a view has no reason to write it again.
    #expect(view.changes.last?.keepsText(of: shown) == true)
    // Kept, and not changed while they are hidden.
    reader.perform(.toggleBookmark("m1"))
    #expect(!model.bookmarks.isEmpty)
  }

  @Test("The replacement between two pages keeps what they share at both ends")
  func change() {
    func block(_ id: String, _ text: String = "x") -> ConversationTextBlock {
      ConversationTextBlock(
        id: id, paragraphs: [ConversationParagraph(spans: [ConversationSpan(text)])])
    }
    let page = [block("a"), block("b"), block("c")]

    #expect(ConversationTextChange.between(page, page) == nil)
    #expect(
      ConversationTextChange.between(page, page + [block("d")])
        == ConversationTextChange(range: 3..<3, blocks: [block("d")], kind: .end))
    #expect(
      ConversationTextChange.between(page, [block("z")] + page)
        == ConversationTextChange(range: 0..<0, blocks: [block("z")], kind: .start))
    #expect(
      ConversationTextChange.between(page, [block("a"), block("b", "y"), block("c")])
        == ConversationTextChange(range: 1..<2, blocks: [block("b", "y")], kind: .middle))
    #expect(ConversationTextChange.between([], page)?.range == 0..<0)

    var marked = page
    marked[1].mark = .set
    #expect(ConversationTextChange.between(page, marked)?.keepsText(of: page) == true)
    marked[1].paragraphs = block("b", "y").paragraphs
    #expect(ConversationTextChange.between(page, marked)?.keepsText(of: page) == false)
    #expect(
      ConversationTextChange.between(page, page + [block("d")])?.keepsText(of: page) == false)
    #expect(ConversationTextChange.between(page, [page[0]])?.keepsText(of: page) == false)
  }

  @Test("The first message of a day is under its name, and earlier ones change nothing (#913)")
  func days() {
    let today = Date.now
    let entries = (0..<4).map { index in
      ConversationEntry(
        id: "m\(index)", date: today.addingTimeInterval(index < 2 ? -3 * 86_400 : 0),
        content: index.isMultiple(of: 2)
          ? .userPrompt("Question", attachments: []) : .agentText("Answer"))
    }
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(Self.model(entries))
    #expect(view.blocks.map(\.headCount) == [1, 0, 1, 0])
  }

  @Test("A command is run in the session once, as typed, and held while the agent works (#913)")
  func runsCommand() async {
    final class Terminal: @unchecked Sendable { var written: [[UInt8]] = [] }
    let terminal = Terminal()
    let model = Self.model([
      ConversationEntry(id: "a", content: .agentText("```\n! gcloud auth login\n```"))
    ])
    model.write = { terminal.written.append($0) }
    model.processRunning = { true }
    model.promptFormat = AgentPromptFormat(
      submitDelay: .zero, shellEntry: ShellEntry(switchDelay: .zero, chunkDelay: .zero))
    model.draft = "half a thought"
    let view = TextView()
    let reader = ConversationReader()
    reader.view = view
    reader.show(model)
    #expect(view.blocks.first?.canRun == true)

    model.activity = .working
    await settle { view.blocks.first?.canRun == false }
    #expect(view.blocks.first?.canRun == false)
    reader.perform(.runCommand("! gcloud auth login"))
    await settle { false }
    #expect(terminal.written.isEmpty)

    model.activity = .idle
    await settle { view.blocks.first?.canRun == true }
    // What the block could not show whole is not run, whoever asks.
    reader.perform(.runCommand("! ls\n! rm x"))
    reader.perform(.runCommand("ls"))
    reader.perform(.runCommand("! gcloud auth login"))
    await settle { terminal.written.count == 3 }
    #expect(terminal.written == [Array("!".utf8), Array("gcloud auth login".utf8), [0x0D]])
    await settle { model.draft == "half a thought" }
    #expect(model.draft == "half a thought")

    model.promptFormat.shellEntry = nil
    await settle { view.blocks.first?.canRun == nil }
    #expect(view.blocks.first?.canRun == nil)
  }
}
