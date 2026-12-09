import SwiftCrossUI

#if os(Windows)
  import WinUIBackend
#elseif os(Linux)
  import GtkBackend
#endif

/// The main window's shape: the sessions on the left, the selected one's conversation on the
/// right, with its toolbar above and the field to write in below.
struct ProofWindow: View {
  @State var selection: Int? = 0
  @State var draft = ""

  var body: some View {
    NavigationSplitView {
      sidebar
    } detail: {
      detail
    }
    .inspectWindow { window in
      ProofRun.shared.attach(window: window)
    }
    .onAppear {
      ProofRun.shared.selectSession = { index in selectionBinding.wrappedValue = index }
      ProofRun.shared.recordAppear()
    }
  }

  /// The sidebar's selection, timed from the list's change to the update it causes.
  private var selectionBinding: Binding<Int?> {
    Binding(
      get: { selection },
      set: { newValue in
        if newValue != selection { ProofRun.shared.began(.sessionChange) }
        selection = newValue
      })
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

  /// SwiftCrossUI's List does not scroll by itself: without a scroll view, the window's least height
  /// would be every row's.
  private var sidebar: some View {
    ScrollView {
      List(ProofContent.sessions, selection: selectionBinding, rowContent: SessionRow.init)
    }
    .frame(minWidth: Double(ProofLayout.sidebarWidth))
  }

  private var detail: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(ProofContent.messages, MessageRow.init)
        }
        .padding(16)
      }
      .inspect { ProofRun.shared.attach(scrollView: $0) }
      Divider()
      composer
      Text("Mesures : \(ProofRun.shared.measuresPath)").font(.caption).foregroundColor(.gray)
        .padding(.horizontal, 12).padding(.bottom, 6)
    }
  }

  private var title: String {
    guard let selection else { return "Polyvibe" }
    return ProofContent.sessions[selection].title
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
          .inspect(.afterUpdate) { _ in ProofRun.shared.committed(.sessionChange) }
        Text("\(ProofContent.messageCount) messages").font(.caption).foregroundColor(.gray)
      }
      Spacer()
      // The proof's buttons do nothing: only their look and their layout are judged.
      Button("Terminal") { /* nothing */  }
      Button("Browser") { /* nothing */  }
      Button("New session") { /* nothing */  }
        .proofSuggestedAction()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private var composer: some View {
    HStack(spacing: 8) {
      TextField("Message the agent", text: draftBinding)
        .inspect(.onCreate) { ProofRun.shared.attach(textField: $0) }
        .inspect(.afterUpdate) { _ in ProofRun.shared.committed(.keystroke) }
      Button("Send") { draft = "" }
        .proofSuggestedAction()
    }
    .padding(12)
  }
}

private struct SessionRow: View {
  let session: ProofContent.Session

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(session.title)
      Text("\(session.project) · \(session.state)").font(.caption).foregroundColor(.gray)
    }
    .padding(.vertical, 4)
  }
}

private struct MessageRow: View {
  let message: ProofContent.Message

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(message.author).font(.caption).foregroundColor(.gray)
      Text(message.text)
    }
    .padding(10)
    .proofCard()
  }
}
