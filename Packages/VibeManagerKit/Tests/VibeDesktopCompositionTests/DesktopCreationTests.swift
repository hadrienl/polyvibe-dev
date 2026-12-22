import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeDomain

@testable import VibeDesktopComposition
@testable import VibePresentation

/// Creating a session, finding it and answering its agent on Windows and Linux (#497), on the
/// application composed for real: the views only draw these values and call these commands.
@MainActor
@Suite("Creating, finding and answering outside the Mac", .serialized, .timeLimit(.minutes(3)))
struct DesktopCreationTests {
  private final class Workspace {
    let root: URL
    let folder: URL
    let suite = "polyvibe-creation-tests-\(UUID().uuidString)"
    let environment: DesktopEnvironment

    @MainActor
    init(sessions: Int = 0) throws {
      root = FileManager.default.temporaryDirectory
        .appendingPathComponent("VibeCreation-\(UUID().uuidString)", isDirectory: true)
      let data = root.appendingPathComponent("data", isDirectory: true)
      folder = root.appendingPathComponent("My project", isDirectory: true)
      for directory in [data, folder] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
      if sessions > 0 { try Self.store(count: sessions, in: data) }
      var variables = ProcessInfo.processInfo.environment
      variables["VIBE_DATA_DIRECTORY"] = data.path
      variables["VIBE_TERMINAL_HOST"] = "off"
      variables["VIBE_ENABLE_MOCK_AGENT"] = "only"
      variables["VIBE_MOCK_BEHAVIOUR"] = "--hold"
      environment = DesktopEnvironment(
        configuration: DesktopEnvironment.Configuration(
          environment: variables, hostLaunch: .none, defaultsSuite: suite))
    }

