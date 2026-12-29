import CompanionCore
import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeComposition

/// What the phones read, away from the main actor (#919): nothing here runs on it.
@Suite("What a phone reads, served away from the main actor", .timeLimit(.minutes(1)))
struct CompanionRemoteFeedTests {
  private let session = SessionID(rawValue: UUID())
  private let hello = RemoteMessage.hello(
    protocolVersion: CompanionRemote.protocolVersion, deviceName: "iPhone")
  private let welcome = RemoteMessage.welcome(
    protocolVersion: CompanionRemote.protocolVersion, macName: "Mac")

  private func remoteSession(_ name: String) -> RemoteSession {
    RemoteSession(
      id: session.rawValue.uuidString, name: name, folderPath: "/p", folderName: "p",
      agentName: "Claude Code", status: .doing, activity: .idle,
      appearance: RemoteAppearance(symbol: "star", color: "#fff"),
      updatedAt: Date(timeIntervalSince1970: 0))
  }

  /// The state the main actor hands over, the session known.
  private var known: CompanionRemoteFeed.MacState {
    CompanionRemoteFeed.MacState(
      sessions: [remoteSession("one")],
      workSessions: [session.rawValue.uuidString: WorkSession(id: session, name: "one")])
  }

  private func snapshot(_ texts: [String], caughtUp: Bool = true) -> ConversationSnapshot {
    var snapshot = ConversationSnapshot(
      entries: texts.enumerated().map { index, text in
        ConversationEntry(id: "e\(index)", content: .agentText(text))
      }, availability: .available)
    snapshot.isCaughtUp = caughtUp
    return snapshot
  }

  /// A conversation of `count` entries, `word 0` first.
  private func snapshot(count: Int) -> ConversationSnapshot {
    snapshot((0..<count).map { "word \($0)" })
  }

  /// A phone of `version` shown the session, its follow at hand.
  private func shown(version: Int = CompanionRemote.protocolVersion) async -> (
    CompanionRemoteFeed, AsyncStream<ConversationSnapshot>.Continuation,
    AsyncStream<RemoteMessage>.Iterator
  ) {
    let (feed, follow, messages) = feed(interval: .zero)
    await feed.publish(known, revision: 1)
    await feed.receive(.hello(protocolVersion: version, deviceName: "iPhone"), from: "A")
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    return (feed, follow, messages.makeAsyncIterator())
  }

  /// A feed whose follow is the stream returned, and what it sends.
  private func feed(interval: Duration = .milliseconds(250)) -> (
    CompanionRemoteFeed, AsyncStream<ConversationSnapshot>.Continuation,
    AsyncStream<RemoteMessage>
  ) {
    let (snapshots, follow) = AsyncStream.makeStream(
      of: ConversationSnapshot.self, bufferingPolicy: .bufferingNewest(1))
    let (messages, sent) = AsyncStream.makeStream(of: RemoteMessage.self)
    let feed = CompanionRemoteFeed(
      macName: "Mac", interval: interval, send: { _, message in sent.yield(message) },
      snapshots: { _ in snapshots })
    return (feed, follow, messages)
  }

  private func conversation(
    from iterator: inout AsyncStream<RemoteMessage>.Iterator,
    where condition: (RemoteConversation) -> Bool = { _ in true }
  ) async -> (RemoteConversation?, Int) {
    var count = 0
    while let message = await iterator.next() {
      guard case .conversation(let conversation) = message else { continue }
      count += 1
      if condition(conversation) { return (conversation, count) }
    }
    return (nil, count)
  }

  @Test("A hello is answered at once, with the last list of sessions known")
  func hello() async {
    let (feed, _, messages) = feed()
    var iterator = messages.makeAsyncIterator()
    // No list read yet: the welcome alone.
    await feed.receive(hello, from: "A")
    #expect(await iterator.next() == welcome)
    await feed.publish(.init(sessions: [remoteSession("one")]), revision: 1)
    #expect(await iterator.next() == .sessions([remoteSession("one")]))
    await feed.receive(hello, from: "B")
    #expect(await iterator.next() == welcome)
    #expect(await iterator.next() == .sessions([remoteSession("one")]))
  }

