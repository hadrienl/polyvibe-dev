#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeBrowser
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  /// The screens of a session put in the window one after the other, for the screenshots a person
  /// judges (#896): asked by `screen <name>` of `CreationProof`. Its agent is the stand-in of
  /// `Scripts/ci/terminals-agent`, its pages those of `Scripts/ci/web-pages.py`; the requests are
  /// those of the mock agent.
  @MainActor
  enum LookProof {
    /// The last screen reached, and what kept the one asked from coming.
    private(set) static var shown = ""
    private(set) static var problem = ""
    private static var isBusy = false

    static func show(_ name: String) {
      guard !isBusy else { return }
      isBusy = true
      Task {
        problem = await put(name) ? "" : name
        if problem.isEmpty { shown = name }
        isBusy = false
      }
    }

    private static var terminals: TerminalsScreen { Shell.shared.terminals }
    private static var inspector: InspectorScreen { Shell.shared.inspector }
    private static var model: AppModel { terminals.model }
    private static var drawer: SessionTerminalDrawer? { model.selectedDrawer }
    private static var front: ShownTerminal? { drawer?.activeTerminalID.map(ShownTerminal.side) }
    private static var conversation: ConversationModel? {
      model.selectedSessionID.flatMap { model.conversations.existingModel(for: $0) }
    }
    private static let base = "http://127.0.0.1:8506/"

    /// An account whose figures are made up: the container and the runner are signed in to none.
    private struct Account: AgentQuotaReporting {
      let reading: AccountQuotaReading
      let quotaPageURL: URL?
      func readQuota() async -> AccountQuotaReading { reading }
    }

    /// One account far from its limit, one near it, one at it and one signed out (#920).
    private static func showQuotas() async -> Bool {
      guard let quotas = model.usage?.quotas, let button = QuotasButton.shown else { return false }
      if inspector.shown.usage { inspector.toggleUsage() }
      let now = Date()
      func windows(_ shares: [(QuotaWindow.Kind, Double)], plan: String?) -> AccountQuotaReading {
        .measured(
          AccountQuota(
            windows: shares.enumerated().map {
              QuotaWindow(
                id: "proof-\($0.offset)", kind: $0.element.0, usedFraction: $0.element.1,
                resetsAt: now.addingTimeInterval(Double($0.offset + 1) * 9_000))
            }, plan: plan, measuredAt: now))
      }
      let accounts: [(name: String, symbol: String, page: String?, reading: AccountQuotaReading)] =
        [
          // First: the total is meant to be on the screen with the others.
          ("Claude Code 2", "asterisk", nil, .unavailable(.signedOut)),
          (
            "Claude Code", "asterisk", "https://example.com/usage",
            windows([(.weekly, 0.61)], plan: "max")
          ),
          (
            "Codex", "chevron.left.forwardslash.chevron.right", "https://example.com/usage",
            windows([(.minutes(300), 0.12), (.minutes(10_080), 0.86)], plan: "plus")
          ),
          ("Antigravity", "sparkles", nil, windows([(.group("Gemini Models"), 1)], plan: nil)),
        ]
      quotas.connect(
        accounts: accounts.enumerated().map { index, account in
          (
            QuotaModel.Account(
              id: "proof-\(index)", name: account.name, symbolName: account.symbol,
              usageURL: account.page.flatMap(URL.init(string:))),
            Account(reading: account.reading, quotaPageURL: nil)
          )
        })
      if !button.isOpen { button.toggle() }
      return await until {
        button.isOpen && accounts.indices.allSatisfy { quotas.entry(for: "proof-\($0)") != nil }
      }
    }

    private static func put(_ name: String) async -> Bool {
      switch name {
      case "block":
        // First: left waiting, the panel of the stand-in is taken for a question of the agent's.
        guard
          await until({
            TerminalsProof.reopen(in: model)
            return model.selectedSessionID.map { terminals.text(of: .agent($0)) }?
              .contains("PROOF-AGENT") == true
          })
        else { return false }
        // The agent said to be at work as it starts closes the block: asked again until it stays.
        var held = 0
        return await until {
          if terminals.snapshot.value?.block != nil {
            held += 1
          } else {
            held = 0
            conversation?.expectTerminalPanel(forInitialPrompt: "/model")
          }
          return held > 15
        }
      case "session":
        await conversation?.closeTerminalPanel()
        return await until { terminals.snapshot.value?.block == nil }
      case "agent":
        model.selectedSessionID.map { model.setPresentation(.terminal, of: $0) }
        return await until { terminals.snapshot.value?.agentTerminal != nil }
      case "drawer": return await showDrawer()
      case "ended":
        front.map { terminals.type("exit 3\r", in: $0) }
        return await until { drawer?.activeTerminal?.exitStatus != nil }
      case "usage":
        if model.isDrawerShown { model.toggleDrawer() }
        inspector.toggleUsage()
        return await until { inspector.shown.usage }
      case "quotas": return await showQuotas()
      case "notes":
        if inspector.shown.usage { inspector.toggleUsage() }
        if let quotas = QuotasButton.shown, quotas.isOpen { quotas.toggle() }
        inspector.notes.toggle()
        guard await until({ inspector.shown.notes }) else { return false }
        // Again until it stays: the notes read from the disk take the place of what is typed before.
        return await until {
          guard inspector.linksForProof != 1 else { return true }
          inspector.typeForProof(
            "Before the release\n\n- read the last captures again\n- https://example.com/896\n")
          return false
        }
      case "notesWindow":
        inspector.notes.detach()
        return await until { inspector.notes.opening?.isDetached == true }
      case "aside":
        inspector.notes.attach()
        inspector.notes.toggle()
        return await showAside()
      case "asideWindow":
        aside.pane.detach()
        return await until { aside.report["detached"] as? Bool == true }
      case "webEmpty":
        aside.pane.attach()
        aside.pane.toggle()
        model.showWebView()
        return await until { Shell.shared.web?.desktop.content.isShown == true }
      case "web": return await showTabs()
      case "webQuestion":
        guard let web = Shell.shared.web, let id = model.selectedSessionID else { return false }
        if web.desktop.content.showsTabs { web.desktop.perform(.toggleTabs) }
        open("media-audio", in: id)
        return await until { web.desktop.content.question != nil }
      case "webTrace": return await showTrace()
      case "archived":
        Shell.shared.showArchivedForProof?(true)
        return Shell.shared.showArchivedForProof != nil
      case "archivedLeft":
        Shell.shared.showArchivedForProof?(false)
        return true
      case "palette", "paletteFolded", "request", "question", "panel", "panelQuestion", "menu",
        "dialog":
        return await showRequest(name)
      default: return false
      }
    }

    private static var aside: AsideScreen { Shell.shared.aside }

    /// A question answered by the stand-in, and the passage the next one is about (#921).
    private static func showAside() async -> Bool {
      guard let id = model.selectedSessionID, await until({ aside.pane.offersAside(id) }),
        let conversation = model.conversations.existingModel(for: id)
      else { return false }
      func quote(_ excerpt: String) {
        conversation.openAside?(ReplyQuote(excerpt: excerpt, author: .agent, time: "14:32"), nil)
      }
      quote("The migration can run before the release, or after it.")
      guard await until({ aside.pane.opening != nil }), let opening = aside.pane.opening else {
        return false
      }
      let editing = aside.pane.editing(for: opening)
      defer { editing.end() }
      editing.draft = "Which of the two is safer?"
      guard await until({ editing.contents.canSend }) else { return false }
      editing.send()
      guard
        await until({
          !editing.contents.isAnswering && (aside.report["messages"] as? [String])?.count == 2
        })
      else { return false }
      quote("Both keep the old column for a week.")
      return await until { aside.report["quote"] as? String != "" }
    }

    /// Three terminals, one of them named, the first in front with what a command wrote.
    private static func showDrawer() async -> Bool {
      model.selectedSessionID.map { model.setPresentation(.conversation, of: $0) }
      if !model.isDrawerShown { model.toggleDrawer() }
      guard await until({ front.map { !terminals.text(of: $0).isEmpty } == true }) else {
        return false
      }
      #if os(Windows)
        let command = "1..6 | % { \"test $_ passed\" }\r"
      #else
        let command = "for i in 1 2 3 4 5 6; do echo \"test $i passed\"; done\r"
      #endif
      front.map { terminals.type(command, in: $0) }
      guard await until({ front.map { terminals.text(of: $0).contains("test 6 passed") } == true })
      else { return false }
      for count in 2...3 {
        model.newDrawerTerminal()
        guard await until({ drawer?.terminals.count == count }) else { return false }
        if count == 2 { drawer?.activeTerminalID.map { drawer?.rename($0, to: "Build") } }
      }
      drawer?.setHeight(260)
      model.selectPreviousDrawerTerminal()
      model.selectPreviousDrawerTerminal()
      return await until {
        front.map { terminals.text(of: $0).contains("test 6 passed") } == true
      }
    }

    // MARK: - What the agents ask

    private static var requests: RequestPalettePresentation { Shell.shared.creation.requests }
    /// The dialog on screen, until the next screen.
    private static var dialog: Task<Void, Never>?

    /// Two sessions of the mock agent, one behind the other, whose agents ask what each screen shows.
    private static func showRequest(_ name: String) async -> Bool {
      switch name {
      case "palette":
        guard await create("Background"), await create("Front") else { return false }
        ask(
          "PermissionRequest", tool: "Bash",
          #"{"command":"make release && git push origin main","description":"Publish the release"}"#,
          in: "Background")
        return await until { requests.cards.count == 1 }
      case "paletteFolded":
        // Folded by the user once the request came, which had opened it (#922).
        model.layout.setSidebarVisible(false)
        return await until { !RequestsButton.titleForProof.isEmpty }
      case "request":
        model.layout.setSidebarVisible(true)
        ask(
          "PermissionRequest", tool: "Bash",
          #"{"command":"swift test --filter VibeDesktopCompositionTests"}"#, in: "Front")
        return await until { requests.conversationCard?.answers.isEmpty == false }
      case "question":
        guard let card = requests.conversationCard else { return false }
        requests.send(.deny, to: card.id)
        guard await until({ requests.conversationCard == nil }) else { return false }
        ask(
          "AskUserQuestion", tool: "AskUserQuestion",
          #"{"questions":[{"header":"Storage","question":"Where should the captures be kept?","multiSelect":false,"options":[{"label":"In the artifact","description":"Kept for a week, nothing to clean"},{"label":"In the repository"}]},{"header":"Theme","question":"Which one is captured first?","multiSelect":false,"options":[{"label":"Light"},{"label":"Dark"}]}]}"#,
          in: "Front")
        guard await until({ requests.conversationCard?.questions.count == 2 }),
          let id = requests.conversationCard?.id
        else { return false }
        requests.choose(option: 0, ofQuestion: 0, in: id)
        return await until {
          requests.conversationCard?.questions.first?.options.first?.isChosen == true
        }
      case "panel":
        model.floatingPanel?.isEnabled = true
        // As when another application comes in front, which this screen then hides.
        NotificationCenter.default.post(name: .desktopApplicationWillResignActive, object: nil)
        return await until { model.floatingPanel?.requests.count == 2 }
      case "panelQuestion":
        requests.perform(.next, on: nil)
        return await until { model.floatingPanel?.position?.index == 2 }
      case "menu":
        model.floatingPanel?.isEnabled = false
        guard let card = requests.conversationCard else { return false }
        requests.choose(option: 0, ofQuestion: 1, in: card.id)
        let before = model.requestOutcome?.id
        requests.sendChoices(in: card.id)
        // The stand-in says it is done at the first answer. Read before the second is typed, that
        // brings the terminal in front; read after, both were sent, and it stays behind (#915). The
        // outcome comes once the terminal was put in front, if it is to be: nothing moves after it.
        var outcome: AnswerAgentRequest.Outcome?
        guard
          await until({
            if let said = model.requestOutcome, said.id != before { outcome = said.outcome }
            return outcome != nil
          }), outcome == .sent || outcome == .interrupted,
          await until({ requests.conversationCard == nil }), let id = session("Front"),
          let session = model.sessions.first(where: { $0.id == id }),
          outcome == .sent || model.presentation(of: session) == .terminal
        else { return false }
        model.setPresentation(.conversation, of: id)
        write("Enter to confirm · Esc to cancel", in: "Front")
        return await until { requests.conversationCard?.isTerminalOnly == true }
      case "dialog":
        let question = WindowQuestion(
          id: "look", title: "Keep the agents running?",
          message:
            "Two agents are at work. They can go on in the background and be found again at the next launch.",
          answers: ["Keep Them Running", "Stop Them", "Cancel"], defaultAnswer: 0, cancelAnswer: 2,
          dontAskAgain: "Don't ask again")
        dialog = Task { _ = await Shell.shared.questions.ask(question) }
        return await until { Shell.shared.dialogs?.isOpen == true }
      default: return false
      }
    }

    /// The form filled as the window fills it, and sent.
    private static func create(_ name: String) async -> Bool {
      let folder = Shell.shared.environment.dataDirectory
        .appendingPathComponent("project", isDirectory: true)
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      model.beginNewSession()
      guard await until({ model.newSessionModel?.agents.isEmpty == false }),
        let draft = model.newSessionModel
      else { return false }
      await draft.folderChosen(folder.path)
      draft.draft.name = name
      draft.draftChanged()
      if draft.draft.providerID != "mock" { await draft.select(agent: "mock") }
      guard await until({ draft.canSubmit }) else { return false }
      model.sendNewSession(launching: true)
      return await until {
        guard let id = session(name) else { return false }
        return model.creationRow == nil && model.activity(for: id)?.source == .structured
      }
    }

    private static func session(_ name: String) -> SessionID? {
      model.sessions.first { $0.name == name }?.id
    }

    private static func ask(_ event: String, tool: String, _ input: String, in name: String) {
      write(
        #"event:\#(event) {"hook_event_name":"\#(event)","tool_name":"\#(tool)","tool_input":\#(input)}"#,
        in: name)
    }

    private static func write(_ line: String, in name: String) {
      guard let id = session(name) else { return }
      Task {
        _ = await Shell.shared.environment.launcher.writeAnswer(Array("\(line)\r".utf8), to: id)
      }
    }

    @discardableResult
    private static func open(_ page: String, in id: SessionID) -> BrowserTabModel? {
      guard let web = Shell.shared.web, let url = URL(string: base + page) else { return nil }
      return web.desktop.workspace.open(url, in: id, openedBy: .user)
    }

    /// The list of tabs: one kept, a group, a loose one in front.
    private static func showTabs() async -> Bool {
      guard let web = Shell.shared.web, let id = model.selectedSessionID,
        let kept = open("agent", in: id), let grouped = open("one", in: id),
        let last = open("sign-in", in: id)
      else { return false }
      let browser = web.desktop.workspace.browser(for: id)
      browser.setPinned(kept.id, true)
      browser.newGroup(with: grouped.id)
      browser.activate(last.id)
      if !web.desktop.content.showsTabs { web.desktop.perform(.toggleTabs) }
      return await until {
        web.desktop.content.rows.count >= 5 && browser.allTabs.allSatisfy { !$0.isLoading }
      }
    }

    /// What an agent did in a page of this computer, which asks for nothing.
    private static func showTrace() async -> Bool {
      guard let web = Shell.shared.web, let id = model.selectedSessionID else { return false }
      if let question = web.desktop.content.question {
        web.desktop.answer(question.id, with: .deny)
      }
      open("agent", in: id)
      guard await until({ web.desktop.content.isLoading == false }) else { return false }
      for tool in ["tabs_list", "page_read", "page_console", "page_read"] {
        _ = await web.desktop.workspace.run(tool: tool, arguments: .object([:]), session: id)
      }
      if web.desktop.content.trace == nil { web.desktop.perform(.toggleTrace) }
      return await until { web.desktop.content.trace?.lines.isEmpty == false }
    }

    private static func until(_ condition: () -> Bool) async -> Bool {
      for _ in 0..<150 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(200))
      }
      return false
    }
  }
#endif
