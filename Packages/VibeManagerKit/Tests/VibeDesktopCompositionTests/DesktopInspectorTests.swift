import Foundation
import Testing
import VibeDomain
import VibeLocalizationTesting

@testable import VibeApplication
@testable import VibeDesktopComposition
@testable import VibePresentation

/// The inspector of Windows and Linux (#498): the status bar, the usage popovers and the notes, on
/// the application composed for real, over sessions a Mac wrote.
@MainActor
@Suite("The inspector outside the Mac")
struct DesktopInspectorTests {
  private struct Composed {
    let environment: DesktopEnvironment
    let data: URL
    let suite: String
    @MainActor var model: AppModel { environment.appModel }

    func cleanUp() {
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  /// The fixture's sessions in a data folder of their own, or the folder of an earlier launch.
  private static func compose(relaunching previous: Composed? = nil) async throws -> Composed {
    let data =
      previous?.data
      ?? FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeInspector-\(UUID().uuidString)", isDirectory: true)
    let suite = previous?.suite ?? "polyvibe-inspector-tests-\(UUID().uuidString)"
    if previous == nil {
      try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
      let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("VibePersistenceTests/Fixtures/mac-sessions.json")
      try FileManager.default.copyItem(
        at: fixture, to: data.appendingPathComponent("sessions.json"))
    }
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
        hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite))
    await environment.appModel.load()
    return Composed(environment: environment, data: data, suite: suite)
  }

  private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<300 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  /// Every word of a line.
  private static func words(_ line: InspectorLine) -> String {
    let shown =
      switch line.kind {
      case .heading(let text), .caption(let text), .button(let text, _): text
      case .value(let label, let value): "\(label) \(value)"
      case .disclosure(let title, let summary, _, _): "\(title) \(summary ?? "")"
      case .gauge, .separator: ""
      }
    return [shown, line.help ?? "", line.spoken ?? ""].joined(separator: " ")
  }

  private static func figures(cost: Decimal?) -> SessionUsage {
    let key = UsageModelKey(providerID: "claude-code", model: "claude-opus-5-5")
    var row = UsageRow(key: .model(providerID: key.providerID, model: key.model))
    row.tokens = TokenCounts(input: 6, cacheRead: 12_000, output: 1_100)
    row.responses = 3
    row.hasReportedTokens = true
    var total = UsageRow(key: .total)
    total.tokens = row.tokens
    total.responses = 3
    total.hasReportedTokens = true
    total.runningTime = 4_000
    var figures = SessionUsage(
      total: total, models: [row], hasTranscript: true, transcriptMissingSince: nil)
    if let cost {
      figures.cost.priced = [key: cost]
      figures.cost.total = cost
    } else {
      figures.cost.unpriced = [key]
    }
    return figures
  }

  private static func values(_ lines: [InspectorLine]) -> [String: String] {
    var values: [String: String] = [:]
    for line in lines {
      if case .value(let label, let value) = line.kind { values[label] = value }
    }
    return values
  }

  // MARK: - The status bar

