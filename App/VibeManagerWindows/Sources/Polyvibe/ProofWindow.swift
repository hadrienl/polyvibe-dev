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
      // SwiftCrossUI's List does not scroll by itself: without a scroll view, the window's least
      // height would be every row's.
      ScrollView {
        List(ProofContent.sessions, selection: $selection) { session in
          SessionRow(session: session)
        }
      }
      .frame(minWidth: Double(ProofLayout.sidebarWidth))
    } detail: {
      VStack(spacing: 0) {
        toolbar
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(ProofContent.messages) { message in
              MessageRow(message: message)
            }
          }
          .padding(16)
        }
        .inspect { ProofRun.shared.attach(scrollView: $0) }
        Divider()
        composer
      }
    }
    .inspectWindow { window in
      ProofRun.shared.attach(window: window)
    }
    .onAppear {
      ProofRun.shared.recordAppear()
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
        Text("\(ProofContent.messageCount) messages").font(.caption).foregroundColor(.gray)
      }
      Spacer()
      Button("Terminal") {}
      Button("Browser") {}
      Button("New session") {}
        .proofSuggestedAction()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private var composer: some View {
    HStack(spacing: 8) {
      TextField("Message the agent", text: $draft)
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