  @Test("A reading of the sessions arriving after a later one changes nothing")
  func lateReading() async {
    let (feed, _, messages) = feed()
    var iterator = messages.makeAsyncIterator()
    await feed.receive(hello, from: "A")
    _ = await iterator.next()
    await feed.publish(.init(sessions: [remoteSession("two")]), revision: 2)
    await feed.publish(.init(sessions: [remoteSession("one")]), revision: 1)
    // The same list again sends nothing: what comes next is the newer one.
    await feed.publish(.init(sessions: [remoteSession("two")]), revision: 3)
    await feed.publish(.init(sessions: [remoteSession("three")]), revision: 4)
    #expect(await iterator.next() == .sessions([remoteSession("two")]))
    #expect(await iterator.next() == .sessions([remoteSession("three")]))
  }

  @Test("The conversation shown comes from its follow, coalesced, the last one always sent")
  func coalesced() async {
    let (feed, follow, messages) = feed(interval: .milliseconds(100))
    var iterator = messages.makeAsyncIterator()
    await feed.publish(known, revision: 1)
    await feed.receive(hello, from: "A")
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    #expect(await feed.shown(by: "A") == session)
    var texts: [String] = []
    for index in 0..<50 {
      texts.append("word \(index)")
      follow.yield(snapshot(texts))
      await Task.yield()
    }
    let (last, count) = await conversation(from: &iterator) { $0.entries.count == 50 }
    #expect(last?.entries.last?.kind == .agent("word 49"))
    #expect(last?.sessionID == session.rawValue.uuidString)
    #expect(count < 50)
  }

  @Test("A request or a theme that changes sends the conversation again, with it")
  func requestChanged() async {
    let (feed, follow, messages) = feed(interval: .zero)
    var iterator = messages.makeAsyncIterator()
    await feed.publish(known, revision: 1)
    await feed.receive(hello, from: "A")
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    follow.yield(snapshot(["hello"]))
    let (first, _) = await conversation(from: &iterator)
    #expect(first?.request == nil)
    let request = RemoteRequest(
      id: "r", kind: .permission, title: "", subject: "rm",
      choices: [RemoteChoice(id: "allowOnce", label: "")])
    var state = known
    state.requests[session.rawValue.uuidString] = request
    await feed.publish(state, revision: 2)
    let (asked, _) = await conversation(from: &iterator)
    #expect(asked?.request == request)
    #expect(asked?.entries.count == 1)
  }

  @Test("A session shown before the main actor handed it over is watched once it is")
  func watchedOnceKnown() async {
    let (feed, follow, messages) = feed(interval: .zero)
    var iterator = messages.makeAsyncIterator()
    await feed.receive(hello, from: "A")
    _ = await iterator.next()
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    #expect(await !feed.isWatching(for: "A"))
    await feed.publish(known, revision: 1)
    #expect(await feed.isWatching(for: "A"))
    follow.yield(snapshot(["read"]))
    let (read, _) = await conversation(from: &iterator)
    #expect(read?.entries.map(\.kind) == [.agent("read")])
  }

  @Test("A reply's passage is prepared from the conversation the phone shows, and no other")
  func preparedReply() async {
    let (feed, follow, messages) = feed(interval: .zero)
    var iterator = messages.makeAsyncIterator()
    await feed.publish(known, revision: 1)
    await feed.receive(hello, from: "A")
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    follow.yield(snapshot(["Keep the prices out."]))
    _ = await conversation(from: &iterator)
    let id = session.rawValue.uuidString
    await feed.receive(
      .prepareReply(sessionID: id, requestID: "1", sourceID: "e0", excerpt: "the prices"),
      from: "A")
    await feed.receive(
      .prepareReply(sessionID: "other", requestID: "2", sourceID: "e0", excerpt: "the prices"),
      from: "A")
    var answers: [RemoteMessage] = []
    while answers.count < 2, let message = await iterator.next() {
      if case .replyPrepared = message { answers.append(message) }
    }
    guard case .replyPrepared(_, "1", let reply) = answers.first,
      case .replyPrepared(_, "2", let none) = answers.last
    else {
      Issue.record("Both requests are answered, in order: \(answers)")
      return
    }
    #expect(reply?.sourceID == "e0")
    #expect(none == nil)
  }

