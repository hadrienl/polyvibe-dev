#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #elseif os(Linux)
    import GtkBackend
  #endif

  /// The main window: the sidebar on the left (#494), the session selected on the right, until
  /// its conversation is ported (#495). Its state lives as low as it can, as the proof measured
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
          ShellDetail(session: shell.selectedSession)
        }
      }
      .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
      .inspectWindow { shell.attach(window: $0) }
      .onAppear {
        shell.start()
      }
    }
  }

  /// The session selected: its name and its folder, until its conversation is ported (#495).
  private struct ShellDetail: View {
    @State var session: ModelMirror<ShellSessionRow?>

    init(session: ModelMirror<ShellSessionRow?>) {
      _session = State(wrappedValue: session)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        if let selected = session.value {
          Text(selected.name).font(.headline)
          if !selected.folder.isEmpty {
            Text(selected.folder).font(.caption).foregroundColor(.gray)
          }
        }
        Spacer()
      }
      .padding(16)
    }
  }
#endif
