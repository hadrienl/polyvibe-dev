import CompanionCore
import Foundation
import Testing

/// Holds the first write until it is let go, the others passing through.
private actor Gate {
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private(set) var started = 0

  func pass() async {
    started += 1
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true
    waiting.forEach { $0.resume() }
    waiting = []
  }
}

private func conversation(_ session: String, _ text: String) -> RemoteMessage {
  .conversation(
    RemoteConversation(
      sessionID: session,
      entries: [RemoteEntry(id: text, kind: .agent(text), date: nil)]))
}

private func label(_ message: RemoteMessage) -> String {
  switch message {
  case .conversation(let conversation):
    "\(conversation.sessionID):\(conversation.entries.first?.id ?? "")"
  case .sessions(let sessions): "sessions:\(sessions.count)"
  case .failure: "failure"
  default: "other"
  }
}

private func written(_ stream: AsyncStream<String>, count: Int) async -> [String] {
  var labels: [String] = []
  for await label in stream {
    labels.append(label)
    if labels.count == count { break }
  }
  return labels
}

@Test(
  "Messages to a phone leave in the order they were given, one at a time (#919)",
  .timeLimit(.minutes(1)))
func outboxOrder() async {
  let (labels, output) = AsyncStream.makeStream(of: String.self)
  let outbox = RemoteOutbox<RemoteMessage>(key: { $0.replacementKey }) { message in
    // The first write is the slowest: a write per task would let the others pass it.
    if label(message) == "a:1" { for _ in 0..<20 { await Task.yield() } }
    output.yield(label(message))
  }
  let messages = [
    conversation("a", "1"), .failure(.sessionGone), conversation("b", "1"),
    .failure(.requestGone),
  ]
  for message in messages { outbox.enqueue(message) }
  #expect(await written(labels, count: 4) == ["a:1", "failure", "b:1", "failure"])
}

@Test(
  "A conversation still waiting is dropped for a newer one of its session, not of another (#919)",
  .timeLimit(.minutes(1)))
func outboxSupersededConversation() async {
  let gate = Gate()
  let (labels, output) = AsyncStream.makeStream(of: String.self)
  let outbox = RemoteOutbox<RemoteMessage>(key: { $0.replacementKey }) { message in
    await gate.pass()
    output.yield(label(message))
  }
  outbox.enqueue(conversation("a", "1"))
  // The first is being written, held there: what follows waits.
  while await gate.started == 0 { await Task.yield() }
  outbox.enqueue(conversation("a", "2"))
  outbox.enqueue(.failure(.sessionGone))
  outbox.enqueue(conversation("b", "1"))
  outbox.enqueue(.sessions([]))
  outbox.enqueue(conversation("a", "3"))
  outbox.enqueue(.sessions([]))
  #expect(outbox.waitingCount == 4)
  await gate.open()
  // The newest of each, in the place of the first one waiting.
  #expect(
    await written(labels, count: 5) == ["a:1", "a:3", "failure", "b:1", "sessions:0"])
}

@Test(
  "A newer list takes the place of the one waiting: the answer after it still comes after (#697)",
  .timeLimit(.minutes(1)))
func outboxListBeforeAnswer() async {
  let gate = Gate()
  let (labels, output) = AsyncStream.makeStream(of: String.self)
  let outbox = RemoteOutbox<RemoteMessage>(key: { $0.replacementKey }) { message in
    await gate.pass()
    switch message {
    case .created(let id): output.yield("created:\(id)")
    case .sessions(let sessions): output.yield("sessions:\(sessions.count)")
    default: output.yield(label(message))
    }
  }
  outbox.enqueue(.failure(.sessionGone))
  while await gate.started == 0 { await Task.yield() }
  outbox.enqueue(.sessions([]))
  outbox.enqueue(.created(sessionID: "S"))
  outbox.enqueue(.sessions([session("S")]))
  await gate.open()
  #expect(await written(labels, count: 3) == ["failure", "sessions:1", "created:S"])
}

private func session(_ id: String) -> RemoteSession {
  RemoteSession(
    id: id, name: id, folderPath: "/p", folderName: "p", agentName: "Claude Code",
    status: .doing, activity: .idle, appearance: RemoteAppearance(symbol: "star", color: "#fff"),
    updatedAt: Date(timeIntervalSince1970: 0))
}

@Test("Closed, an outbox drops what waits and takes nothing more (#919)", .timeLimit(.minutes(1)))
func outboxClosed() async {
  let gate = Gate()
  let (labels, output) = AsyncStream.makeStream(of: String.self)
  let outbox = RemoteOutbox<RemoteMessage>(key: { $0.replacementKey }) { message in
    await gate.pass()
    output.yield(label(message))
  }
  outbox.enqueue(conversation("a", "1"))
  while await gate.started == 0 { await Task.yield() }
  outbox.enqueue(conversation("b", "1"))
  outbox.close()
  outbox.enqueue(conversation("c", "1"))
  #expect(outbox.waitingCount == 0)
  await gate.open()
  #expect(await written(labels, count: 1) == ["a:1"])
}