  @Test("The status bar shows the session on screen, and none without one")
  func statusBar() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    let inspector = SessionInspector(model: composed.model)
    let session = try #require(composed.model.sessions.first { $0.agent != nil })
    composed.model.select(session.id)
    let bar = try #require(inspector.statusBar)
    #expect(bar.sessionID == session.id)
    let agent = try #require(session.agent)
    #expect(bar.agent.title == composed.model.agentLabels.label(agent))
    // The agent, then its state: read, never pressed.
    #expect(bar.agent.items.prefix(2).map(\.kind) == [.text, .text])
    // Then what to switch to, or why it cannot be (#901): here no agent is offered.
    if composed.model.canSwitchAgent(session) {
      #expect(bar.agent.items.last?.title == "Switch To")
      #expect(
        bar.agent.items.last?.kind
          == .submenu([InspectorMenuItem("Other Settings…", .switchAgent(nil))]))
    } else {
      #expect(bar.agent.items.last?.title.contains("switched") == true)
      #expect(bar.agent.items.last?.kind == .text)
    }
    #expect(bar.usage != nil)
    // Nothing runs: no effort to change.
    #expect(bar.effort == nil)
  }

  @Test("An archived session's menu says why its agent cannot be switched (#901)")
  func archivedAgentMenu() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    let session = try #require(
      composed.model.sessions.first { $0.agent != nil && $0.status == .archived })
    composed.model.select(session.id)
    let bar = try #require(SessionInspector(model: composed.model).statusBar)
    #expect(
      bar.agent.items.last
        == InspectorMenuItem("An archived session's agent cannot be switched.", .text))
  }

  // MARK: - The usage

  @Test("A session's figures say what is missing, and never a zero")
  func missingFigures() {
    let builder = UsageLines(
      agentNames: [:], now: Date(), locale: Locale(identifier: "en_US"))
    let context = builder.context(nil, unavailability: .noResponseYet, agentName: nil)
    #expect(Self.values(context).values.allSatisfy { $0 == "—" })
    #expect(!context.contains { if case .gauge = $0.kind { true } else { false } })
    #expect(Self.values(builder.cost(nil, unavailability: nil)).values.allSatisfy { $0 == "—" })
    let unpriced = builder.cost(Self.figures(cost: nil), unavailability: nil)
    #expect(unpriced.first?.tone == .warning)
    #expect(Self.values(unpriced)["Cost"] == "Unknown price")
  }

  @Test("The context fills a gauge, critical past 80 %")
  func context() {
    let builder = UsageLines(agentNames: [:], now: Date(), locale: Locale(identifier: "en_US"))
    func gauge(_ used: Int) -> InspectorLine? {
      builder.context(
        ContextWindowUsage(
          usedTokens: used, windowSize: 200_000, compactionThreshold: 100_000, measuredAt: Date()),
        unavailability: nil, agentName: "Codex"
      ).first { if case .gauge = $0.kind { true } else { false } }
    }
    #expect(gauge(55_000)?.kind == .gauge(0.55))
    #expect(gauge(55_000)?.tone == .primary)
    #expect(gauge(90_000)?.tone == .critical)
  }

  @Test("A coordinator's children unfold, then each one's own figures (#606)")
  func family() {
    let builder = UsageLines(
      agentNames: ["claude-code": "Claude Code"], now: Date(),
      locale: Locale(identifier: "en_US"))
    let child = SessionID()
    let family = SessionFamilyUsage(
      total: Self.figures(cost: 3),
      children: [.init(id: child, name: "Child", depth: 1, figures: Self.figures(cost: 1))])
    #expect(builder.family(family, expanded: []).count == 1)
    let unfolded = builder.family(family, expanded: ["family"])
    #expect(unfolded.count == 2)
    guard case .disclosure("Child", "≈ $1.00", false, let toggle)? = unfolded.last?.kind else {
      Issue.record("The child has no line of its own")
      return
    }
    #expect(toggle == .toggle("child-\(child)"))
    let detailed = builder.family(family, expanded: ["family", "child-\(child)"])
    #expect(detailed.contains { Self.words($0).contains("Claude Code · claude-opus-5-5: ≈ $1.00") })
  }

  @Test("The button says the context, the cost and the family's total")
  func usageLabel() {
    let english = Locale(identifier: "en_US")
    let summary = SessionUsageSummary(
      figures: Self.figures(cost: 1), percent: 55, family: Self.figures(cost: 3))
    #expect(summary.label(locale: english) == "◑ 55% · $1.00 · total $3.00")
    #expect(SessionUsageSummary(figures: nil, percent: nil).label(locale: english) == "—")
    // What a narrow bar shows of it (#857).
    #expect(summary.labelWithoutCost(locale: english) == "◑ 55%")
    #expect(summary.gauge(locale: english) == "◑")
    #expect(SessionUsageSummary(figures: nil, percent: nil).gauge(locale: english) == "—")
  }

  @Test("A folder's usage opens from its group's menu, and folds its details (#673)")
  func folder() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    let model = composed.model
    let inspector = SessionInspector(model: model)
    inspector.follow()
    if model.sidebarMode != .byFolder { model.toggleGrouping() }
    let sidebar = SidebarPresentation(model: model)
    let group = try #require(
      sidebar.lines.map(\.id).first { line in
        sidebar.menu(for: [line]).contains { $0.command == .folderUsage }
      })
    sidebar.perform(.folderUsage, on: [group])
    let folder = try #require(inspector.presentedFolder)
    #expect(await Self.eventually { model.usage?.folderUsage != nil })
    let folded = inspector.folderLines
    #expect(
      folded.contains {
        if case .disclosure(_, _, false, .toggle("about")) = $0.kind { true } else { false }
      })
    inspector.perform(.toggle("about"))
    #expect(inspector.folderLines.count > folded.count)
    inspector.folderClosed(folder)
    #expect(inspector.presentedFolder == nil)
  }

  // MARK: - The notes

  @Test("Notes typed are saved, and restored by the next launch")
  func notesRestored() async throws {
    let first = try await Self.compose()
    defer { first.cleanUp() }
    let session = try #require(first.model.sessions.first)
    first.model.select(session.id)
    let pane = NotesPane.desktop(model: first.model)
    #expect(pane.button.isEnabled)
    pane.toggle()
    let opening = try #require(pane.opening)
    #expect(!opening.isDetached)
    let editor = pane.editor(for: opening)
    #expect(await Self.eventually { editor.isEditable })
    let typed = "Décisions 👋\nhttps://example.com/a?b=1"
    // Pasted from Windows: kept with the file's line endings.
    editor.edited(typed.replacingOccurrences(of: "\n", with: "\r\n"))
    #expect(editor.text == typed)
    #expect(pane.button.hasNotes)
    // Quit right after the last keystroke: nothing waits for its pause.
    #expect(await pane.flushBeforeQuitting() == nil)
    await first.environment.shutdown(keepingAgentsRunning: false)

    let second = try await Self.compose(relaunching: first)
    second.model.select(session.id)
    let restored = NotesPane.desktop(model: second.model)
    restored.toggle()
    let again = restored.editor(for: try #require(restored.opening))
    #expect(await Self.eventually { again.text == typed })
    again.end()
  }

  @Test("The notes detach to a window of their own, which follows the selection")
  func detached() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    let model = composed.model
    try #require(model.sessions.count > 1)
    model.select(model.sessions[0].id)
    let pane = NotesPane.desktop(model: model)
    var changes = 0
    pane.onOpeningChanged { changes += 1 }
    pane.toggle()
    let popover = try #require(pane.opening)
    pane.detach()
    let window = try #require(pane.opening)
    #expect(window.isDetached)
    // The popover it replaced closes late: the window stays.
    pane.popoverClosed(popover)
    #expect(pane.opening == window)
    model.select(model.sessions[1].id)
    let next = try #require(pane.opening)
    #expect(next.sessionID == model.sessions[1].id)
    #expect(next.isDetached && !next.takesKeyboard)
    pane.windowClosed(window)
    #expect(pane.opening == next)
    pane.windowClosed(next)
    #expect(pane.opening == nil)
    #expect(changes == 4)
    // Closed by its own button, the window gives its place back to the popover.
    pane.toggle()
    #expect(pane.opening?.isDetached == false)
  }

  @Test("The links of the notes are found where they are, in UTF-16")
  func links() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    composed.model.select(try #require(composed.model.sessions.first).id)
    let pane = NotesPane.desktop(model: composed.model)
    pane.toggle()
    let editor = pane.editor(for: try #require(pane.opening))
    #expect(await Self.eventually { editor.isEditable })
    editor.edited("👋 https://example.com/x, then")
    #expect(
      editor.links() == [
        .init(
          range: NSRange(location: 3, length: 21),
          url: try #require(URL(string: "https://example.com/x")))
      ])
    editor.end()
  }

  @Test("Notes ending their lines in CR LF are read in line feeds, and not written for it")
  func carriageReturns() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    let id = try #require(composed.model.sessions.first).id
    let url = try #require(composed.model.notes.fileURL(for: id))
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let written = Data("one\r\ntwo".utf8)
    try written.write(to: url)
    composed.model.select(id)
    let pane = NotesPane.desktop(model: composed.model)
    pane.toggle()
    let editor = pane.editor(for: try #require(pane.opening))
    #expect(await Self.eventually { editor.text == "one\ntwo" })
    editor.edited("one\ntwo")
    #expect(await pane.flushBeforeQuitting() == nil)
    #expect(try Data(contentsOf: url) == written)
    editor.end()
  }

  @Test("Escape in the notes' window gives the keyboard back")
  func escape() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    composed.model.select(try #require(composed.model.sessions.first).id)
    let pane = NotesPane.desktop(model: composed.model)
    var returned = false
    pane.onLeaveWindow { returned = true }
    pane.toggle()
    pane.detach()
    pane.windowIsActive(true)
    pane.leave()
    #expect(returned)
    #expect(pane.opening?.isDetached == true)
  }

  @Test("Notes that could not be written are asked about before quitting")
  func unsaved() async throws {
    let composed = try await Self.compose()
    defer { composed.cleanUp() }
    composed.model.select(try #require(composed.model.sessions.first).id)
    let pane = NotesPane.desktop(model: composed.model)
    pane.toggle()
    let editor = pane.editor(for: try #require(pane.opening))
    #expect(await Self.eventually { editor.isEditable })
    // The folder of the notes is a file: nothing can be written in it.
    let url = try #require(composed.model.notes.fileURL(for: editor.sessionID))
    let folder = url.deletingLastPathComponent()
    try? FileManager.default.removeItem(at: folder)
    try Data().write(to: folder)
    editor.edited("lost?")
    let question = await pane.flushBeforeQuitting()
    #expect(question != nil)
    #expect(editor.header.lines.contains { $0.kind == .button("Copy Notes", .copyNotes) })
    editor.end()
  }

  // MARK: - The words

  #if !canImport(Darwin)
    @Test("Nothing the inspector says names the Mac or the Finder")
    func words() {
      let builder = UsageLines(agentNames: [:], now: Date())
      let lines =
        builder.context(nil, unavailability: nil, agentName: nil)
        + builder.cost(Self.figures(cost: 1), unavailability: nil)
        + builder.runs(Self.figures(cost: 1), recordedSince: Date())
        + builder.tokens(Self.figures(cost: 1), unavailability: nil)
        + builder.sources(pricesFetchedAt: Date())
      for line in lines {
        let said = Self.words(line)
        #expect(!said.contains("Mac") && !said.contains("Finder"), "\(said)")
      }
    }
  #endif

  @Test("The sentences that name the Mac have a twin in every language")
  func twins() {
    for language in ["fr", "de", "ja", "ar"] {
      let said = Localization.string(
        "Usage is recorded on this computer only. Only the public lists of prices and exchange rates are downloaded.",
        module: "VibePresentation", in: language)
      #expect(!said.contains("Mac") && !said.contains("computer only"), "\(said)")
    }
  }
}
