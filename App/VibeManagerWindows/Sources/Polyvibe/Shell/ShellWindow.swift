#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #elseif os(Linux)
    import GtkBackend
  #endif

  /// The main window: the sidebar on the left (#494), the selected session’s conversation on the
  /// right (#495). Its state lives as low as it can, as the proof measured
  /// (#491): the sidebar's list is given its lines by its driver, the views around it observe what
  /// they show, the detail the session selected.
  struct ShellWindow: View {
    let shell: Shell
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    #if os(Windows)
      @State private var titleBar = TitleBarParts()
      @State private var titleBarContent: Latest<ShellTitleBarContent>
      @State private var sidebarFrame: ModelMirror<SidebarFrame>
    #endif

    init(shell: Shell) {
      self.shell = shell
      #if os(Windows)
        _titleBarContent = State(wrappedValue: Latest(Self.titleBarContent(shell) {}))
        _sidebarFrame = State(wrappedValue: shell.sidebarColumn.frame)
      #endif
    }

    #if os(Windows)
      private static func titleBarContent(
        _ shell: Shell, openSettings: @escaping @MainActor () -> Void
      ) -> ShellTitleBarContent {
        ShellTitleBarContent(
          isSidebarShown: shell.sidebarColumn.isShown,
          toggleSidebar: { shell.sidebarColumn.toggle() },
          search: { shell.environment.appModel.presentQuickOpen() }, openSettings: openSettings)
      }
    #endif

    var body: some View {
      VStack(spacing: 0) {
        #if os(Windows)
          AnnouncerView()
          // On Linux, these are in the header bar.
          let _ = sidebarFrame.value.isShown
          let _ =
            titleBarContent.value = Self.titleBarContent(shell) { [openWindow] in
              SettingsPresence.shared.open { openWindow(id: "settings") }
            }
          ShellTitleBar(parts: titleBar, menus: shell.menus, latest: titleBarContent)
        #endif
        ShellColumns(shell.sidebarColumn) {
          sidebar
        } detail: {
          detail
        }
      }
      .inspect(.onCreate) { content in
        #if os(Windows)
          titleBar.keepBottom(of: content)
        #else
          _ = content
        #endif
      }
      .surface(.window)
      .inspectWindow { [isDark = colorScheme == .dark] in
        #if os(Windows)
          titleBar.attach(to: $0)
          titleBar.dress($0, isDark: isDark)
        #else
          _ = isDark
        #endif
        shell.attach(window: $0)
        NativeHooks.fitContent(of: $0)
      }
      .onAppear {
        let openWindow = openWindow
        let openSettings: @MainActor () -> Void = {
          shell.environment.diagnostics.step("ui.settingsOpened") {
            SettingsPresence.shared.open { openWindow(id: "settings") }
          }
        }
        shell.openSettings = openSettings
        shell.creation.screen.openSettings = openSettings
        shell.start()
      }
    }

    private var sidebar: some View {
      VStack(spacing: 0) {
        SidebarView(shell: shell)
        RequestPaletteView(requests: shell.creation.requests, palette: shell.creation.palette)
      }
    }

    private var detail: some View {
      VStack(spacing: 0) {
        SessionStageView(sections: shell.stages)
        CreationStage(shell.creation) {
          ShellDetail(
            model: shell.environment.appModel, welcome: shell.welcome,
            session: shell.selectedSession,
            composer: shell.composer,
            conversation: shell.conversation,
            requests: shell.creation, themes: shell.themePair, inspector: shell.inspector,
            terminals: shell.terminals,
            web: shell.web)
        }
      }
      .surface(.content)
    }
  }

  /// The session selected: its name and its folder, over its conversation (#495). The
  /// conversation's view is the same native text view whichever session is selected: SwiftCrossUI
  /// makes it once, the reader writes the session's into it.
  private struct ShellDetail: View {
    @State var session: ModelMirror<ShellSessionRow?>
    @State var themes: ModelMirror<DesktopConversationThemes>
    @State var welcome: ModelMirror<WelcomeState?>
    @State private var requestCard: ModelMirror<RequestCardForm?>
    let model: AppModel
    /// Handed to the composer, which alone observes it.
    let composer: ModelMirror<ComposerSnapshot?>
    let conversation: ConversationScreen
    let requests: CreationShell
    let inspector: InspectorScreen
    let terminals: TerminalsScreen
    let web: WebPanel?

    init(
      model: AppModel, welcome: ModelMirror<WelcomeState?>, session: ModelMirror<ShellSessionRow?>,
      composer: ModelMirror<ComposerSnapshot?>, conversation: ConversationScreen,
      requests: CreationShell, themes: ModelMirror<DesktopConversationThemes>,
      inspector: InspectorScreen,
      terminals: TerminalsScreen, web: WebPanel?
    ) {
      self.model = model
      self.composer = composer
      _welcome = State(wrappedValue: welcome)
      _themes = State(wrappedValue: themes)
      _session = State(wrappedValue: session)
      self.conversation = conversation
      self.requests = requests
      _requestCard = State(wrappedValue: requests.conversationCard)
      self.inspector = inspector
      self.terminals = terminals
      self.web = web
    }

    var body: some View {
      let welcome = welcome.value
      ZStack {
        // Hidden and not taken away: the conversation's native view is made once.
        detail.inspect(.afterUpdate) { NativeInput.setShown(welcome == nil, $0) }
        if let welcome { WelcomeView(state: welcome, model: model) }
      }
    }

    private var detail: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Look.medium) {
          if let selected = session.value {
            SessionBadge(line: selected.line, icon: selected.icon)
            VStack(alignment: .leading, spacing: 2) {
              Text(selected.name).font(.ui(.headline)).lineLimit(1)
              HStack(spacing: 6) {
                Text("●").font(.ui(.caption)).foregroundColor(Self.color(of: selected.line.tone))
                Text(
                  [selected.line.status, selected.line.detail, selected.folder]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                )
                .font(.ui(.caption)).foregroundColor(.secondaryText).lineLimit(1)
              }
            }
          }
          Spacer()
          NotesButton(screen: inspector)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        Hairline()
        SessionArea(
          screen: terminals, conversation: conversation, themes: themes.value, web: web,
          requestHeight: ConversationRequestView.height(of: requestCard.value)
        ) {
          if let selected = session.value, let model = conversation.reader.model,
            model.sessionID == selected.id
          {
            ConversationRequestView(
              requests: requests.requests, card: requests.conversationCard,
              themes: themes.value)
            DesktopComposer(
              model: model, snapshot: composer, screen: conversation, themes: themes.value)
          }
        }
        HStack(spacing: 0) {
          InspectorBar(screen: inspector)
          TerminalsButtons(screen: terminals).padding(8)
        }
        .inspect(.onCreate) { [terminals, inspector] bar in
          terminals.barDrawn = { inspector.barFitting.drawn }
          terminals.barEdges = { [weak bar] in
            guard let bar, let top = NativeDrawerTab.point(of: bar, x: 0, y: 0)?.y,
              let bottom = NativeDrawerTab.point(of: bar, x: 0, y: 1)?.y,
              let window = NativeDrawerTab.windowHeight(of: bar)
            else { return nil }
            return (height: bottom - top, under: window - bottom)
          }
        }
      }
    }
  }

  extension ShellDetail {
    fileprivate static func color(of tone: SidebarTone) -> Color {
      switch tone {
      case .secondary: .secondaryText
      case .active: .accentText
      case .attention: .warningText
      case .error: .errorText
      }
    }
  }

  /// Why there is no conversation to show.
  enum WelcomeState: Equatable {
    /// Not one session yet.
    case firstSession
    /// Sessions, none of them selected.
    case nothingSelected

    /// `nil` when a session is selected, and until the sessions are read.
    @MainActor
    init?(_ model: AppModel) {
      guard model.isLoaded, model.selectedSessionID == nil else { return nil }
      self = model.sessions.isEmpty ? .firstSession : .nothingSelected
    }
  }

  /// In a conversation's place when there is none: the Mac's empty window.
  private struct WelcomeView: View {
    let state: WelcomeState
    let model: AppModel

    var body: some View {
      VStack(spacing: Look.medium) {
        SymbolView(.sessions, size: 48, tone: .secondary)
        if state == .firstSession {
          Text(CreationWording.noSessionTitle).font(.ui(.title2))
          Text(CreationWording.noSessionMessage).centred().foregroundColor(.secondaryText)
        }
        SymbolButton(CreationWording.newSession, symbol: .add, look: .accent) {
          model.beginNewSession()
        }
        .padding(.top, Look.small)
      }
      .padding(Look.large)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
#endif
