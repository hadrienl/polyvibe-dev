import SwiftCrossUI

#if os(Windows)
  import WinUIBackend
#elseif os(Linux)
  import GtkBackend
#endif

/// The main window's shape: the sessions on the left, the selected one's conversation on the
/// right, with its toolbar above and the field to write in below.
///
/// SwiftCrossUI lays out again, in Swift, every view under the one whose state changed, and has no
/// lazy stack. So each piece of state lives as low as it can (measured in the first proof on a real
/// Windows 11 machine: with the window's own state, a character typed laid 1,500 rows out again):
/// - the field's text in the composer, which alone is laid out again at each character;
/// - the selection in a model the detail observes and the sidebar only writes to;
/// - the sessions in a model only the sidebar observes;
/// - the open panel in the detail.
///
/// The window holds its two models without observing them (a view observes what it holds in
/// `@State`, and would lay everything out again at each change): they are made once, outside the
/// views.
struct ProofWindow: View {
  let sessions = ProofModels.sessions
  let selection = ProofModels.selection

  var body: some View {
    // Inspected through a stack around it: WinUIBackend's own `NavigationSplitView.inspect` hands
    // its action a `SplitView`, but the widget is the panel that holds it, and the cast is fatal.
    VStack(spacing: 0) {
      NavigationSplitView {
        SessionSidebar(sessions: sessions, selection: selection)
      } detail: {
        ProofDetail(selection: selection, sessions: sessions)
      }
    }
    .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
    .inspectWindow { window in
      ProofRun.shared.attach(window: window)
    }
    .onAppear {
      ProofRun.shared.recordAppear()
    }
  }
}

/// The sessions. It observes the list of sessions, not the selection.
private struct SessionSidebar: View {
  @State var sessions: ProofSessions
  let selection: ProofSelection

  init(sessions: ProofSessions, selection: ProofSelection) {
    _sessions = State(wrappedValue: sessions)
    self.selection = selection
  }

  /// SwiftCrossUI's List does not scroll by itself: without a scroll view, the window's least height
  /// would be every row's.
  var body: some View {
    ScrollView {
      // Proposed its width and any height, whatever the window's size: laid out again only when
      // the sessions change, not at each step of a resize.
      LayoutMemo(version: sessions.all.map(\.id)) {
        List(sessions.all, selection: selectionBinding, rowContent: SessionRow.init)
      }
    }
    .frame(minWidth: Double(ProofLayout.sidebarWidth))
    .inspect(.afterUpdate) { _ in ProofRun.shared.committed(.newSession) }
    .onAppear {
      ProofRun.shared.selectSession = { index in
        let all = sessions.all
        if !all.isEmpty { selectionBinding.wrappedValue = all[index % all.count].id }
      }
    }
  }

  /// The list's selection, read when the sidebar is laid out and written when a row is clicked;
  /// timed from the click to the end of the update it causes.
  private var selectionBinding: Binding<Int?> {
    Binding(
      get: { selection.session?.id },
      set: { id in
        guard let id, id != selection.session?.id,
          let session = sessions.all.first(where: { $0.id == id })
        else { return }
        ProofRun.shared.began(.sessionChange)
        selection.select(session)
      })
  }
}

/// The selected session: its toolbar, its conversation, the field to write in, and the panel the
/// toolbar opens.
private struct ProofDetail: View {
  @State var selection: ProofSelection
  let sessions: ProofSessions
  @State var panel: ProofPanel?

  init(selection: ProofSelection, sessions: ProofSessions) {
    _selection = State(wrappedValue: selection)
    self.sessions = sessions
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      HStack(spacing: 0) {
        ConversationView(selection: selection)
        if let panel {
          Divider()
          PanelView(panel: panel) { setPanel(nil) }
            .frame(width: Double(panel.width))
        }
      }
      Divider()
      Composer(selection: selection)
      MeasuresLine()
    }
    .onAppear {
      ProofRun.shared.addSession = { addSession() }
      ProofRun.shared.toggleTerminal = { setPanel(panel == .terminal ? nil : .terminal) }
      if ProofPanel.terminalOpensAtLaunch { setPanel(.terminal) }
    }
    .inspect(.afterUpdate) { _ in
      ProofRun.shared.committed(.sessionChange)
      ProofRun.shared.committed(.earlierMessages)
      ProofRun.shared.committed(.panel)
    }
  }

  private var title: String {
    selection.session?.title ?? "Polyvibe"
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text("\(selection.messageCount) messages").font(.caption).foregroundColor(.gray)
      }
      Spacer()
      SwiftCrossUI.Button(panel == .terminal ? "Fermer le terminal" : "Terminal") {
        setPanel(panel == .terminal ? nil : .terminal)
      }
      SwiftCrossUI.Button(panel == .browser ? "Fermer le navigateur" : "Browser") {
        setPanel(panel == .browser ? nil : .browser)
      }
      SwiftCrossUI.Button("New session") { addSession() }
        .proofSuggestedAction()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  /// A session at the top of the sidebar, opened.
  private func addSession() {
    ProofRun.shared.began(.newSession)
    selection.select(sessions.add())
  }

  private func setPanel(_ newPanel: ProofPanel?) {
    ProofRun.shared.began(.panel)
    panel = newPanel
  }
}

