#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDomain
  import VibePersistence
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
        switch environment["POLYVIBE_TERMINALS_PHASE"] {
        case "restored": restored(screen)
        case "sized": sized(screen, isDrawerShown: true)
        case "sizedWithoutDrawer": sized(screen, isDrawerShown: false)
        default: first(screen)
        }
      play(steps[...], on: screen, to: path, quit: quit)
    }

    private static func first(_ screen: TerminalsScreen) -> [Step] {
      let model = screen.model
      var drawer: SessionTerminalDrawer? { model.selectedDrawer }
      func front() -> ShownTerminal? { drawer?.activeTerminalID.map(ShownTerminal.side) }
      var width: Int?
      var polls = 0
      // As the application keeps it: what GTK shows of a window is less than the size it is given.
      var usual: WindowFrame?
      var room: Double?
      func text() -> String { front().map { screen.text(of: $0) } ?? "" }
      func agent() -> ShownTerminal? { model.selectedSessionID.map(ShownTerminal.agent) }
      func agentText() -> String { agent().map { screen.text(of: $0) } ?? "" }
      func conversation() -> ConversationModel? {
        model.selectedSessionID.flatMap { model.conversations.existingModel(for: $0) }
      }
      return [
        fits(screen),
        // Never shown: its question is answered all the same.
        Step(
          name: "agent",
          act: {
            #if os(Windows)
              // As high as the runner's low screen lets it be: the drawer asks for its 300 points.
              SystemActions.window.map {
                NativeHooks.resize($0, width: NativeHooks.size(of: $0).width, height: 760)
              }
            #endif
          }
        ) {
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
        // The script's pointer, on the real tabs (#820): the first one dragged past the second,
        // then back, then the second clicked twice and another name typed in its field.
        Step(name: "moved", act: {}) { drawer?.terminals.first?.title == "Build" },
        Step(name: "movedBack", act: {}) { drawer?.terminals.last?.title == "Build" },
        Step(name: "renaming", act: {}) {
          screen.isRenamingTab && drawer?.activeTerminal?.title == "Build"
        },
        Step(name: "named", act: {}) {
          !screen.isRenamingTab && drawer?.terminals.last?.customTitle == "Tests"
            && front().map(screen.hasKeyboard) == true
        },
        Step(name: "front", act: { model.selectPreviousDrawerTerminal() }) {
          text().contains(marker) && front().map(screen.hasKeyboard) == true
        },
        // What a drop hands to the window: the drag itself comes from another application.
        Step(
          name: "dropped",
          act: {
            try? Data().write(to: dropped)
            _ = screen.dropFiles([dropped], on: screen.terminal(in: .drawer))
          }
        ) { text().filter { !$0.isWhitespace }.contains(typedPath.filter { !$0.isWhitespace }) },
        // Narrow and low, the web view in turn with the session, the drawer as high as it goes: what
        // stands under it stays in the window.
        Step(
          name: "narrow",
          act: {
            front().map { screen.type(Self.clearLine, in: $0) }
            room = front().flatMap(screen.roomUnder)
            usual = SystemActions.window.flatMap { WindowPlacement.current(of: $0) }
            SystemActions.window.map { NativeHooks.resize($0, width: 1000, height: 600) }
            model.showWebView()
            drawer?.setHeight(2_000)
            polls = 0
          }
        ) {
          polls += 1
          guard polls > 12, model.layout.columns.browser == .alternating, let room,
            let now = front().flatMap(screen.roomUnder),
            // As low as asked: a window grown for its content would hide what goes past it.
            let window = SystemActions.window,
            (580...610).contains(NativeHooks.size(of: window).height)
          else { return false }
          return now >= room - 1
        },
        Step(
          name: "wide",
          act: {
            // The session in front again: where they take turns, the command swaps them.
            if model.layout.showsBrowserWhenAlternating { model.toggleWebView() }
            drawer?.setHeight(Self.height)
            SystemActions.window.map { WindowPlacement.restore(usual, on: $0) }
            polls = 0
          }
        ) {
          // Long enough for the shell to draw its prompt anew: the next launch plays that again, and
          // still finds the line above it (#853).
          polls += 1
          return polls > 16 && abs(screen.shownHeight - Self.height) < 1
        },
      ]
    }

    /// A name a shell would read as two words.
    private static let dropped = FileManager.default.temporaryDirectory
      .appendingPathComponent("Polyvibe proof.txt")
    private static var typedPath: String {
      #if os(Windows)
        ShellPath.quotedForPowerShell(dropped.path)
      #else
        ShellPath.escaped(dropped.path)
      #endif
    }
    /// Takes back what the drop typed, which nobody runs.
    private static var clearLine: String {
      #if os(Windows)
        "\u{1B}"
      #else
        "\u{15}"
      #endif
    }

    /// The session the fixture left open: closed by the launch, whose last run never quit, and
    /// opened again as the menu does.
    static func reopen(in model: AppModel) {
      guard let session = model.sessions.first(where: { $0.status != .archived }) else { return }
      if model.selectedSessionID != session.id { model.select(session.id) }
      if let pending = model.pendingRestart {
        Task { await model.confirmRestart(pending.briefText) }
      } else if model.canRestart(session) {
        Task { await model.restart(session.id) }
      }
    }

    /// The window as it opens — at the scene's size, then in the second launch at the place kept —,
    /// nobody having resized it: the bar under the session ends where the window does (#857).
    private static func fits(_ screen: TerminalsScreen) -> Step {
      var polls = 0
      return Step(name: "fits", act: {}) {
        reopen(in: screen.model)
        polls += 1
        guard polls > 12, let bar = screen.barEdges?() else { return false }
        return abs(bar.under) < 1
      }
    }

    /// The session opened, with its drawer or without, then nothing: the script sizes the window
    /// (#848), reads how the bar under the session is drawn (#857), and ends the application.
    private static func sized(_ screen: TerminalsScreen, isDrawerShown: Bool) -> [Step] {
      let model = screen.model
      var polls = 0
      return [
        Step(name: "sized", act: {}) {
          reopen(in: model)
          guard model.selectedDrawer != nil else { return false }
          polls += 1
          // The drawer comes back with its session: put away once it has.
          if polls > 12, model.isDrawerShown != isDrawerShown { model.toggleDrawer() }
          return polls > 20 && model.isDrawerShown == isDrawerShown
        },
        Step(name: "held", act: {}) {
          if let path = ProcessInfo.processInfo.environment["POLYVIBE_TERMINALS_REPORT"] {
            ProofReport.write(state(of: screen, step: "held", isDone: false), to: path)
          }
          return false
        },
      ]
    }

    private static func restored(_ screen: TerminalsScreen) -> [Step] {
      let model = screen.model
      func text() -> String {
        model.selectedDrawer?.activeTerminalID.map { screen.buffer(of: .side($0)) } ?? ""
      }
      var isAnswered = false
      return [
        fits(screen),
        // The stand-in leaves no conversation to resume: the session is opened again by hand, and
        // its drawer comes back with it.
        // The stand-in asks something as it starts, and the drawer gives way to its card (#915):
        // answered, it leaves the drawer its height, which must be the one kept. Not before the
        // silence of its hooks is over: nothing else is guessed of the start after it.
        Step(name: "restored", act: {}) {
          reopen(in: model)
          guard let id = model.selectedSessionID else { return false }
          let agent = ShownTerminal.agent(id)
          let shown = screen.text(of: agent).trimmingCharacters(in: .whitespacesAndNewlines)
          guard isAnswered else {
            if shown.hasSuffix("Esc to cancel"), model.conversationRequest != nil,
              model.activity(for: id)?.source == .inferred
            {
              screen.type("\u{1B}", in: agent)
              isAnswered = true
            }
            return false
          }
          return shown.hasSuffix("PROOF-AGENT closed") && model.conversationRequest == nil
            && model.isDrawerShown && model.selectedDrawer?.terminals.count == 2
            && text().contains(marker) && abs(screen.shownHeight - Self.height) < 1
        },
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
          ProofReport.write(state(of: screen, step: step.name, isDone: isDone), to: path)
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
      let bar = screen.barEdges?()
      let drawn = screen.barDrawn?()
      return [
        "step": step, "done": isDone, "drawer": drawer?.isShown ?? false,
        "tabs": drawer?.tabs.map(\.title) ?? [],
        "active": drawer?.tabs.firstIndex { $0.id == drawer?.activeID } ?? -1,
        "height": screen.shownHeight,
        "room": screen.drawerRoom.total,
        "reserved": screen.drawerRoom.reserved,
        "barHeight": bar?.height ?? -1,
        "barUnder": bar?.under ?? -1,
        "barStep": drawn?.step ?? -1,
        "barNeeds": drawn?.needed ?? -1,
        "barOffered": drawn?.offered ?? -1,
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
        "renaming": screen.isRenamingTab,
        "windowHeight": SystemActions.window.map { NativeHooks.size(of: $0).height } ?? 0,
        "roomUnder": front.flatMap { screen.roomUnder($0) } ?? -1,
        "tabPoints": drawer?.tabs.map { tab -> [Double] in
          guard let place = screen.tabDrag.middle(of: tab.id), let window = SystemActions.window
          else { return [] }
          return NativeDrawerTab.pointer(at: place, in: window)
        } ?? [],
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
  }
#endif
