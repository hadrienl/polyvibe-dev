#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeBrowser
  import VibeDomain
  import VibePresentation

  /// The screens of a session put in the window one after the other, for the screenshots a person
  /// judges (#896): asked by `screen <name>` of `CreationProof`. Its agent is the stand-in of
  /// `Scripts/ci/terminals-agent`, its pages those of `Scripts/ci/web-pages.py`.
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
      case "notes":
        if inspector.shown.usage { inspector.toggleUsage() }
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
      case "webEmpty":
        inspector.notes.attach()
        inspector.notes.toggle()
        model.showWebView()
        return await until { Shell.shared.web?.desktop.content.isShown == true }
      case "web": return await showTabs()
      case "webQuestion":
        guard let web = Shell.shared.web, let id = model.selectedSessionID else { return false }
        if web.desktop.content.showsTabs { web.desktop.perform(.toggleTabs) }
        open("media-audio", in: id)
        return await until { web.desktop.content.question != nil }
      case "webTrace": return await showTrace()
      default: return false
      }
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
