import Foundation
import SwiftCrossUI

/// The window's models, made once: the window's body is computed again at each update of its
/// scene, and models made there would be new ones each time.
@MainActor
enum ProofModels {
  static let sessions = ProofSessions()
  static let selection = ProofSelection(session: ProofContent.sessions.first)
}

/// The sessions of the sidebar. Only the sidebar observes it: a session added redraws the sidebar,
/// nothing else.
final class ProofSessions: SwiftCrossUI.ObservableObject {
  let didChange = SwiftCrossUI.Publisher()
  var all: [ProofContent.Session] = ProofContent.sessions { didSet { didChange.send() } }

  /// « New session »: a session at the top of the list, as the Mac adds one.
  func add() -> ProofContent.Session {
    let session = ProofContent.Session(
      id: (all.map(\.id).max() ?? -1) + 1,
      title: "New session #\(all.count + 1)",
      project: "polyvibe",
      state: "Idle")
    all.insert(session, at: 0)
    return session
  }
}

/// The session shown and the part of its conversation laid out. The detail observes it; the
/// sidebar only writes to it, so that choosing a session does not lay its 500 rows out again (the
/// native list already shows the row clicked).
///
/// The conversation is paged: its last `pageSize` messages are laid out, and each request for
/// older ones — scrolling to the top, or the button there — adds `pageSize` more above.
/// SwiftCrossUI has no lazy stack: every row in the conversation is laid out at every update of
/// the detail, so the rows are kept to what was asked for.
final class ProofSelection: SwiftCrossUI.ObservableObject {
  let didChange = SwiftCrossUI.Publisher()
  private(set) var session: ProofContent.Session? { didSet { didChange.send() } }
  /// The index of the first message laid out.
  private(set) var firstShown = 0 { didSet { didChange.send() } }
  /// Messages sent from the field, after the session's own.
  private(set) var sent: [Int: [String]] = [:] { didSet { didChange.send() } }

  init(session: ProofContent.Session?) {
    self.session = session
    firstShown = Self.firstOfLastPage
  }

  static var firstOfLastPage: Int {
    ProofContent.pageSize.map { max(ProofContent.messageCount - $0, 0) } ?? 0
  }

  var hasEarlierMessages: Bool { firstShown > 0 }

  /// The messages laid out, oldest first.
  var shownMessages: [ProofContent.Message] {
    guard let session else { return [] }
    let own = (firstShown..<ProofContent.messageCount).map {
      ProofContent.message(at: $0, in: session.id)
    }
    let mine = (sent[session.id] ?? []).enumerated().map { offset, text in
      ProofContent.Message(
        id: ProofContent.messageCount + offset, fromUser: true, author: "You", text: text)
    }
    return own + mine
  }

  var messageCount: Int {
    ProofContent.messageCount + (session.map { sent[$0.id]?.count ?? 0 } ?? 0)
  }

  func select(_ newSession: ProofContent.Session) {
    guard newSession.id != session?.id else { return }
    firstShown = Self.firstOfLastPage
    session = newSession
  }

  func loadEarlier() {
    guard let pageSize = ProofContent.pageSize, firstShown > 0 else { return }
    firstShown = max(firstShown - pageSize, 0)
  }

  func send(_ text: String) {
    guard let session, !text.isEmpty else { return }
    sent[session.id, default: []].append(text)
  }
}

/// The panel the Terminal and Browser buttons open beside the conversation.
enum ProofPanel: Equatable {
  case terminal
  case browser

  var title: String {
    switch self {
    case .terminal: "Terminal"
    case .browser: "Browser"
    }
  }

  var explanation: String {
    switch self {
    case .terminal: "Preuve : pas de terminal ici."
    case .browser: "Preuve : pas encore de vue web."
    }
  }

  /// Wide enough for 80 columns where the panel holds a terminal (#503).
  var width: Int {
    #if os(Linux) || os(Windows)
      self == .terminal ? ProofLayout.terminalPanelWidth : ProofLayout.panelWidth
    #else
      ProofLayout.panelWidth
    #endif
  }

  /// `POLYVIBE_PROOF_TERMINAL`: the terminal panel open at the launch, for the CI (#503).
  static let terminalOpensAtLaunch =
    ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL"] != nil
}
