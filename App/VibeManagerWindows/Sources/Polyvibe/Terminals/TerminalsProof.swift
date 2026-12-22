#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDomain
  import VibePresentation

  /// Opt-in run of the terminals for the interface proof (#504), when `POLYVIBE_TERMINALS_REPORT`
  /// names a file. A first launch opens the drawer and works in it, then quits; a second one on the
  /// same data (`POLYVIBE_TERMINALS_PHASE=restored`) finds it as it was. Each step waits for what
  /// it expects, writes what is on screen, and holds for a screenshot. The agent is a stand-in
  /// (`Scripts/ci/terminals-agent`).
  @MainActor
  enum TerminalsProof {
    private struct Step {
      let name: String
      let act: @MainActor () -> Void
      let isDone: @MainActor () -> Bool
    }

    private static let marker = "POLYVIBE-42"
    static let height = 300.0

    static func run(on screen: TerminalsScreen, quit: @escaping @MainActor () -> Void) {
      let environment = ProcessInfo.processInfo.environment
      guard let path = environment["POLYVIBE_TERMINALS_REPORT"] else { return }
      let steps =
        environment["POLYVIBE_TERMINALS_PHASE"] == "restored"
        ? restored(screen) : first(screen)
      play(steps[...], on: screen, to: path, quit: quit)
    }

    private static func first(_ screen: TerminalsScreen) -> [Step] {
      let model = screen.model
      var drawer: SessionTerminalDrawer? { model.selectedDrawer }
      func front() -> ShownTerminal? { drawer?.activeTerminalID.map(ShownTerminal.side) }
      var width: Int?
      var polls = 0
      func text() -> String { front().map { screen.text(of: $0) } ?? "" }
      func agent() -> ShownTerminal? { model.selectedSessionID.map(ShownTerminal.agent) }
      func agentText() -> String { agent().map { screen.text(of: $0) } ?? "" }
      func conversation() -> ConversationModel? {
        model.selectedSessionID.flatMap { model.conversations.existingModel(for: $0) }
      }
      return [
        // Never shown: its question is answered all the same.
        Step(name: "agent", act: {}) {
          reopen(in: model)
          return agentText().contains("PROOF-AGENT answered")
        },
        Step(
          name: "terminal",
          act: { model.selectedSessionID.map { model.setPresentation(.terminal, of: $0) } }
        ) {
          screen.snapshot.value?.agentTerminal != nil
            && agent().map(screen.hasKeyboard) == true
        },
        Step(
          name: "block",
          act: {
            model.selectedSessionID.map { model.setPresentation(.conversation, of: $0) }
            conversation()?.expectTerminalPanel(forInitialPrompt: "/model")
          }
        ) {
          screen.snapshot.value?.block != nil && agent().map(screen.hasKeyboard) == true
        },
        Step(
          name: "blockClosed", act: { Task { await conversation()?.closeTerminalPanel() } }
        ) {
          screen.snapshot.value?.block == nil && agentText().contains("PROOF-AGENT closed")
        },
        Step(name: "opened", act: { model.toggleDrawer() }) {
          model.isDrawerShown && !text().isEmpty && front().map(screen.hasKeyboard) == true
        },
        Step(
          name: "typed",
          act: { front().map { screen.type(Self.echo, in: $0) } }
        ) { text().contains(marker) },
        Step(name: "second", act: { model.newDrawerTerminal() }) {
          drawer?.terminals.count == 2 && !text().isEmpty && !text().contains(marker)
        },
        Step(
          name: "renamed",
          act: { drawer?.activeTerminalID.map { drawer?.rename($0, to: "Build") } }
        ) { drawer?.activeTerminal?.title == "Build" },
        Step(
          name: "running",
          act: { front().map { screen.type(Self.longCommand, in: $0) } }
        ) { drawer?.activeTerminal?.isRunningCommand == true },
        Step(name: "asked", act: { model.requestCloseDrawerTerminal() }) {
          model.pendingTerminalClose != nil
        },
        Step(name: "kept", act: { model.cancelCloseDrawerTerminal() }) {
          model.pendingTerminalClose == nil && drawer?.terminals.count == 2
        },
        Step(name: "resized", act: { drawer?.setHeight(Self.height) }) {
          abs(screen.shownHeight - Self.height) < 1
        },
        Step(name: "switched", act: { model.selectPreviousDrawerTerminal() }) {
          text().contains(marker) && front().map(screen.hasKeyboard) == true
        },
        Step(name: "hidden", act: { model.toggleDrawer() }) {
          !model.isDrawerShown && screen.conversation.composerFocus.hasKeyboard
        },
        Step(name: "shown", act: { model.toggleDrawer() }) {
          model.isDrawerShown && text().contains(marker)
        },
        // The web view beside the session, or over it in a narrow window (#506): the drawer stays
        // under both, as wide as before. Two seconds for the window to be laid out.
        Step(
          name: "web",
          act: {
            width = front().map { screen.grid(of: $0) }?.first
            model.showWebView()
          }
        ) {
          polls += 1
          return polls > 8 && model.layout.columns.browser != .hidden && model.isDrawerShown
            && width != nil && front().map { screen.grid(of: $0) }?.first == width
        },
        // Closed, or the session back in front of it.
        Step(name: "session", act: { model.toggleWebView() }) {
          model.isDrawerShown
            && (!model.isWebViewOpen || !model.layout.showsBrowserWhenAlternating)
        },
        // Closed while it is on screen and has the keyboard: its view goes with it.
        Step(name: "third", act: { model.newDrawerTerminal() }) {
          drawer?.terminals.count == 3 && front().map(screen.hasKeyboard) == true
        },
        // On Windows by its shortcut, which the script types: the terminal must give it up.
        Step(
          name: "closed",
          act: {
            #if os(Linux)
              model.requestCloseDrawerTerminal()
            #endif
          }
        ) {
          drawer?.terminals.count == 2 && front().map(screen.hasKeyboard) == true
        },
        Step(name: "back", act: { model.selectPreviousDrawerTerminal() }) {
          text().contains(marker)
        },
      ]
    }

    /// The session the fixture left open: closed by the launch, whose last run never quit, and
    /// opened again as the menu does.
    private static func reopen(in model: AppModel) {
      guard let session = model.sessions.first(where: { $0.status != .archived }) else { return }
      if model.selectedSessionID != session.id { model.select(session.id) }
      if let pending = model.pendingRestart {
        Task { await model.confirmRestart(pending.briefText) }
      } else if model.canRestart(session) {
        Task { await model.restart(session.id) }
      }
    }

    private static func restored(_ screen: TerminalsScreen) -> [Step] {
      let model = screen.model
      func text() -> String {
        model.selectedDrawer?.activeTerminalID.map { screen.buffer(of: .side($0)) } ?? ""
      }
      return [
        // The stand-in leaves no conversation to resume: the session is opened again by hand, and
        // its drawer comes back with it.
        Step(name: "restored", act: {}) {
          reopen(in: model)
          return model.isDrawerShown && model.selectedDrawer?.terminals.count == 2
            && text().contains(marker)
        }
      ]
    }

    private static func play(
      _ steps: ArraySlice<Step>, on screen: TerminalsScreen, to path: String,
      quit: @escaping @MainActor () -> Void
    ) {
      guard let step = steps.first else {
        quit()
        return
      }
      step.act()
      let began = ContinuousClock.now
      NativeHooks.every(milliseconds: 250) {
        let isDone = step.isDone()
        guard isDone || ContinuousClock.now - began > .seconds(60) else { return true }
        // Once it is drawn, and long enough for the script to take its picture.
        NativeHooks.afterDelay(seconds: 1) {
          write(state(of: screen, step: step.name, isDone: isDone), to: path)
          guard isDone else { return }
          NativeHooks.afterDelay(seconds: 4) {
            play(steps.dropFirst(), on: screen, to: path, quit: quit)
          }
        }
        return false
      }
    }

    private static func state(
      of screen: TerminalsScreen, step: String, isDone: Bool
    ) -> [String: Any] {
      let drawer = screen.snapshot.value?.drawer
      let front = drawer?.activeID.map(ShownTerminal.side)
      return [
        "step": step, "done": isDone, "drawer": drawer?.isShown ?? false,
        "tabs": drawer?.tabs.map(\.title) ?? [],
        "active": drawer?.tabs.firstIndex { $0.id == drawer?.activeID } ?? -1,
        "height": screen.shownHeight,
        "text": front.map { screen.text(of: $0) } ?? "",
        "buffer": front.map { screen.buffer(of: $0) } ?? "",
        "grid": front.map { screen.grid(of: $0) } ?? [],
        "keyboard": front.map { screen.hasKeyboard($0) } ?? false,
        "agentTerminal": screen.snapshot.value?.agentTerminal != nil,
        "block": screen.snapshot.value?.block?.command ?? "",
        "agentText": screen.snapshot.value.map { screen.text(of: .agent($0.sessionID)) } ?? "",
        "agentGrid": screen.snapshot.value.map { screen.grid(of: .agent($0.sessionID)) } ?? [],
        "composer": screen.conversation.composerFocus.hasKeyboard,
        "failure": screen.model.restartFailure?.message ?? "",
        "asks": screen.pendingClose.value?.command ?? "",
      ]
    }

    /// Computed by the shell: the echo of what is typed does not count.
    private static var echo: String {
      #if os(Windows)
        "echo \"POLYVIBE-$(40+2)\"\r"
      #else
        "echo \"POLYVIBE-$((40+2))\"\r"
      #endif
    }

    private static var longCommand: String {
      #if os(Windows)
        "ping -n 600 127.0.0.1\r"
      #else
        "sleep 600\r"
      #endif
    }

    private static func write(_ content: [String: Any], to path: String) {
      guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
      else { return }
      try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
  }
#endif