/// The conversation: the messages laid out, with older ones loaded on request at the top.
private struct ConversationView: View {
  let selection: ProofSelection

  var body: some View {
    ScrollView {
      // Laid out again when the conversation or its width changes, not when only its height does.
      LayoutMemo(version: [
        selection.session?.id ?? -1, selection.firstShown, selection.messageCount,
      ]) {
        VStack(alignment: .leading, spacing: 12) {
          if selection.hasEarlierMessages {
            HStack {
              Spacer()
              SwiftCrossUI.Button("Messages précédents") { loadEarlier() }
              Spacer()
            }
          }
          ForEach(selection.shownMessages, MessageRow.init)
        }
        .padding(16)
      }
    }
    .inspect(.onCreate) { scrollView in
      ProofRun.shared.attach(scrollView: scrollView)
      // Older messages load as the conversation is scrolled to its top, as the Mac's does.
      NativeHooks.observeScrolledToTop(scrollView) {
        if selection.hasEarlierMessages { loadEarlier() }
      }
    }
    .inspect(.afterUpdate) { _ in
      ProofRun.shared.conversationCommitted(
        session: selection.session?.id, lastMessage: selection.messageCount)
    }
    .onAppear {
      ProofRun.shared.loadEarlierMessages =
        ProofContent.pageSize == nil ? nil : { loadEarlier() }
    }
  }

  private func loadEarlier() {
    guard selection.hasEarlierMessages else { return }
    ProofRun.shared.began(.earlierMessages)
    ProofRun.shared.keepPositionAfterLoadingEarlier()
    selection.loadEarlier()
  }
}

/// The field to write in. Its text is its own state: a character typed lays out the composer only.
private struct Composer: View {
  let selection: ProofSelection
  @State var draft = ""

  var body: some View {
    HStack(spacing: 8) {
      SwiftCrossUI.TextField("Message the agent", text: draftBinding)
        .inspect(.onCreate) { ProofRun.shared.attach(textField: $0) }
        .inspect(.afterUpdate) { _ in ProofRun.shared.committed(.keystroke) }
      SwiftCrossUI.Button("Send") { send() }
        .proofSuggestedAction()
    }
    .padding(12)
  }

  /// The field's text, timed from each change to the update it causes.
  private var draftBinding: Binding<String> {
    Binding(
      get: { draft },
      set: { newValue in
        if newValue != draft { ProofRun.shared.began(.keystroke) }
        draft = newValue
      })
  }

  /// The message joins the conversation, at its end, as the user's.
  private func send() {
    let text = draft
    draft = ""
    selection.send(text)
  }
}

/// Where the measures are written, at the bottom of the window, with a button that shows the file.
private struct MeasuresLine: View {
  var body: some View {
    HStack(spacing: 8) {
      Text("Mesures : \(ProofRun.shared.measuresPath)").font(.caption).foregroundColor(.gray)
      Spacer()
      SwiftCrossUI.Button("Afficher le fichier") {
        NativeHooks.reveal(path: ProofRun.shared.measuresPath)
      }
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 6)
  }
}

/// The Terminal or Browser panel. The terminal is a shell (#503); the proof has no browser, and
/// says so.
private struct PanelView: View {
  let panel: ProofPanel
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(panel.title).font(.headline)
        Spacer()
        SwiftCrossUI.Button("Fermer") { close() }
      }
      #if os(Linux) || os(Windows)
        if panel == .terminal {
          TerminalPanelContent()
        } else {
          Text(panel.explanation).foregroundColor(.gray)
          Spacer()
        }
      #else
        Text(panel.explanation).foregroundColor(.gray)
        Spacer()
      #endif
    }
    .padding(16)
  }
}

private struct SessionRow: View {
  let session: ProofContent.Session

  var body: some View {
    ProofRun.sessionRowsLaidOut += 1
    return VStack(alignment: .leading, spacing: 2) {
      Text(session.title)
      Text("\(session.project) · \(session.state)").font(.caption).foregroundColor(.gray)
    }
    .padding(.vertical, 4)
  }
}

private struct MessageRow: View {
  let message: ProofContent.Message

  var body: some View {
    ProofRun.messageRowsLaidOut += 1
    return VStack(alignment: .leading, spacing: 4) {
      Text(message.author).font(.caption).foregroundColor(.gray)
      Text(message.text)
    }
    .padding(10)
    .proofCard()
  }
}
