#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeBrowser
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  /// The agents' tools of the web view for the interface proof (#507): `POLYVIBE_WEB_AGENT=<folder>`
  /// has the window start a session on the stand-in agent of `Scripts/ci/web-agent.py`, which calls
  /// each tool through the bridge its options name, as Claude Code does. First while another session
  /// is on screen, then on its own, where what it asks is answered here as the user would.
  /// `POLYVIBE_WEB_REPORT` receives what the window showed. Nothing happens without the variables.
  @MainActor
  final class WebAgentProof {
    private struct Question: Encodable {
      var text: String
      var detail: String
      var offersAlways: Bool
      var answer: String
    }

    private struct Content: Encodable {
      /// What is waited for from outside: a screenshot taken.
      var waiting: String?
      /// The session on screen stayed the other one while the agent worked in its own.
      var stayedHidden = false
      /// The row of the agent's session said that a page was opened there.
      var wasMarked = false
      var questions: [Question] = []
      var trace: [String] = []
      var readableSites: [String] = []
      var grants: [String] = []
      var settings: [String] = []
      var problems: [String] = []
      var done = false
    }

    private let folder: URL
    private let report: URL
    private var content = Content()

    init?(environment: [String: String]) {
      guard let folder = environment["POLYVIBE_WEB_AGENT"], !folder.isEmpty,
        let report = environment["POLYVIBE_WEB_REPORT"], !report.isEmpty
      else { return nil }
      self.folder = URL(fileURLWithPath: folder, isDirectory: true)
      self.report = URL(fileURLWithPath: report)
    }

    func run(panel: WebPanel) {
      Task {
        await drive(panel.desktop)
        content.waiting = nil
        content.done = true
        write()
      }
    }

    private func drive(_ desktop: DesktopWebPanel) async {
      let model = desktop.model
      guard let other = model.sessions.first(where: { $0.status != .archived })?.id else {
        return fail("a session to show meanwhile")
      }
      guard let id = await createSession(model) else { return }
      model.select(other)

      // Its session is in no window: the agent opens a page there and uses each tool.
      say("hidden")
      let browser = desktop.workspace.browser(for: id)
      var stayed = true
      await until("the agent's work out of sight", seconds: 120) {
        stayed = stayed && model.selectedSessionID == other
        content.wasMarked = content.wasMarked || browser.hasUnseenAgentPage
        return isWritten("hidden-done")
      }
      content.stayedHidden = stayed

      // On screen, on a site away from this computer: what it asks is answered as it comes.
      model.select(id)
      await until("the web view on screen") { desktop.content.isShown }
      say("shown")
      let answers: [(name: String, answer: BrowserPermissionAnswer)] = [
        ("allowOnce", .allowOnce), ("deny", .deny), ("always", .alwaysAllow),
      ]
      for (index, planned) in answers.enumerated() {
        guard
          await until("question \(index + 1)", seconds: 60, { desktop.content.question != nil }),
          let question = desktop.content.question
        else { return }
        content.questions.append(
          Question(
            text: question.text, detail: question.detail, offersAlways: question.always != nil,
            answer: planned.name))
        content.waiting = "question-\(index + 1)"
        write()
        try? await Task.sleep(for: .seconds(2))
        content.waiting = nil
        desktop.answer(question.id, with: planned.answer)
      }
      await until("the agent's work on screen", seconds: 60) { isWritten("shown-done") }

      // What the user sees of it: the trace over the page, and the tabs it opened.
      if !desktop.content.showsTabs { desktop.perform(.toggleTabs) }
      desktop.perform(.toggleTrace)
      let trace = desktop.content.trace
      content.trace = trace?.lines.map { "\($0.tool) | \($0.target) | \($0.decision)" } ?? []
      content.readableSites = trace?.sites.map(\.id) ?? []
      content.grants = desktop.workspace.grants.sorted()
      content.settings = SettingsForm.sections(of: .webView, model: model)
        .flatMap(\.texts).map(\.string)
      content.waiting = "trace"
      write()
      try? await Task.sleep(for: .seconds(3))
      // The next launch on the same data starts without the site.
      for site in content.grants { desktop.workspace.revokeGrant(site) }
    }

    /// A session on the stand-in, as the new session's panel makes it.
    private func createSession(_ model: AppModel) async -> SessionID? {
      model.beginNewSession()
      guard
        await until(
          "the agents are found", seconds: 60,
          {
            model.newSessionModel?.agents.isEmpty == false
          }), let draft = model.newSessionModel
      else { return nil }
      await draft.folderChosen(folder.appendingPathComponent("project").path)
      draft.draft.name = "Agent"
      draft.draftChanged()
      if draft.draft.providerID != "claude-code" { await draft.select(agent: "claude-code") }
      guard await until("the session may be created", { draft.canSubmit }) else { return nil }
      model.sendNewSession(launching: true)
      await until("the session is created", seconds: 30) {
        model.sessions.contains { $0.name == "Agent" }
      }
      guard let id = model.sessions.first(where: { $0.name == "Agent" })?.id else { return nil }
      guard await until("the agent has started", seconds: 60, { isWritten("started") }) else {
        return nil
      }
      return id
    }

    /// Tells the stand-in to go on, by a file it waits for.
    private func say(_ step: String) {
      try? Data().write(to: folder.appendingPathComponent(step))
    }

    private func isWritten(_ name: String) -> Bool {
      FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    private func fail(_ what: String) {
      content.problems.append(what)
      write()
    }

    @discardableResult
    private func until(
      _ what: String, seconds: Double = 15, _ condition: @MainActor () -> Bool
    ) async -> Bool {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(seconds)
      while !condition() {
        guard clock.now < deadline else {
          fail("not in time: \(what)")
          return false
        }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return true
    }

    private func write() {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      guard let data = try? encoder.encode(content) else { return }
      ProofReport.write(data, step: content.waiting ?? "web", to: report)
    }
  }
#endif
