#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #elseif os(Linux)
    import GtkBackend
  #endif

  /// The main window: the sessions on the left, the one selected on the right. What each shows
  /// grows with the tickets that port them (#494 the sidebar, #495 the conversation); its state
  /// lives as low as it can, as the proof measured (#491): the sidebar observes the sessions and
  /// the selection, the detail the session selected.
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
          ShellSidebar(shell: shell)
        } detail: {
          ShellDetail(session: shell.selectedSession, conversation: shell.conversation)
        }
      }
      .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
      .inspectWindow { shell.attach(window: $0) }
      .onAppear {
        shell.start()
      }
    }
  }

  /// The sessions, by name, each with the folder it works in. It observes the selection too: one
  /// the model changes — restored at launch, a session created or archived, a shortcut — is shown
  /// as one clicked is.
  private struct ShellSidebar: View {
    @State var sessions: ModelMirror<[ShellSessionRow]>
    @State var selection: ModelMirror<SessionID?>
    let shell: Shell

    init(shell: Shell) {
      _sessions = State(wrappedValue: shell.sessions)
      _selection = State(wrappedValue: shell.selection)
      self.shell = shell
    }

    /// SwiftCrossUI's list does not scroll by itself (#491).
    var body: some View {
      ScrollView {
        List(sessions.value, selection: selectionBinding, rowContent: SidebarRow.init)
      }
      .frame(minWidth: 260)
    }

    private var selectionBinding: Binding<SessionID?> {
      Binding(
        get: { selection.value },
        set: { id in shell.select(id) })
    }
  }

  private struct SidebarRow: View {
    let session: ShellSessionRow

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        Text(session.name)
        if !session.folder.isEmpty {
          Text(session.folder).font(.caption).foregroundColor(.gray)
        }
      }
      .padding(.vertical, 4)
    }
  }

  /// The session selected: its name and its folder, over its conversation (#495). The
  /// conversation's view is the same native text view whichever session is selected: SwiftCrossUI
  /// makes it once, the reader writes the session's into it.
  private struct ShellDetail: View {
    @State var session: ModelMirror<ShellSessionRow?>
    let conversation: ConversationScreen

    init(session: ModelMirror<ShellSessionRow?>, conversation: ConversationScreen) {
      _session = State(wrappedValue: session)
      self.conversation = conversation
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 4) {
          if let selected = session.value {
            Text(selected.name).font(.headline)
            if !selected.folder.isEmpty {
              Text(selected.folder).font(.caption).foregroundColor(.gray)
            }
          }
        }
        .padding(16)
        ConversationContent(screen: conversation)
      }
    }
  }
#endif
