#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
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
    @State var arrangement: ModelMirror<WebPanelArrangement>?
    @State private var composerRoom: EditorRoom
    let screen: TerminalsScreen
    let conversation: ConversationScreen
    let themes: DesktopConversationThemes
    let web: WebPanel?
    /// What the request over the composer takes (#886).
    let requestHeight: Double
    let composer: Composer

    init(
      screen: TerminalsScreen, conversation: ConversationScreen,
      themes: DesktopConversationThemes, web: WebPanel?, requestHeight: Double,
      @ViewBuilder composer: () -> Composer
    ) {
      _snapshot = State(wrappedValue: screen.snapshot)
      _arrangement = State(wrappedValue: web?.arrangement)
      _composerRoom = State(wrappedValue: conversation.composerRoom)
      self.screen = screen
      self.conversation = conversation
      self.themes = themes
      self.web = web
      self.requestHeight = requestHeight
      self.composer = composer()
    }

    var body: some View {
      let shown = snapshot.value
      let _ = screen.themes = themes
      GeometryReader { proxy in
        let total = proxy.size.height
        let drawer = shown?.drawer.flatMap { $0.isShown ? $0 : nil }
        let height = drawer?.height(in: total, reserved: reserved(shown)) ?? 0
        let _ = screen.drawerRoom = (total, reserved(shown))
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

    /// What stands above the session, or under it: the choice between it and the web view, the
    /// lines a drop has to say, and what the composer needs past the Mac's least height of a
    /// session. Without their room, the drawer at its highest went past the window's bottom (#820).
    private func reserved(_ shown: TerminalsSnapshot?) -> Double {
      var points = 24.0 * Double(shown?.dropMessages.count ?? 0)
      if case .inTurn = arrangement?.value { points += 48 }
      if shown?.agentTerminal == nil { points += Self.composerPastMinimum + requestHeight }
      points *= DesktopDisplay.shared.textScale
      // A long message makes its field higher (#892), already at the text's size.
      if shown?.agentTerminal == nil { points += composerRoom.extra }
      return points
    }

    /// Measured: a line of the conversation, the composer's field and its buttons. No more than
    /// that: it would lower a drawer of the usual height in a window of the usual size.
    private static var composerPastMinimum: Double {
      #if os(Windows)
        36
      #else
        34
      #endif
    }

    private func session(_ shown: TerminalsSnapshot?, height: Double) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        if let shown, let agent = shown.agentTerminal {
          TerminalStateRow(
            screen: screen, terminal: .agent(shown.sessionID), failure: agent.failure,
            isStarting: agent.isStarting)
        }
        ZStack {
          SessionContent(screen: screen, conversation: conversation)
          if shown?.agentTerminal?.isCatchingUp == true { CatchUpNotice() }
        }
        if let messages = shown?.dropMessages, !messages.isEmpty {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(messages, id: \.self) { Text($0).foregroundColor(.warningText) }
          }
          .padding(4)
        }
        if let shown, let block = shown.block {
          TerminalBlock(
            screen: screen, sessionID: shown.sessionID, block: block,
            height: blockTerminalHeight(in: height))
        }
        if shown?.agentTerminal == nil { composer }
      }
    }
  }

  /// Over a terminal shown again, while it draws what was written meanwhile: over it, not above it,
  /// which would change its size.
  private struct CatchUpNotice: View {
    var body: some View {
      Text(TerminalWords.updating)
        .padding(8)
        .background(Color.adaptive(light: .white, dark: .black))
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
    @State var landing: ModelMirror<Int?>

    init(screen: TerminalsScreen, drawer: DrawerSnapshot, height: Double) {
      self.screen = screen
      self.drawer = drawer
      self.height = height
      _landing = State(wrappedValue: screen.tabDrag.mark)
    }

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
            HStack(spacing: 1) {
              ForEach(drawer.tabs) { tab in
                HStack(spacing: 1) {
                  LandingMark(isShown: landing.value == drawer.tabs.firstIndex(of: tab))
                  DrawerTabButtons(screen: screen, tab: tab, isActive: tab.id == drawer.activeID) {
                    startRenaming(tab.id)
                  }
                }
              }
              LandingMark(isShown: landing.value == drawer.tabs.count)
            }
          }
          .frame(height: 36 * DesktopDisplay.shared.textScale)
          Button("+", spoken: TerminalWords.newTerminal) { screen.model.newDrawerTerminal() }
            .help(TerminalWords.newTerminal)
            .disabled(!drawer.canAddTerminal)
            .fixedSize()
          if let tab = drawer.activeTab { menu(of: tab) }
          Button("▾", spoken: TerminalWords.hide) { screen.toggleDrawer() }
            .help(TerminalWords.hide)
            .fixedSize()
        }
        .padding(4)
        if let renaming, drawer.tabs.contains(where: { $0.id == renaming }) {
          HStack(spacing: 8) {
            TextField(TerminalWords.name, text: $name) { field in
              screen.focusRenameField = { [weak field] in
                if let field { TerminalSlots.focus(field) }
              }
              screen.giveKeyboardToRenameField()
              NativeAccessibility.setLabel(TerminalWords.name, of: field)
            }
            .onSubmit { rename(renaming) }
            .help(TerminalWords.renameHelp)
            .onAppear { [screen] in screen.isRenamingTab = true }
            .onDisappear { [screen] in screen.isRenamingTab = false }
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
          ZStack {
            TerminalSlot(screen: screen, place: .drawer)
            if tab.isCatchingUp { CatchUpNotice() }
          }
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
          SwiftCrossUI.Button(TerminalWords.rename) { startRenaming(tab.id) })
      ]
      if index > 0 {
        menu.items.append(
          .button(
            SwiftCrossUI.Button(TerminalWords.moveLeft) { native?.move(tab.id, to: index - 1) }))
      }
      if index < drawer.tabs.count - 1 {
        menu.items.append(
          .button(
            SwiftCrossUI.Button(TerminalWords.moveRight) { native?.move(tab.id, to: index + 1) }))
      }
      menu.items.append(
        .button(
          SwiftCrossUI.Button(TerminalWords.closeTerminal) { [model = screen.model] in
            model.requestCloseDrawerTerminal(tab.id)
          }))
      return menu.spoken([DesktopWebPanel.label(.more), tab.title].joined(separator: ", "))
        .help(tab.title)
    }

    /// The tab is read as it is now: the first of the two clicks may have changed it.
    private func startRenaming(_ id: TerminalID) {
      guard let tab = screen.snapshot.value?.drawer?.tabs.first(where: { $0.id == id }) else {
        return
      }
      name = tab.editableName
      renaming = id
      screen.giveKeyboardToRenameField()
    }

    private func rename(_ id: TerminalID) {
      native?.rename(id, to: name)
      endRenaming()
    }

    private func endRenaming() {
      renaming = nil
      screen.endRenaming()
      native?.requestFocus()
    }
  }

  /// Where the tab dragged would land. Always there: a line that came and went would move the tabs
  /// under the pointer.
  private struct LandingMark: View {
    let isShown: Bool

    var body: some View {
      Color.accentText.frame(width: 2, height: 24).opacity(isShown ? 1 : 0)
    }
  }

  /// A tab: its title, a mark when it has news, and its close button. Dragged to move it, clicked
  /// twice to name it, and files can be dropped on it, as on the Mac (#820).
  private struct DrawerTabButtons: View {
    let screen: TerminalsScreen
    let tab: DrawerSnapshot.Tab
    let isActive: Bool
    let startRenaming: @MainActor () -> Void
    @State private var redraws = 0

    init(
      screen: TerminalsScreen, tab: DrawerSnapshot.Tab, isActive: Bool,
      startRenaming: @escaping @MainActor () -> Void
    ) {
      self.screen = screen
      self.tab = tab
      self.isActive = isActive
      self.startRenaming = startRenaming
    }

    var body: some View {
      HStack(spacing: 0) {
        #if os(Windows)
          DrawerTabToggle(screen: screen, id: tab.id, startRenaming: startRenaming)
            .help(tab.title)
        #else
          Toggle(
            DrawerSnapshot.tabTitle(tab.title) + TerminalMark.of(tab.news),
            spoken: TerminalWords.spoken(tab),
            isOn: Binding(
              get: { isActive },
              set: { isOn in
                // The tab in front stays there: it is drawn on again.
                if isOn { screen.model.selectedDrawer?.activate(tab.id) } else { redraws += 1 }
              })
          )
          .toggleStyle(.button)
          .inspect(.onCreate) { [screen, id = tab.id, startRenaming] in
            NativeDrawerTab.connect($0, screen: screen, id: id, startRenaming: startRenaming)
          }
          .help(tab.title)
        #endif
        Button("×", spoken: TerminalWords.close(tab.title)) {
          screen.model.requestCloseDrawerTerminal(tab.id)
        }
        .help(TerminalWords.closeTerminal)
        // Its own width, whatever is left in the row: its label is cut to nothing otherwise.
        .fixedSize()
      }
    }
  }

  /// The mark of a terminal nobody is looking at, told apart by more than its colour (#231).
  enum TerminalMark {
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
            if let suggestion = failure.suggestion {
              Text(suggestion).foregroundColor(.secondaryText)
            }
          }
          Spacer()
          Button(TerminalWords.tryAgain) { screen.retry(terminal) }
        }
        .padding(8)
      } else if isStarting {
        Text(TerminalWords.starting).foregroundColor(.secondaryText).padding(4)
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
            SymbolButton(
              TerminalWords.presentation(showsTerminal: shown.agentTerminal != nil), look: .subtle
            ) {
              screen.model.togglePresentation()
            }
            .fixedSize()
          }
          let words = title(of: shown.drawer)
          SymbolButton(
            words, symbol: .terminal, look: .subtle, showsTitle: !words.isEmpty,
            isOn: shown.drawer?.isShown == true, spoken: TerminalWords.spoken(shown.drawer)
          ) {
            screen.toggleDrawer()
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
      guard let drawer else { return "" }
      return (drawer.count > 0 ? "\(drawer.count)" : "") + TerminalMark.of(drawer.attention)
    }
  }
#endif
