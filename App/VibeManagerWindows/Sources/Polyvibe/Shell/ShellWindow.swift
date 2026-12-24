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

    var body: some View {
      // Inspected through a stack around it, as the proof does: WinUIBackend hands the split
      // view's action a widget that is not the split view.
      VStack(spacing: 0) {
        #if os(Windows)
          AnnouncerView()
          ShellMenuBar(menus: shell.menus)
        #endif
        HStack {
          CreationButtons(model: shell.environment.appModel)
          Spacer()
          Button(SettingsForm.windowTitle.string) { openWindow(id: "settings") }
        }.padding(8)
        NavigationSplitView {
          VStack(spacing: 0) {
            SidebarView(shell: shell)
            RequestPaletteView(requests: shell.creation.requests, palette: shell.creation.palette)
          }
        } detail: {
          VStack(spacing: 0) {
            SessionStageView(sections: shell.stages)
            CreationStage(shell.creation) {
              ShellDetail(
                session: shell.selectedSession, conversation: shell.conversation,
                themes: shell.themePair, inspector: shell.inspector, terminals: shell.terminals,
                web: shell.web)
            }
          }
        }
      }
      .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
      .inspectWindow {
        shell.attach(window: $0)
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
    let conversation: ConversationScreen
    let inspector: InspectorScreen
    let terminals: TerminalsScreen
    let web: WebPanel?

    init(
      session: ModelMirror<ShellSessionRow?>, conversation: ConversationScreen,
      themes: ModelMirror<DesktopConversationThemes>, inspector: InspectorScreen,
      terminals: TerminalsScreen, web: WebPanel?
    ) {
      _themes = State(wrappedValue: themes)
      _session = State(wrappedValue: session)
      self.conversation = conversation
      self.inspector = inspector
      self.terminals = terminals
      self.web = web
    }

    var body: some View {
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
          screen: terminals, conversation: conversation, themes: themes.value, web: web
        ) {
          if let selected = session.value, let model = conversation.reader.model,
            model.sessionID == selected.id
          {
            if let snapshot = selected.composer {
              DesktopComposer(model: model, snapshot: snapshot, screen: conversation)
            }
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
#endif
