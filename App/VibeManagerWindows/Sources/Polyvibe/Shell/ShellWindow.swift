#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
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

    var body: some View {
      // Inspected through a stack around it, as the proof does: WinUIBackend hands the split
      // view's action a widget that is not the split view.
      VStack(spacing: 0) {
        #if os(Windows)
          AnnouncerView()
          // One row, as Windows 11's own applications have it; on Linux these are in the header bar.
          HStack(spacing: 4) {
            ShellMenuBar(menus: shell.menus)
            SymbolButton(
              QuickOpenForm.title, symbol: .search, look: .subtle, showsTitle: false
            ) { shell.environment.appModel.presentQuickOpen() }
            SymbolButton(
              SettingsForm.windowTitle.string, symbol: .settings, look: .subtle, showsTitle: false
            ) { openWindow(id: "settings") }
          }
          .padding(.trailing, 8)
        #endif
        NavigationSplitView {
          VStack(spacing: 0) {
            SidebarView(shell: shell)
            RequestPaletteView(requests: shell.creation.requests, palette: shell.creation.palette)
          }
          .surface(.sidebar)
        } detail: {
          VStack(spacing: 0) {
            SessionStageView(sections: shell.stages)
            CreationStage(shell.creation) {
              ShellDetail(
                model: shell.environment.appModel, session: shell.selectedSession,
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
      .surface(.window)
      .inspect(.onCreate) {
        NativeHooks.prepareSplitView($0, sidebarWidth: Look.sidebarWidth)
      }
      .inspectWindow { [isDark = colorScheme == .dark] in
        shell.attach(window: $0)
        #if os(Windows)
          NativeLook.colorTitleBar(of: $0, isDark: isDark)
        #else
          _ = isDark
        #endif
        NativeHooks.fitContent(of: $0)
      }
      .onAppear {
        let openWindow = openWindow
        let openSettings: @MainActor () -> Void = { openWindow(id: "settings") }
        shell.openSettings = openSettings
        shell.creation.screen.openSettings = openSettings
        shell.start()
      }
    }
  }

  /// The session selected: its name and its folder, over its conversation (#495). The
  /// conversation's view is the same native text view whichever session is selected: SwiftCrossUI
  /// makes it once, the reader writes the session's into it.
  private struct ShellDetail: View {
    @State var session: ModelMirror<ShellSessionRow?>
    @State var themes: ModelMirror<DesktopConversationThemes>
    @State private var welcome: ModelMirror<WelcomeState?>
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
      model: AppModel, session: ModelMirror<ShellSessionRow?>,
      composer: ModelMirror<ComposerSnapshot?>, conversation: ConversationScreen,
      requests: CreationShell, themes: ModelMirror<DesktopConversationThemes>,
      inspector: InspectorScreen,
      terminals: TerminalsScreen, web: WebPanel?
    ) {
      self.model = model
      self.composer = composer
      _welcome = State(wrappedValue: ModelMirror { WelcomeState(model) })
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
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            if let selected = session.value {
              HStack {
                if let icon = selected.icon {
                  Image(icon).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 32, height: 32)
                }
                Text(selected.name).font(.ui(.headline))
              }
              if !selected.folder.isEmpty {
                Text(selected.folder).font(.ui(.caption)).foregroundColor(.secondaryText)
              }
            }
          }
          Spacer()
          NotesButton(screen: inspector)
        }
        .padding(16)
        SessionArea(
          screen: terminals, conversation: conversation, themes: themes.value, web: web,
          requestHeight: ConversationRequestView.height(of: requestCard.value)
        ) {
          if let selected = session.value, let model = conversation.reader.model,
            model.sessionID == selected.id
          {
            ConversationRequestView(
              requests: requests.requests, card: requests.conversationCard)
            DesktopComposer(model: model, snapshot: composer, screen: conversation)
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
          Text(CreationWording.noSessionMessage).foregroundColor(.secondaryText)
            .multilineTextAlignment(.center)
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
