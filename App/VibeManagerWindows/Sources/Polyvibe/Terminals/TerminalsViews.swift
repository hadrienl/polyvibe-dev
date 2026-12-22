#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// The session's part of the detail (#504): its conversation or its agent's terminal, the block
  /// of a panel and the composer, the web view beside them or in turn with them (#506), then the
  /// drawer of side terminals under both, the whole width, as on the Mac: in sight whichever of the
  /// two is.
  struct SessionArea<Composer: View>: View {
    @State var snapshot: ModelMirror<TerminalsSnapshot?>
    let screen: TerminalsScreen
    let conversation: ConversationScreen
    let themes: DesktopConversationThemes
    let web: WebPanel?
    let composer: Composer

    init(
      screen: TerminalsScreen, conversation: ConversationScreen,
      themes: DesktopConversationThemes, web: WebPanel?,
      @ViewBuilder composer: () -> Composer
    ) {
      _snapshot = State(wrappedValue: screen.snapshot)
      self.screen = screen
      self.conversation = conversation
      self.themes = themes
      self.web = web
      self.composer = composer()
    }

    var body: some View {
      let shown = snapshot.value
      let _ = screen.themes = themes
      CloseTerminalQuestion(pending: screen.pendingClose, model: screen.model)
      GeometryReader { proxy in
        let total = proxy.size.height
        let drawer = shown?.drawer.flatMap { $0.isShown ? $0 : nil }
        let height = drawer?.height(in: total) ?? 0
        VStack(alignment: .leading, spacing: 0) {
          if let web {
            WebArrangementView(panel: web) { session(shown, height: total - height) }
          } else {
            session(shown, height: total - height)
          }
          if let drawer {
            TerminalDrawer(screen: screen, drawer: drawer, height: height)
          }
        }
      }
    }

    private func session(_ shown: TerminalsSnapshot?, height: Double) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        if let shown, let agent = shown.agentTerminal {
          TerminalStateRow(
            screen: screen, terminal: .agent(shown.sessionID), failure: agent.failure,
            isStarting: agent.isStarting)
        }
        SessionContent(screen: screen, conversation: conversation)
        if let shown, let block = shown.block {
          TerminalBlock(
            screen: screen, sessionID: shown.sessionID, block: block,
            height: blockTerminalHeight(in: height))
        }
        if shown?.agentTerminal == nil { composer }
      }
    }
  }

  /// The Mac's block has 400 points, over a conversation that scrolls under it. Here they share the
  /// window with the composer and the block's own title: a line or two of the conversation stay.
  private func blockTerminalHeight(in total: Double) -> Double {
    let others = 220.0
    return min(400, max(120, (total - others) * 0.75))
  }

  /// A panel of the agent's terminal, live in its conversation (#219).
  private struct TerminalBlock: View {
    let screen: TerminalsScreen
    let sessionID: SessionID
    let block: TerminalsSnapshot.Block
    let height: Double

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Divider()
        HStack(spacing: 8) {
          if let command = block.command { Text(command).fontWeight(.bold) }
          Text(TerminalWords.block(block)).lineLimit(1)
          Spacer()
          Button(TerminalWords.openInTerminal) {
            screen.model.setPresentation(.terminal, of: sessionID)
          }
          Button(TerminalWords.closeBlock) {
            let conversation = screen.model.conversations.existingModel(for: sessionID)
            Task { await conversation?.closeTerminalPanel() }
          }
          .help(TerminalWords.closeBlockHelp)
        }
        .padding(8)
        TerminalSlot(screen: screen, place: .block)
          .frame(height: height)
      }
    }
  }

  /// The drawer: its handle, its tabs, what is wrong with the one in front, and its terminal.
  private struct TerminalDrawer: View {
    let screen: TerminalsScreen
    let drawer: DrawerSnapshot
    let height: Double
    @State var renaming: TerminalID?
    @State var name = ""

    private var native: SessionTerminalDrawer? {
      screen.model.terminals?.existingDrawer(for: drawer.sessionID)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        let _ = screen.shownHeight = height
        DrawerHandleSlot(screen: screen)
          .frame(height: 8)
        HStack(spacing: 4) {
          ScrollView(.horizontal) {
            HStack(spacing: 4) {
              ForEach(drawer.tabs) { tab in
                DrawerTabButtons(screen: screen, tab: tab, isActive: tab.id == drawer.activeID)
              }
            }
          }
          .frame(height: 36)
          Button("+") { screen.model.newDrawerTerminal() }
            .inspect(.afterUpdate) {
              NativeAccessibility.setLabel(TerminalWords.newTerminal, of: $0)
            }
            .help(TerminalWords.newTerminal)
            .disabled(!drawer.canAddTerminal)
            .fixedSize()
          if let tab = drawer.activeTab { menu(of: tab) }
          Button("▾") { screen.toggleDrawer() }
            .inspect(.afterUpdate) { NativeAccessibility.setLabel(TerminalWords.hide, of: $0) }
            .help(TerminalWords.hide)
            .fixedSize()
        }
        .padding(4)
        if let renaming, drawer.tabs.contains(where: { $0.id == renaming }) {
          HStack(spacing: 8) {
            TextField(TerminalWords.name, text: $name)
              // First: after another modifier, it would be given a container and not the field.
              .inspect(.onCreate) { TerminalSlots.focus($0) }
              .onSubmit { rename(renaming) }
              .help(TerminalWords.renameHelp)
            Button(TerminalWords.renameNow) { rename(renaming) }
            Button(TerminalWords.cancel) { endRenaming() }
          }
          .padding(4)
        }
        if let tab = drawer.activeTab {
          if case .ended(let status) = tab.state {
            HStack(spacing: 8) {
              Text(TerminalWords.ended(status))
              Spacer()
              Button(TerminalWords.restart) { [native] in
                Task { await native?.relaunch(tab.id) }
              }
              Button(TerminalWords.close) { screen.model.requestCloseDrawerTerminal(tab.id) }
            }
            .padding(4)
          }
          TerminalStateRow(
            screen: screen, terminal: .side(tab.id), failure: tab.failure,
            isStarting: tab.isStarting)
          TerminalSlot(screen: screen, place: .drawer)
        }
      }
      .frame(height: height)
    }

    /// The commands of the tab in front: the Mac has them in each tab's context menu.
    private func menu(of tab: DrawerSnapshot.Tab) -> some View {
      let index = drawer.tabs.firstIndex(of: tab) ?? 0
      let native = native
      var menu = Menu("⋯") { Text("") }
      menu.items = [
        .button(
          Button(TerminalWords.rename) {
            name = tab.editableName
            renaming = tab.id
          })
      ]
      if index > 0 {
        menu.items.append(
          .button(Button(TerminalWords.moveLeft) { native?.move(tab.id, to: index - 1) }))
      }
      if index < drawer.tabs.count - 1 {
        menu.items.append(
          .button(Button(TerminalWords.moveRight) { native?.move(tab.id, to: index + 1) }))
      }
      menu.items.append(
        .button(
          Button(TerminalWords.closeTerminal) { [model = screen.model] in
            model.requestCloseDrawerTerminal(tab.id)
          }))
      return menu.help(tab.title)
    }

    private func rename(_ id: TerminalID) {
      native?.rename(id, to: name)
      endRenaming()
    }

    private func endRenaming() {
      renaming = nil
      native?.requestFocus()
    }
  }

  /// A tab: its title, a mark when it has news, and its close button.
  private struct DrawerTabButtons: View {
    let screen: TerminalsScreen
    let tab: DrawerSnapshot.Tab
    let isActive: Bool
    @State private var redraws = 0

    var body: some View {
      HStack(spacing: 0) {
        Toggle(
          DrawerSnapshot.tabTitle(tab.title) + TerminalMark.of(tab.news),
          isOn: Binding(
            get: { isActive },
            set: { isOn in
              // The tab in front stays there: it is drawn on again.
              if isOn { screen.model.selectedDrawer?.activate(tab.id) } else { redraws += 1 }
            })
        )
        .toggleStyle(.button)
        .inspect(.afterUpdate) {
          TerminalSlots.labelButton(TerminalWords.spoken(tab), in: $0)
        }
        .help(tab.title)
        Button("×") { screen.model.requestCloseDrawerTerminal(tab.id) }
          .inspect(.afterUpdate) {
            NativeAccessibility.setLabel(TerminalWords.close(tab.title), of: $0)
          }
          .help(TerminalWords.closeTerminal)
          // Its own width, whatever is left in the row: its label is cut to nothing otherwise.
          .fixedSize()
      }
    }
  }

  /// The mark of a terminal nobody is looking at, told apart by more than its colour (#231).
  private enum TerminalMark {
    static func of(_ news: DrawerAttention) -> String {
      switch news {
      case .none: ""
      case .output: " •"
      case .ended: " ○"
      }
    }
  }

  /// Over a terminal that is starting, or could not.
  private struct TerminalStateRow: View {
    let screen: TerminalsScreen
    let terminal: ShownTerminal
    let failure: TerminalPaneModel.Failure?
    let isStarting: Bool

    var body: some View {
      if let failure {
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            Text(TerminalWords.unavailable).fontWeight(.bold)
            Text(failure.message)
            if let suggestion = failure.suggestion { Text(suggestion).foregroundColor(.gray) }
          }
          Spacer()
          Button(TerminalWords.tryAgain) { screen.retry(terminal) }
        }
        .padding(8)
      } else if isStarting {
        Text(TerminalWords.starting).foregroundColor(.gray).padding(4)
      }
    }
  }

  /// The buttons of the bar under the session: its agent's terminal in place of its conversation,
  /// and the drawer, with how many terminals it holds and whether one has something to say.
  struct TerminalsButtons: View {
    @State var snapshot: ModelMirror<TerminalsSnapshot?>
    let screen: TerminalsScreen

    init(screen: TerminalsScreen) {
      self.screen = screen
      _snapshot = State(wrappedValue: screen.snapshot)
    }

    var body: some View {
      if let shown = snapshot.value {
        HStack(spacing: 8) {
          if shown.canTogglePresentation {
            Button(TerminalWords.presentation(showsTerminal: shown.agentTerminal != nil)) {
              screen.model.togglePresentation()
            }
            .fixedSize()
          }
          Button(title(of: shown.drawer)) { screen.toggleDrawer() }
            .inspect(.afterUpdate) {
              NativeAccessibility.setLabel(TerminalWords.spoken(shown.drawer), of: $0)
            }
            .help(
              shown.drawer.map { $0.isShown ? TerminalWords.hide : TerminalWords.show }
                ?? TerminalWords.reopen
            )
            .disabled(shown.drawer == nil)
            .fixedSize()
        }
      }
    }

    private func title(of drawer: DrawerSnapshot?) -> String {
      guard let drawer else { return ">_" }
      return ">_" + (drawer.count > 0 ? " \(drawer.count)" : "") + TerminalMark.of(drawer.attention)
    }
  }

  /// Asked before closing a terminal where a command runs, over whatever the window shows.
  private struct CloseTerminalQuestion: View {
    @State var pending: ModelMirror<PendingTerminalClose?>
    let model: AppModel

    init(pending: ModelMirror<PendingTerminalClose?>, model: AppModel) {
      self.model = model
      _pending = State(wrappedValue: pending)
    }

    var body: some View {
      let asked = pending.value
      // SwiftCrossUI's alert has a title and no message: both, one after the other.
      Text("").frame(width: 0, height: 0)
        .alert(
          asked.map(question) ?? "",
          // Closed by its buttons, each of which answers.
          isPresented: Binding(get: { asked != nil }, set: { _ in })
        ) {
          #if os(Windows)
            // WinUI's backend answers with the third button when the dialog goes without one —
            // Escape, or the question withdrawn —, and fails if there is none. A dialog does not
            // show a button without a title.
            Button(TerminalWords.closeTerminal) { confirm(asked) }
            Button("") {}
            Button(TerminalWords.cancel) { model.cancelCloseDrawerTerminal() }
          #else
            Button(TerminalWords.cancel) { model.cancelCloseDrawerTerminal() }
            Button(TerminalWords.closeTerminal) { confirm(asked) }
          #endif
        }
    }

    /// WinUI cuts a title after two lines: what runs is said there, the buttons ask the question.
    private func question(_ asked: PendingTerminalClose) -> String {
      let running = TerminalWords.stillRunning(asked.command)
      #if os(Windows)
        return running
      #else
        return TerminalWords.closeQuestion + "\n\n" + running
      #endif
    }

    private func confirm(_ asked: PendingTerminalClose?) {
      if let asked { model.confirmCloseDrawerTerminal(asked) }
    }
  }
#endif