  @Test("A phone that shows nothing more, or leaves, is sent no conversation")
  func leaves() async {
    let (feed, _, _) = feed()
    await feed.receive(hello, from: "A")
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    await feed.receive(.show(sessionID: nil), from: "A")
    #expect(await feed.shown(by: "A") == nil)
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "A")
    await feed.receive(nil, from: "A")
    #expect(await feed.shown(by: "A") == nil)
    // A phone that never said hello is shown nothing.
    await feed.receive(.show(sessionID: session.rawValue.uuidString), from: "B")
    #expect(await feed.shown(by: "B") == nil)
  }

  @Test("Nothing is sent while the transcripts are first read, from their start (#936)")
  func catchingUp() async {
    let (feed, follow, start) = await shown()
    var iterator = start
    let id = session.rawValue.uuidString
    follow.yield(snapshot(["first"], caughtUp: false))
    // Received, and held back.
    while await feed.entries(of: id, for: "A") == nil { await Task.yield() }
    follow.yield(snapshot(["first", "last"]))
    let (sent, count) = await conversation(from: &iterator)
    #expect(sent?.entries.map(\.kind) == [.agent("first"), .agent("last")])
    #expect(count == 1)
    // Caught up once, a burst read in several chunks is sent as it comes.
    follow.yield(snapshot(["first", "last", "more"], caughtUp: false))
    let (more, _) = await conversation(from: &iterator)
    #expect(more?.entries.count == 3)
  }

  @Test("A phone of protocol 8 is sent the last page, then a page more each time it asks (#936)")
  func pages() async {
    let (feed, follow, start) = await shown()
    var iterator = start
    let id = session.rawValue.uuidString
    follow.yield(snapshot(count: 120))
    let (first, _) = await conversation(from: &iterator)
    #expect(first?.entries.count == RemoteConversation.pageSize)
    #expect(first?.entries.last?.kind == .agent("word 119"))
    #expect(first?.window == RemoteConversation.pageSize)
    #expect(first?.hasEarlier == true)
    // For another conversation: nothing changes.
    await feed.receive(.showEntries(sessionID: "other", count: 100), from: "A")
    await feed.receive(.showEntries(sessionID: id, count: 100), from: "A")
    let (widened, _) = await conversation(from: &iterator)
    #expect(widened?.entries.count == 100)
    #expect(widened?.entries.first?.kind == .agent("word 20"))
    #expect(widened?.window == 100)
    #expect(widened?.hasEarlier == true)
    // The window stays widened as the conversation grows, and grows with it.
    follow.yield(snapshot(count: 121))
    let (grown, _) = await conversation(from: &iterator)
    #expect(grown?.entries.count == 101)
    #expect(grown?.entries.first?.kind == .agent("word 20"))
    #expect(grown?.entries.last?.kind == .agent("word 120"))
    #expect(grown?.window == 101)
    await feed.receive(.showEntries(sessionID: id, count: 150), from: "A")
    let (whole, _) = await conversation(from: &iterator)
    #expect(whole?.entries.count == 121)
    #expect(whole?.hasEarlier == false)
  }

  @Test("A phone older than protocol 8 is sent the last 300 entries, as before (#936)")
  func olderPhone() async {
    // The feed kept: its tasks hold it weakly.
    let (feed, follow, start) = await shown(version: 7)
    var iterator = start
    follow.yield(snapshot(count: 400))
    let (sent, _) = await conversation(from: &iterator)
    #expect(sent?.entries.count == RemoteConversation.legacyWindow)
    #expect(sent?.window == nil)
    #expect(sent?.hasEarlier == nil)
    #expect(await feed.shown(by: "A") == session)
  }

  @Test("Entries the agent adds widen the window rather than slide it from under the reader (#936)")
  func anchored() async {
    let (feed, follow, start) = await shown()
    var iterator = start
    let id = session.rawValue.uuidString
    follow.yield(snapshot(count: 60))
    let (first, _) = await conversation(from: &iterator)
    #expect(first?.entries.first?.kind == .agent("word 10"))
    follow.yield(snapshot(count: 62))
    let (grown, _) = await conversation(from: &iterator)
    // The first entry the phone holds stays first: nothing above the reader goes.
    #expect(grown?.entries.first?.kind == .agent("word 10"))
    #expect(grown?.entries.count == 52)
    #expect(grown?.window == 52)
    #expect(grown?.hasEarlier == true)
    // A request made before the phone saw the window grow narrows nothing.
    await feed.receive(.showEntries(sessionID: id, count: 51), from: "A")
    follow.yield(snapshot(count: 63))
    let (kept, _) = await conversation(from: &iterator)
    #expect(kept?.entries.first?.kind == .agent("word 10"))
    #expect(kept?.entries.count == 53)
    // The page before, asked from the window the phone was sent.
    await feed.receive(
      .showEntries(sessionID: id, count: RemoteConversation.widened(53)), from: "A")
    let (earlier, _) = await conversation(from: &iterator)
    #expect(earlier?.entries.count == 63)
    #expect(earlier?.hasEarlier == false)
  }
}
