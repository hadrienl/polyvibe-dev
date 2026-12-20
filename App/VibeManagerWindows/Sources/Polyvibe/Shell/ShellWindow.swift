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
        HStack {
          Spacer()
          Button(SettingsForm.windowTitle.string) { openWindow(id: "settings") }
        }.padding(8)
        NavigationSplitView {
          SidebarView(shell: shell)
        } detail: {
          ShellDetail(
            session: shell.selectedSession, conversation: shell.conversation,
            themes: shell.themePair)
        }
      }
      .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
      .inspectWindow { shell.attach(window: $0) }
      .onAppear {
        shell.start()
      }
    }
  }

  /// The session selected: its name and its folder, over its conversation (#495). The
  /// conversation's view is the same native text view whichever session is selected: SwiftCrossUI
  /// makes it once, the reader writes the session's into it.
  private struct ShellDetail: View {
    @State var session: ModelMirror<ShellSessionRow?>
    @Environment(\.colorScheme) private var colorScheme
    @State var themes: ModelMirror<DesktopConversationThemes>
    let conversation: ConversationScreen

    init(
      session: ModelMirror<ShellSessionRow?>, conversation: ConversationScreen,
      themes: ModelMirror<DesktopConversationThemes>
    ) {
      _themes = State(wrappedValue: themes)
      _session = State(wrappedValue: session)
      self.conversation = conversation
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 4) {
          if let selected = session.value {
            HStack {
              if let icon = selected.icon { Image(icon).resizable().frame(width: 32, height: 32) }
              Text(selected.name).font(.headline)
            }
            if !selected.folder.isEmpty {
              Text(selected.folder).font(.caption).foregroundColor(.gray)
            }
          }
        }
        .padding(16)
        #if os(Windows)
          ZStack {
            let theme = colorScheme == .dark ? themes.value.dark : themes.value.light
            let color = theme.background
            Color(red: color.red, green: color.green, blue: color.blue)
            if let image = theme.backdrop.localImage {
              Image(image).resizable().opacity(1 - theme.backdrop.shownVeil)
            }
            ConversationContent(screen: conversation, themes: themes.value)
          }
        #else
          ConversationContent(screen: conversation, themes: themes.value)
        #endif
      }
    }
  }
#endif