    /// Sessions made from the one a Mac wrote, all closed and in progress.
    private static func store(count: Int, in data: URL) throws {
      let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("VibePersistenceTests/Fixtures/mac-sessions.json")
      guard
        var document = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture))
          as? [String: Any],
        let stored = document["sessions"] as? [[String: Any]], stored.count > 1
      else { throw CocoaError(.fileReadCorruptFile) }
      let template = stored[1]
      document["sessions"] = (0..<count).map { index -> [String: Any] in
        var session = template
        session["id"] = UUID().uuidString
        session["name"] = "Session \(index + 1)"
        session["rank"] = index
        session["taskStatus"] = "doing"
        var lifecycle = template["lifecycle"] as? [String: Any] ?? [:]
        lifecycle["status"] = "closed"
        lifecycle["closedAt"] = lifecycle["updatedAt"]
        session["lifecycle"] = lifecycle
        session.removeValue(forKey: "statusHistory")
        return session
      }
      try JSONSerialization.data(withJSONObject: document)
        .write(to: data.appendingPathComponent("sessions.json"))
    }

    @MainActor
    func tearDown() async {
      await environment.shutdown(keepingAgentsRunning: false)
      try? FileManager.default.removeItem(at: root)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  /// A minute at most: on Windows the bundled agent is a PowerShell script, which took over twenty
  /// seconds to start on a busy machine of the CI.
  private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(25))
    }
    return condition()
  }

  /// The form filled as the window fills it, and sent.
  private func create(_ name: String, in workspace: Workspace) async throws -> SessionID {
    let model = workspace.environment.appModel
    model.beginNewSession()
    #expect(await eventually { model.newSessionModel?.agents.isEmpty == false })
    let draft = try #require(model.newSessionModel)
    await draft.folderChosen(workspace.folder.path)
    draft.draft.name = name
    draft.draftChanged()
    if draft.draft.providerID != "mock" { await draft.select(agent: "mock") }
    let form = NewSessionForm(draft, themes: model.conversations.themes)
    #expect(form.name == name)
    #expect(form.folder == workspace.folder.path)
    #expect(form.summary == "My project · Mock Agent")
    #expect(form.agents.first { $0.isSelected }?.id == "mock")
    #expect(form.canSubmit, "\(form.status ?? "")")
    model.sendNewSession(launching: true)
    #expect(await eventually { model.sessions.contains { $0.name == name } })
    return try #require(model.sessions.first { $0.name == name }?.id)
  }

  @Test("A session is created from a real folder, found, and its agent answered")
  func wholeFlow() async throws {
    let workspace = try Workspace()
    let environment = workspace.environment
    let model = environment.appModel
    await model.load()
    let sidebar = SidebarPresentation(model: model)
    let requests = RequestPalettePresentation(model: model)

    let background = try await create("Background", in: workspace)
    #expect(await eventually { environment.launcher.isRunning(background) })
    let front = try await create("Front", in: workspace)
    #expect(await eventually { model.selectedSessionID == front && model.creationRow == nil })
    #expect(sidebar.lines.compactMap(\.id.sessionID).contains(background))
    let stored = try #require(model.sessions.first { $0.id == background })
    #expect(stored.repositories.first?.path == workspace.folder.path)

    // Found by what is typed.
    model.presentQuickOpen()
    model.typeQuickOpen("backgr")
    #expect(await eventually { QuickOpenForm(model).rows.map(\.sessionID) == [background] })
    model.closeQuickOpen()

    // Its agent asks, in the background.
    #expect(await eventually { model.activity(for: background)?.source == .structured })
    let payload =
      #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make release"}}"#
    let line = Array("event:PermissionRequest \(payload)\r".utf8)
    #expect(await environment.launcher.writeAnswer(line, to: background))
    #expect(await eventually { requests.cards.first?.answers.isEmpty == false })
    let card = try #require(requests.cards.first)
    #expect(card.id.sessionID == background)
    #expect(card.sessionName == "Background")
    #expect(card.subject == "make release")
    let allow = try #require(card.answers.first { $0.answer == .allowOnce })
    requests.send(allow.answer, to: card.id)
    #expect(await eventually { requests.cards.isEmpty })
    // The card goes with the agent's next event, which may come before the answer is accounted for.
    #expect(await eventually { model.requestOutcome?.outcome == .sent })
    #expect(requests.outcome?.text.isEmpty == false)
    // Answered from the palette: the session on screen did not change.
    #expect(model.selectedSessionID == front)
    await workspace.tearDown()
  }

  @Test(
    "The floating panel shows a command whole above its answers, for the request it was drawn for")
  func floatingPanel() async throws {
    let workspace = try Workspace()
    let environment = workspace.environment
    let model = environment.appModel
    await model.load()
    let panel = try #require(model.floatingPanel)
    #expect(!panel.isEnabled)
    panel.isEnabled = true
    defer { panel.isEnabled = false }
    let requests = RequestPalettePresentation(model: model)
    #expect(FloatingPanelForm(requests, panel: panel).request == nil)

    let id = try await create("Asks", in: workspace)
    #expect(await eventually { model.activity(for: id)?.source == .structured })
    let command = "echo " + String(repeating: "a", count: 600) + " && rm -rf end"
    let payload =
      #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#
    #expect(
      await environment.launcher.writeAnswer(
        Array("event:PermissionRequest \(payload)\r".utf8), to: id))
    #expect(await eventually { FloatingPanelForm(requests, panel: panel).request != nil })
    let form = FloatingPanelForm(requests, panel: panel)
    let whole = form.elements.firstIndex {
      if case .line(let line) = $0 { line.text == command } else { false }
    }
    let allow = form.elements.firstIndex {
      if case .button(let button) = $0 { button.action == .answer(.allowOnce) } else { false }
    }
    #expect(try #require(whole) < (try #require(allow)))
    requests.perform(.answer(.allowOnce), on: form.request)
    #expect(await eventually { model.requestOutcome?.outcome == .sent })
    await workspace.tearDown()
  }

  @Test("A draft is a line of the sidebar, selected, left and found again, then discarded")
  func draftLine() async throws {
    let workspace = try Workspace(sessions: 3)
    let model = workspace.environment.appModel
    await model.load()
    let sidebar = SidebarPresentation(model: model)
    model.beginNewSession()
    let draft = try #require(model.newSessionModel)
    draft.draft.name = "Kept"
    draft.draftChanged()
    let line = SidebarLineID(draft: draft)
    #expect(SidebarLineID(token: line.token) == line)
    #expect(sidebar.lines.first?.id == line)
    #expect(sidebar.selection == [line])
    if case .draft(let row) = sidebar.lines.first?.content {
      #expect(row.name == "Kept")
    } else {
      Issue.record("The first line is not the draft.")
    }

    let session = try #require(sidebar.lines.compactMap(\.id.sessionID).first)
    sidebar.select([.session(session)], byKeyboard: false)
    #expect(!model.isPresentingNewSession)
    #expect(sidebar.selection == [.session(session)])
    #expect(sidebar.lines.first?.id == line)

    // An arrow key shows it and leaves the keyboard in the list: Enter would send it.
    let asked = model.newSessionFocusRequest
    sidebar.select([line], byKeyboard: true)
    #expect(model.isPresentingNewSession)
    #expect(model.newSessionFocusRequest == asked)
    sidebar.select([.session(session)], byKeyboard: true)

    sidebar.select([line], byKeyboard: false)
    #expect(model.newSessionFocusRequest == asked + 1)
    #expect(model.isPresentingNewSession)
    #expect(model.newSessionModel === draft)

    model.discardNewSessionDraft()
    #expect(!model.isPresentingNewSession)
    #expect(!sidebar.lines.contains { $0.id == line })
    await workspace.tearDown()
  }

  @Test("New Session in This Folder opens the draft on the group's folder")
  func inFolder() async throws {
    let workspace = try Workspace()
    let model = workspace.environment.appModel
    await model.load()
    let id = try await create("First", in: workspace)
    #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
    if model.sidebarMode != .byFolder { model.toggleGrouping() }
    let sidebar = SidebarPresentation(model: model)
    let group = try #require(
      sidebar.lines.first {
        if case .group = $0.content { return true }
        return false
      })
    let item = try #require(
      sidebar.menu(for: [group.id]).first { $0.command == .newSession })
    #expect(item.isEnabled)
    sidebar.perform(.newSession, on: [group.id])
    // The group's folder is the one the disk gives: on Windows `C:\Users\RUNNER~1` is written in
    // full there.
    let folder = CanonicalPath.of(workspace.folder.path)
    #expect(
      await eventually {
        model.newSessionModel?.draft.workingDirectoryPath.map(CanonicalPath.of) == folder
      })
    #expect(model.isPresentingNewSession)
    await workspace.tearDown()
  }

  @Test("Open Quickly answers over 500 sessions in under 100 ms, ten rows at a time")
  func quickOpen() async throws {
    let workspace = try Workspace(sessions: 500)
    let model = workspace.environment.appModel
    await model.load()
    #expect(model.sessions.count == 500)
    model.presentQuickOpen()
    #expect(await eventually { !QuickOpenForm(model).rows.isEmpty })

    // Typed a letter at a time, as a person does; each answer is waited for.
    var times: [Duration] = []
    for text in ["S", "Se", "Session 4", "Session 42", "Session 499", "nothing like it"] {
      let started = ContinuousClock.now
      model.typeQuickOpen(text)
      while model.quickOpen.answer?.query.text != text {
        #expect(ContinuousClock.now - started < .seconds(10))
        if ContinuousClock.now - started >= .seconds(10) { break }
        await Task.yield()
      }
      let form = QuickOpenForm(model)
      times.append(ContinuousClock.now - started)
      #expect(form.rows.count <= QuickOpenForm.visibleRows)
    }
    #expect(times.allSatisfy { $0 < .milliseconds(100) }, "\(times)")
    #expect(QuickOpenForm(model).notice != nil)

    // The rows follow the selection to the end and back.
    model.typeQuickOpen("Session")
    #expect(await eventually { model.quickOpen.answer?.query.text == "Session" })
    let count = model.quickOpen.results.count
    for _ in 0..<(count / QuickOpenForm.page + 1) { model.moveQuickOpen(by: QuickOpenForm.page) }
    #expect(QuickOpenForm(model).rows.last?.isSelected == true)
    model.moveQuickOpen(by: -count)
    #expect(QuickOpenForm(model).rows.first?.isSelected == true)
    let chosen = try #require(QuickOpenForm(model).rows.first?.sessionID)
    model.openQuickOpenSelection()
    #expect(!model.quickOpen.isPresented)
    #expect(model.selectedSessionID == chosen)
    await workspace.tearDown()
  }

  @Test("The switch of agent, from the session's menu to the new agent")
  func switchAgent() async throws {
    let workspace = try Workspace()
    let model = workspace.environment.appModel
    await model.load()
    let id = try await create("Moved", in: workspace)
    #expect(await eventually { workspace.environment.launcher.isRunning(id) })
    #expect(await eventually { model.creationRow == nil })
    let sidebar = SidebarPresentation(model: model)
    #expect(sidebar.menu(for: [.session(id)]).contains { $0.command == .switchAgent })
    sidebar.perform(.switchAgent, on: [.session(id)])
    let pending = try #require(model.pendingSwitch)
    #expect(await eventually { AgentSwitchForm(pending).agents.count == 2 })
    #expect(!AgentSwitchForm(pending).canSwitch)
    await pending.select(agent: "mock-b")
    #expect(await eventually { AgentSwitchForm(pending).canSwitch })
    let form = AgentSwitchForm(pending)
    #expect(form.stopWarning != nil)
    #expect(form.agents.first { $0.isSelected }?.id == "mock-b")
    #expect(form.summary?.text.isEmpty == false || form.selectedContext == "history")
    // WinUI's field gives the lines back ending in "\r": the summary is not edited for that.
    let generated = pending.summaryText
    pending.summaryText = generated.replacingOccurrences(of: "\n", with: "\r")
    #expect(!pending.isSummaryEdited)
    #expect(pending.summaryToSend == generated)
    pending.summaryText = "One\rTwo"
    #expect(pending.isSummaryEdited)
    #expect(pending.summaryToSend == "One\nTwo")
    pending.summaryText = generated
    await model.confirmAgentSwitch()
    #expect(model.pendingSwitch == nil)
    #expect(FailureNotice(model) == nil)
    #expect(
      await eventually { model.sessions.first { $0.id == id }?.agent?.providerID == "mock-b" })
    await workspace.tearDown()
  }
}
