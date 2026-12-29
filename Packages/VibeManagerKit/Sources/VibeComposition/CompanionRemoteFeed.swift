import CompanionCore
import Foundation
import VibeApplication
import VibeDomain

/// What the phones read, served away from the main actor (#919): a Mac busy laying out its window
/// held every `hello` and `show` minutes behind it, and the phone showed nothing meanwhile.
///
/// A phone saying hello is welcomed at once, with the last list of sessions known. The
/// conversation it shows is the one the follow of its transcripts publishes — the follow its
/// model reads, shared rather than read again, or started here for a session the Mac does not
/// show —, made into what the phone reads here, at most every `interval`; the passage a reply
/// quotes is prepared from it too. The main actor only hands over what it alone knows, read with
/// the sessions: the list itself, the sessions as it holds them, the request each waits on and its
/// theme.
///
/// Nothing is sent before the transcripts were read to their end (#936): until then the follow
/// publishes the start of the history, and the phone would fill up from the first message. Then a
/// phone of protocol 8 is sent the last page, and more as it asks; an older one, the last
/// `RemoteConversation.legacyWindow` entries.
actor CompanionRemoteFeed {
  /// What only the main actor knows, read with the sessions.
  struct MacState: Equatable, Sendable {
    var sessions: [RemoteSession]
    /// The request each session waits on, by session.
    var requests: [String: RemoteRequest] = [:]
    /// Each session's theme, by session.
    var themes: [String: RemoteTheme] = [:]
    /// The sessions as the application holds them, by session: what a follow is started from.
    var workSessions: [String: WorkSession] = [:]
  }

  private struct Viewer {
    let sessionID: SessionID
    let generation: Int
    let wake: AsyncStream<Void>.Continuation
    var tasks: [Task<Void, Never>] = []
    /// Whether its transcripts are watched: not before the session is known.
    var isWatching = false
    /// The session it watches, as last handed over: a change of its conversations is told.
    var session: WorkSession?
    var snapshot: ConversationSnapshot?
    /// The entries the reply links were last brought up to date for.
    var linkedEntries: [ConversationEntry] = []
    var links = ReplyLinks()
    var places: [String: Int] = [:]
    var lastSent: RemoteConversation?
    /// How many of the last entries the phone is sent (#936): a page, widened as the phone asks
    /// and as entries are added after the first one it holds, until another conversation is shown.
    var window: Int
    /// Whether a snapshot read to the end of the transcripts came: none is sent before. Kept
    /// afterwards, for a burst the follow reads in several chunks not to hold the phone back.
    var hasCaughtUp = false

    func stop() {
      wake.finish()
      tasks.forEach { $0.cancel() }
    }
  }

  private struct Peer {
    var protocolVersion: Int
    var viewer: Viewer?
  }

  private let macName: String
  private let send: @Sendable (String, RemoteMessage) -> Void
  private let snapshots: @Sendable (WorkSession) async -> AsyncStream<ConversationSnapshot>?
  private let sessionChanged: @Sendable (WorkSession) async -> Void
  private let interval: Duration
  private var peers: [String: Peer] = [:]
  private var state: MacState?
  private var stateRevision = 0
  private var generation = 0
  /// The files joined to the messages sent to phones: the only ones a phone may ask a picture of.
  private var servedAttachments: Set<String> = []

  /// `send` queues a message to a phone and returns at once, in the order it is called.
  /// `snapshots` is what the follow of a session's transcripts publishes, `nil` when nothing is
  /// read; `sessionChanged` tells that follow the session as it is now.
  init(
    macName: String, interval: Duration = .milliseconds(250),
    send: @escaping @Sendable (String, RemoteMessage) -> Void,
    snapshots: @escaping @Sendable (WorkSession) async -> AsyncStream<ConversationSnapshot>?,
    sessionChanged: @escaping @Sendable (WorkSession) async -> Void = { _ in /* Nothing told. */ }
  ) {
    self.macName = macName
    self.interval = interval
    self.send = send
    self.snapshots = snapshots
    self.sessionChanged = sessionChanged
  }

  /// What a phone said, or `nil` when it went: what it reads is answered here, the rest is the
  /// main actor's.
  func receive(_ message: RemoteMessage?, from peer: String) {
    guard let message else {
      stopViewing(peer)
      peers[peer] = nil
      return
    }
    switch message {
    case .hello(let version, _):
      stopViewing(peer)
      peers[peer] = Peer(protocolVersion: version)
      send(peer, .welcome(protocolVersion: CompanionRemote.protocolVersion, macName: macName))
      // The last known, however old: the main actor sends the list of now once it has read it.
      if let state { send(peer, .sessions(state.sessions)) }
    case .show(let id):
      guard peers[peer] != nil else { return }
      stopViewing(peer)
      if let sessionID = id.flatMap(UUID.init(uuidString:)).map(SessionID.init(rawValue:)) {
        view(sessionID, for: peer)
      }
    case .showEntries(let id, let count):
      // For the conversation the phone shows, and only that one.
      guard let viewer = peers[peer]?.viewer, viewer.sessionID.rawValue.uuidString == id else {
        return
      }
      // Never narrower than the window grown as the conversation did: what the phone shows stays.
      let window = max(viewer.window, RemoteConversation.clamped(count))
      guard window != viewer.window else { return }
      peers[peer]?.viewer?.window = window
      viewer.wake.yield()
    case .prepareReply(let id, let requestID, let sourceID, let excerpt):
      // From the conversation the phone shows, and only that one.
      let reply = entries(of: id, for: peer).flatMap {
        CompanionRemoteReply.prepare(sourceID: sourceID, excerpt: excerpt, entries: $0)
      }
      send(peer, .replyPrepared(sessionID: id, requestID: requestID, reply: reply))
    case .attachmentImage(let path):
      // Only a file a conversation sent to a phone joins: never any path a phone names.
      guard servedAttachments.contains(path) else { return }
      let send = self.send
      Task.detached {
        guard let data = FileManager.default.contents(atPath: path),
          let jpeg = CompanionRemoteServer.thumbnail(data, side: 800, type: "public.jpeg")
        else { return }
        send(peer, .attachmentData(path: path, jpeg: jpeg))
      }
    default:
      break
    }
  }

  /// The link to the companion's agent is gone: every phone with it.
  func linkLost() {
    for peer in peers.keys { stopViewing(peer) }
    peers = [:]
  }

  /// The sessions and what goes with them, as the main actor read them at `revision`: an older
  /// reading arriving late changes nothing. The list goes to every phone when it changed, a
  /// conversation shown again when its request or theme did; a session shown before it was
  /// known is watched now.
  func publish(_ state: MacState, revision: Int) {
    guard revision > stateRevision else { return }
    stateRevision = revision
    let previous = self.state
    self.state = state
    if previous?.sessions != state.sessions {
      for peer in peers.keys { send(peer, .sessions(state.sessions)) }
    }
    for (peer, value) in peers {
      guard let viewer = value.viewer else { continue }
      let id = viewer.sessionID.rawValue.uuidString
      guard let session = state.workSessions[id] else { continue }
      if !viewer.isWatching {
        watch(session, for: peer)
      } else if viewer.session?.conversationAgents != session.conversationAgents {
        // A switch of agent, an identifier learned: what the follow reads changes.
        peers[peer]?.viewer?.session = session
        let sessionChanged = self.sessionChanged
        Task { await sessionChanged(session) }
      }
      if previous?.requests[id] != state.requests[id] || previous?.themes[id] != state.themes[id] {
        viewer.wake.yield()
      }
    }
  }

  /// The entries of the conversation the phone shows, when it shows that session: what a reply's
  /// passage is checked against.
  func entries(of id: String, for peer: String) -> [ConversationEntry]? {
    guard let viewer = peers[peer]?.viewer, viewer.sessionID.rawValue.uuidString == id else {
      return nil
    }
    return viewer.snapshot?.entries
  }

  // MARK: - Conversation

  private func view(_ id: SessionID, for peer: String) {
    generation += 1
    let generation = generation
    let (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let window =
      CompanionRemote.pagesConversations(peers[peer]?.protocolVersion)
      ? RemoteConversation.pageSize : RemoteConversation.legacyWindow
    var viewer = Viewer(sessionID: id, generation: generation, wake: wake, window: window)
    let interval = self.interval
    // One push per pause, whatever came meanwhile: a generating agent changes the conversation
    // many times a second.
    viewer.tasks.append(
      Task { [weak self] in
        for await _ in wakes {
          await self?.push(to: peer, generation: generation)
          try? await Task.sleep(for: interval)
        }
      })
    peers[peer]?.viewer = viewer
    // Not known yet — never read since launch, or created a moment ago —: watched once it is.
    if let session = state?.workSessions[id.rawValue.uuidString] { watch(session, for: peer) }
  }

  /// Reads what the follow of the session publishes, for the phone's viewer.
  private func watch(_ session: WorkSession, for peer: String) {
    guard let generation = peers[peer]?.viewer?.generation else { return }
    let snapshots = self.snapshots
    peers[peer]?.viewer?.isWatching = true
    peers[peer]?.viewer?.session = session
    peers[peer]?.viewer?.tasks.append(
      Task { [weak self] in
        guard let stream = await snapshots(session) else { return }
        for await snapshot in stream {
          await self?.received(snapshot, for: peer, generation: generation)
        }
      })
  }

  private func stopViewing(_ peer: String) {
    peers[peer]?.viewer?.stop()
    peers[peer]?.viewer = nil
  }

  private func received(_ snapshot: ConversationSnapshot, for peer: String, generation: Int) {
    guard let viewer = peers[peer]?.viewer, viewer.generation == generation else { return }
    peers[peer]?.viewer?.snapshot = snapshot
    if snapshot.isCaughtUp { peers[peer]?.viewer?.hasCaughtUp = true }
    viewer.wake.yield()
  }

  private func push(to peer: String, generation: Int) {
    guard let protocolVersion = peers[peer]?.protocolVersion,
      var viewer = peers[peer]?.viewer, viewer.generation == generation,
      viewer.hasCaughtUp, let snapshot = viewer.snapshot
    else { return }
    let id = viewer.sessionID.rawValue.uuidString
    let replies = CompanionRemote.takesReplies(protocolVersion)
    if replies { Self.link(snapshot.entries, in: &viewer) }
    let pages = CompanionRemote.pagesConversations(protocolVersion)
    if pages, let first = viewer.lastSent?.entries.first?.id,
      let index = snapshot.entries.lastIndex(where: { $0.id == first })
    {
      // Anchored on the first entry the phone holds: it grows as the agent writes, rather than
      // sliding and taking entries from above a reader scrolled up.
      viewer.window = min(
        max(viewer.window, snapshot.entries.count - index), RemoteConversation.maximumWindow)
    }
    let conversation = RemoteConversation(
      sessionID: id,
      entries: CompanionRemoteServer.entries(
        snapshot.entries, replies: replies, sources: viewer.links.sources,
        limit: viewer.window),
      request: state?.requests[id], theme: state?.themes[id],
      window: pages ? viewer.window : nil,
      // Beyond the most a phone may ask for, none is offered.
      hasEarlier: pages
        ? snapshot.entries.count > viewer.window
          && viewer.window < RemoteConversation.maximumWindow : nil)
    guard conversation != viewer.lastSent else {
      peers[peer]?.viewer = viewer
      return
    }
    viewer.lastSent = conversation
    peers[peer]?.viewer = viewer
    for entry in conversation.entries {
      if case .user(_, let attachments) = entry.kind {
        servedAttachments.formUnion(attachments.compactMap(\.path))
      }
    }
    send(peer, .conversation(conversation))
  }

  /// The reply links brought up to date from the first entry that changed, as the model does for
  /// its blocks: a push does not search the whole history again.
  private static func link(_ entries: [ConversationEntry], in viewer: inout Viewer) {
    let previous = viewer.linkedEntries
    var unchanged = 0
    let end = min(previous.count, entries.count)
    while unchanged < end, previous[unchanged] == entries[unchanged] { unchanged += 1 }
    guard unchanged < entries.count || unchanged < previous.count || previous.isEmpty else {
      return
    }
    viewer.links.update(
      entries.map(ConversationBlock.entry), from: unchanged, places: &viewer.places)
    viewer.linkedEntries = entries
  }

  /// Whether the phone's conversation is watched, for tests.
  func isWatching(for peer: String) -> Bool { peers[peer]?.viewer?.isWatching ?? false }

  /// The session each phone shows, for tests.
  func shown(by peer: String) -> SessionID? { peers[peer]?.viewer?.sessionID }
}
