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
          ShellMenuBar(menus: shell.menus)
        #endif
        HStack {
          QuitQuestionView(question: shell.inspector.quitQuestion)
          Button(CreationWording.newSession) {
            shell.environment.appModel.beginNewSession()
          }
          Button(QuickOpenForm.title) { shell.environment.appModel.presentQuickOpen() }
          Spacer()
          Button(SettingsForm.windowTitle.string) { openWindow(id: "settings") }
        }.padding(8)
        NavigationSplitView {
          VStack(spacing: 0) {
            SidebarView(shell: shell)
            RequestPaletteView(requests: shell.requests, palette: shell.requestPalette)
          }
        } detail: {
          ShellDetail(
            session: shell.selectedSession, conversation: shell.conversation,
            themes: shell.themePair, inspector: shell.inspector, creation: shell.creation,
            failure: shell.failure)
        }
      }
      .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
      .inspectWindow { shell.attach(window: $0) }
      .onAppear {
        let openWindow = openWindow
        shell.creation.openSettings = { openWindow(id: "settings") }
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
    let creation: CreationScreen
    @State var stage: ModelMirror<MainStage>
    @State var failure: ModelMirror<FailureNotice?>

    init(
      session: ModelMirror<ShellSessionRow?>, conversation: ConversationScreen,
      themes: ModelMirror<DesktopConversationThemes>, inspector: InspectorScreen,
      creation: CreationScreen, failure: ModelMirror<FailureNotice?>
    ) {
      _themes = State(wrappedValue: themes)
      _session = State(wrappedValue: session)
      self.conversation = conversation
      self.inspector = inspector
      self.creation = creation
      _stage = State(wrappedValue: creation.stage)
      _failure = State(wrappedValue: failure)
    }

    var body: some View {
      let isCovered = stage.value.isShown
      ZStack {
        // Kept in the window under a draft, and hidden: its native views are made once.
        sessionDetail
          .inspect(.afterUpdate) { NativeInput.setShown(!isCovered, $0) }
        if isCovered {
          MainStageView(screen: creation, stage: stage.value)
        }
      }
    }

    private var sessionDetail: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            if let selected = session.value {
              HStack {
                if let icon = selected.icon {
                  Image(icon).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 32, height: 32)
                }
                Text(selected.name).font(.headline)
              }
              if !selected.folder.isEmpty {
                Text(selected.folder).font(.caption).foregroundColor(.gray)
              }
            }
          }
          Spacer()
          NotesButton(screen: inspector)
        }
        .padding(16)
        if let notice = failure.value {
          FailureView(notice: notice, model: creation.model)
        }
        ConversationContent(screen: conversation, themes: themes.value)
        if let selected = session.value, let model = conversation.reader.model,
          model.sessionID == selected.id
        {
          if let snapshot = selected.composer {
            DesktopComposer(model: model, snapshot: snapshot, screen: conversation)
          }
        }
        InspectorBar(screen: inspector)
      }
    }
  }
#endif
