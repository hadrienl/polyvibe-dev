import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeDesktopComposition

/// What the window asks, and what it shows over a session (#493, #494), on the application composed
/// for real.
@MainActor
@Suite("The window's questions and stages outside the Mac", .timeLimit(.minutes(2)))
struct WindowQuestionsTests {
  private func wait(_ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(25)
    while !condition() {
      try #require(clock.now < deadline)
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @Test("Closing or archiving a session at work asks first, with the Mac's answers")
  func working() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let workspace = root.appendingPathComponent("workspace")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var variables = ProcessInfo.processInfo.environment
    variables.removeValue(forKey: "VIBE_AGENT_ACTIVITY_LOG")
    variables["VIBE_DATA_DIRECTORY"] = root.appendingPathComponent("data").path
    variables["VIBE_MOCK_TRANSCRIPT_DIRECTORY"] = root.appendingPathComponent("transcripts").path
    let suite = "polyvibe-questions-tests-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let provider = MockAgentProvider(
      environment: variables, behaviour: ["--approve-for-me", "--hold"])
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: variables, hostLaunch: .none, providers: { _ in [provider] },
        defaultsSuite: suite))
    let app = environment.appModel
    await app.load()
    do {
      app.beginNewSession()
      let sheet = try #require(app.newSessionModel)
      await sheet.load()
      await sheet.refreshAgents(forceRefresh: false)
      await sheet.select(agent: "mock")
      sheet.draft.name = "Questions"
      sheet.draft.initialPrompt = "Start"
      await sheet.folderChosen(workspace.path)
      let submitted = await sheet.submit()
      let made = try #require(submitted, "\(sheet.issues.map(\.message))")
      await app.complete(made)
      let id = made.session.id
      let line = SidebarLineID.session(id)
      let sidebar = SidebarPresentation(model: app)
      let questions = WindowQuestions(model: app, sidebar: sidebar)
      let inspector = SessionInspector(model: app)
      app.select(id)
      try await wait { app.pane(for: id)?.status == .running }
      #expect(questions.current == nil)

      // Started in Auto, which nobody chose for this agent: said over it, until put away (#915).
      let stages = SessionStages(model: app)
      let name = id.rawValue.uuidString
      let notice = try #require(stages.sections.first)
      #expect(notice.id == "approval-\(name)")
      #expect(notice.rows.first?.buttons.last?.id == "close-approval-\(name)")
      #expect(notice.texts.allSatisfy { !$0.string.isEmpty })
      app.select(nil)
      #expect(stages.sections.isEmpty, "It is about the session shown.")
      app.select(id)
      app.beginNewSession()
      #expect(stages.sections.isEmpty, "The draft is what is on screen.")
      app.select(id)
      #expect(!app.isPresentingNewSession)
      press("close-approval-\(name)", in: notice)
      #expect(stages.sections.isEmpty)
      #expect(app.pane(for: id)?.status == .running)
      #expect(inspector.statusBar?.process.command == .close)
      #expect(inspector.statusBar?.state == nil)

      sidebar.perform(.archive, on: [line])
      try await wait { questions.current != nil }
      let archive = try #require(questions.current)
      #expect(archive.title.contains("Questions"))
      #expect(archive.answers.count == 2)
      #expect(archive.defaultAnswer == archive.cancelAnswer)
      questions.answer(archive.cancelAnswer, to: archive)
      try await wait { questions.current == nil }
      #expect(app.pane(for: id)?.status == .running, "Cancelled: nothing is stopped.")

      sidebar.perform(.close, on: [line])
      try await wait { questions.current != nil }
      let close = try #require(questions.current)
      #expect(close.id != archive.id)
      // An answer to a question no longer asked does nothing.
      questions.answer(0, to: archive)
      #expect(questions.current == close)
      questions.answer(0, to: close)
      try await wait {
        questions.current == nil
          && app.sessions.first { $0.id == id }?.status == .closed
          && app.launcher?.isRunning(id) == false
      }
      #expect(inspector.statusBar?.process.command == .restart)
      #expect(sidebar.menu(for: [line]).contains { $0.command == .restart })
      await environment.shutdown(keepingAgentsRunning: false)
    } catch {
      await environment.shutdown(keepingAgentsRunning: false)
      throw error
    }
  }

  @Test("The application's own question waits for its answer, and one over it cancels it")
  func asked() async throws {
    let (environment, sidebar, cleanUp) = try await SidebarPresentationTests.environment(count: 2)
    defer { cleanUp() }
    let questions = WindowQuestions(model: environment.appModel, sidebar: sidebar)
    #expect(await questions.leavesAgentsRunning(in: environment) == false, "Nothing to leave.")

    let quitting = WindowQuestion.quitting(hosted: 2, inProcess: 1, hasSideTerminals: true)
    #expect(quitting.answers.count == 3)
    #expect(quitting.defaultAnswer == 0)
    #expect(quitting.cancelAnswer == 2)
    #expect(quitting.dontAskAgain != nil)
    #expect(quitting.message.components(separatedBy: "\n\n").count == 3)

    let first = Task { await questions.ask(quitting) }
    try await wait { questions.current != nil }
    let shown = try #require(questions.current)
    let second = Task { await questions.ask(quitting) }
    #expect(await first.value.answer == quitting.cancelAnswer)
    try await wait { questions.current != nil && questions.current != shown }
    questions.answer(0, to: try #require(questions.current), dontAskAgain: true)
    let answer = await second.value
    #expect(answer.answer == 0)
    #expect(answer.dontAskAgain)
    #expect(questions.current == nil)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("The export of diagnostics is asked, saved where the user says, and holds no name (#905)")
  func diagnosticsExport() async throws {
    let (environment, sidebar, cleanUp) = try await SidebarPresentationTests.environment(count: 2)
    defer { cleanUp() }
    let model = environment.appModel
    let menus = DesktopMenus(model: model, surfaces: .diagnostics, openURL: { _ in })
    let item = DesktopMenusTests.flatten(menus.resolve()).first { $0.id == "export-diagnostics" }
    #expect(try #require(item).isEnabled)
    let questions = WindowQuestions(model: model, sidebar: sidebar)
    let saved = environment.dataDirectory.appendingPathComponent("export.zip")
    var offered: String?
    questions.chooseDestination = { name, chosen in
      offered = name
      chosen(saved)
    }

    menus.perform("export-diagnostics")
    try await wait { questions.current != nil }
    let files = try #require(model.diagnosticsExport).files
    let names = files.map(\.name)
    #expect(names.contains("logs/app.jsonl"))
    #expect(files.first { $0.name == "logs/app.jsonl" }?.text.contains("app.launched") == true)
    #if os(Windows)
      // Read from this computer's own log, which anybody may read.
      let errors = try #require(files.first { $0.name == "crashes/windows-errors.txt" })
      #expect(!errors.text.contains("could not be read"))
    #endif
    for name in model.sessions.map(\.name) {
      #expect(!files.contains { $0.text.contains(name) }, "\(name) is exported")
    }

    questions.answer(0, to: try #require(questions.current))
    try await wait { questions.current?.message.contains("export.zip") == true }
    #expect(offered?.hasSuffix(".zip") == true)
    #expect(model.diagnosticsExport == nil)
    #expect(try Data(contentsOf: saved).starts(with: [0x50, 0x4B, 0x03, 0x04]))
    questions.answer(0, to: try #require(questions.current))
    #expect(questions.current == nil)

    // Cancelled, nothing is asked any more, and it can be asked again.
    menus.perform("export-diagnostics")
    try await wait { questions.current != nil }
    let again = try #require(questions.current)
    questions.answer(again.cancelAnswer, to: again)
    #expect(questions.current == nil)
    #expect(model.diagnosticsExport == nil)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("A session's icon and theme are edited over it, and Cancel gives them back")
  func stages() async throws {
    let (environment, sidebar, cleanUp) = try await SidebarPresentationTests.environment(count: 2)
    defer { cleanUp() }
    let model = environment.appModel
    let stages = SessionStages(model: model)
    let line = sidebar.lines[0].id
    let id = try #require(line.sessionID)
    let original = try #require(model.sessions.first { $0.id == id })
    let before = original.appearance
    #expect(stages.sections.isEmpty)

    sidebar.perform(.changeIcon, on: [line])
    let appearance = try #require(stages.sections.first)
    #expect(appearance.id == "appearance")
    guard
      case .choice(let selected, let options, let set)? = appearance.rows
        .first(where: { $0.id == "color" })?.control
    else {
      Issue.record("No colour")
      return
    }
    let other = try #require(options.first { $0.id != selected })
    set(other.id)
    let session = try #require(model.sessions.first { $0.id == id })
    #expect(model.displayedAppearance(of: session).colorHex == other.id)
    press("cancel", in: stages.sections[0])
    #expect(stages.sections.isEmpty)
    try await wait { model.sessions.first { $0.id == id }?.appearance == before }

    sidebar.perform(.changeIcon, on: [line])
    if case .choice(_, _, let set)? = stages.sections.first?.rows
      .first(where: { $0.id == "color" })?.control
    {
      set(other.id)
    }
    press("done", in: stages.sections[0])
    try await wait { model.sessions.first { $0.id == id }?.appearance.colorHex == other.id }

    // Chosen twice with the panel open: the buttons on screen act on the one that is open.
    sidebar.perform(.changeIcon, on: [line])
    let shown = try #require(stages.sections.first)
    sidebar.perform(.changeIcon, on: [line])
    if case .choice(_, _, let set)? = shown.rows.first(where: { $0.id == "color" })?.control {
      set(selected)
    }
    stages.keepChoices(selecting: id)
    #expect(!stages.sections.isEmpty, "Still on the session edited.")
    stages.keepChoices()
    try await wait { model.sessions.first { $0.id == id }?.appearance.colorHex == selected }

    sidebar.perform(.changeTheme, on: [line])
    let theme = try #require(stages.sections.first { $0.id == "theme" })
    guard case .choice(let followed, let themes, let setTheme)? = theme.rows.first?.control else {
      Issue.record("No theme")
      return
    }
    #expect(followed.isEmpty)
    let chosen = try #require(themes.last)
    setTheme(chosen.id)
    press("done", in: try #require(stages.sections.first { $0.id == "theme" }))
    try await wait {
      stages.sections.isEmpty
        && model.sessions.first { $0.id == id }?.conversationTheme == chosen.id
    }
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("The automatic archive has its page, and a rule is made in it")
  func archiveRules() async throws {
    let (environment, sidebar, cleanUp) = try await SidebarPresentationTests.environment(
      count: 2, columns: ["done"])
    defer { cleanUp() }
    let form = environment.archiveRules
    await form.opened()
    #expect(form.sections.map(\.id) == ["head", "rules", "protections", "notice"])
    #expect(
      environment.appModel.settingsGroups(hasPermissions: false, scope: .desktop)
        .flatMap(\.pages).contains(.archiveRules))
    press("new", in: form.sections[1])
    #expect(form.sections.map(\.id) == ["head", "sheet", "foot"])
    // No agent here to translate a sentence: said, and nothing to save.
    try await wait { form.sections[1].rows.contains { $0.id == "no-agent" } }
    #expect(
      form.sections[2].rows[0].buttons.first { $0.id == "save" }?.isEnabled == false)
    press("close", in: form.sections[2])
    #expect(form.sections.count == 4)

    // From the sidebar, over the done column.
    var opened = false
    sidebar.openSettings = { opened = true }
    environment.appModel.setColumn(.done)
    #expect(sidebar.footerMenu.contains { $0.command == .archiveRules })
    sidebar.perform(.archiveRules, on: [])
    #expect(opened)
    #expect(environment.appModel.settingsPage == .archiveRules)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  private func press(_ id: String, in section: SettingsFormSection) {
    guard let button = section.rows.flatMap(\.buttons).first(where: { $0.id == id }) else {
      Issue.record("No button \(id) in \(section.id)")
      return
    }
    #expect(button.isEnabled)
    button.perform()
  }
}
