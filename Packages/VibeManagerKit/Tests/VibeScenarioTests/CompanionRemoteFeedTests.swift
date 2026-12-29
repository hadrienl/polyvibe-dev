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

  private func snapshot(_ texts: [String]) -> ConversationSnapshot {
    ConversationSnapshot(
      entries: texts.enumerated().map { index, text in
        ConversationEntry(id: "e\(index)", content: .agentText(text))
      }, availability: .available)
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
}
