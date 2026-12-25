import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

private func session(
  _ name: String, id: SessionID = SessionID(), status: SessionStatus = .closed,
  task: SessionTaskStatus? = nil, folder: String? = nil, rank: Int = 0,
  coordination: SessionCoordination? = nil
) -> WorkSession {
  WorkSession(
    id: id, name: name, initialPrompt: "prompt of \(name)", status: status,
    createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 100),
    archivedAt: status == .archived ? Date(timeIntervalSince1970: 50) : nil,
    startedAt: status == .closed ? nil : Date(timeIntervalSince1970: 10),
    repositories: folder.map { [RepositoryContext(path: $0)] } ?? [],
    taskStatus: task, rank: rank, coordination: coordination, infersStartedAt: false)
}

@Suite("What a coordinator may do to which session")
struct CoordinationPolicyTests {
  let parentID: SessionID
  let sessions: [WorkSession]

  init() {
    let parentID = SessionID()
    let otherID = SessionID()
    self.parentID = parentID
    sessions = [
      session("V2", id: parentID, coordination: .coordinator),
      session("Other", id: otherID, coordination: .coordinator),
      session("#351", coordination: .child(of: parentID)),
      session("#352", coordination: .child(of: otherID)),
      session("Alone"),
    ]
  }

  @Test("Only a session coordination is on for has children; a child never coordinates")
  func onlyCoordinators() throws {
    let alone = try #require(sessions.first { $0.name == "Alone" })
    let child = try #require(sessions.first { $0.name == "#351" })
    #expect(throws: CoordinationRefusal.coordinationOff) {
      try CoordinationPolicy.coordinator(alone.id, among: sessions)
    }
    #expect(throws: CoordinationRefusal.childCannotCoordinate) {
      try CoordinationPolicy.coordinator(child.id, among: sessions)
    }
    #expect(try CoordinationPolicy.coordinator(parentID, among: sessions).name == "V2")
    #expect(CoordinationPolicy.mayCoordinate(alone))
    #expect(!CoordinationPolicy.mayCoordinate(child))
  }

  @Test("Another coordinator's child, or an ordinary session, reads as an id that names nothing")
  func foreignChildIsUnknown() throws {
    let foreign = try #require(sessions.first { $0.name == "#352" })
    let alone = try #require(sessions.first { $0.name == "Alone" })
    let missing = UUID().uuidString
    for text in [foreign.id.rawValue.uuidString, alone.id.rawValue.uuidString, missing] {
      #expect(throws: CoordinationRefusal.unknownChild(text)) {
        try CoordinationPolicy.child(text, of: parentID, among: sessions)
      }
    }
    let own = try #require(sessions.first { $0.name == "#351" })
    #expect(
      try CoordinationPolicy.child(own.id.rawValue.uuidString, of: parentID, among: sessions).id
        == own.id)
  }

  @Test("An archived child is no longer one of the coordinator's")
  func archivedChildIsGone() {
    let archived = session("Old", status: .archived, coordination: .child(of: parentID))
    #expect(
      CoordinationPolicy.children(of: parentID, among: sessions + [archived]).map(\.name)
        == ["#351"])
  }

  @Test("No more children run than the limit, and the limit is at least one")
  func limit() throws {
    try CoordinationPolicy.checkLimit(running: 2, limit: 3)
    #expect(throws: CoordinationRefusal.limitReached(running: 3, limit: 3)) {
      try CoordinationPolicy.checkLimit(running: 3, limit: 3)
    }
    #expect(throws: CoordinationRefusal.limitReached(running: 1, limit: 1)) {
      try CoordinationPolicy.checkLimit(running: 1, limit: 0)
    }
  }

  @Test("Two running sessions never share a folder, however it is written")
  func folders() throws {
    let running = session("Busy", status: .active, task: .doing, folder: "/tmp/work/")
    let idle = session("Idle", folder: "/tmp/other")
    #expect(throws: CoordinationRefusal.folderInUse(path: "/tmp/work", sessionName: "Busy")) {
      try CoordinationPolicy.checkFolder("/tmp/work", among: [running, idle]) {
        $0 == running.id
      }
    }
    try CoordinationPolicy.checkFolder("/tmp/other", among: [running, idle]) { $0 == running.id }
  }

  @Test("A child waiting for the user, showing a panel or stopped is never typed into")
  func sending() throws {
    let child = session("#351", coordination: .child(of: parentID))
    #expect(throws: CoordinationRefusal.childAwaitingUser("#351")) {
      try CoordinationPolicy.checkSend(
        to: child, isRunning: true, activity: .awaitingUser(.approval), showsPanel: false)
    }
    #expect(throws: CoordinationRefusal.childAwaitingUser("#351")) {
      try CoordinationPolicy.checkSend(
        to: child, isRunning: true, activity: .awaitingUser(.question), showsPanel: false)
    }
    #expect(throws: CoordinationRefusal.childShowingPanel("#351")) {
      try CoordinationPolicy.checkSend(
        to: child, isRunning: true, activity: .idle, showsPanel: true)
    }
    #expect(throws: CoordinationRefusal.childNotRunning("#351")) {
      try CoordinationPolicy.checkSend(
        to: child, isRunning: false, activity: nil, showsPanel: false)
    }
    try CoordinationPolicy.checkSend(
      to: child, isRunning: true, activity: .working, showsPanel: false)
  }

  @Test("A coordinator's message is marked as its own")
  func marked() {
    #expect(
      CoordinationPolicy.fromCoordinator("  Rebase on main.\n", coordinatorName: "V2")
        == "[Coordinator “V2”] Rebase on main.")
  }
}

@Suite("What waits to be told to a coordinator")
struct CoordinationInboxTests {
  let coordinator = SessionID()
  let child = SessionID()

  func event(_ kind: CoordinationEvent.Kind, at seconds: TimeInterval) -> CoordinationEvent {
    CoordinationEvent(
      childID: child, childName: "#351", kind: kind, date: Date(timeIntervalSince1970: seconds))
  }

  @Test("Events are told once the burst is over, together")
  func quietPeriod() {
    var inbox = CoordinationInbox()
    inbox.add(event(.turnEnded, at: 0), for: coordinator)
    inbox.add(event(.awaitingUser("permission to use Bash: rm -rf build"), at: 2), for: coordinator)
    #expect(inbox.due(at: Date(timeIntervalSince1970: 4)).isEmpty)
    #expect(inbox.due(at: Date(timeIntervalSince1970: 5)) == [coordinator])
    let events = inbox.events(for: coordinator)
    #expect(events.count == 2)
    inbox.remove(events, for: coordinator)
    #expect(inbox.isEmpty)
    let message = CoordinationInbox.message(for: events)
    #expect(message.hasPrefix("[Polyvibe] 2 events:"))
    #expect(message.contains("finished its turn"))
    #expect(message.contains("is waiting for the user: permission to use Bash: rm -rf build"))
    #expect(message.contains(child.rawValue.uuidString))
  }

  @Test("The same news about the same child is told once")
  func repeatsCollapse() {
    var inbox = CoordinationInbox()
    inbox.add(event(.turnEnded, at: 0), for: coordinator)
    inbox.add(event(.turnEnded, at: 1), for: coordinator)
    #expect(inbox.events(for: coordinator).count == 1)
    #expect(inbox.events(for: coordinator).first?.date == Date(timeIntervalSince1970: 1))
  }

  @Test("A new wake-up replaces the one still waiting")
  func wakeReplaced() {
    var inbox = CoordinationInbox()
    inbox.add(.wake("check #351", at: Date(timeIntervalSince1970: 0)), for: coordinator)
    inbox.add(.wake("check #352", at: Date(timeIntervalSince1970: 1)), for: coordinator)
    #expect(inbox.events(for: coordinator).map(\.kind) == [.wake("check #352")])
  }

  @Test("A long burst is cut, and says how many were left out")
  func cut() {
    let events = (0..<25).map { _ in
      CoordinationEvent(childID: SessionID(), childName: "c", kind: .stopped, date: Date())
    }
    let message = CoordinationInbox.message(for: events)
    #expect(message.contains("and 5 more"))
  }

  @Test("The end of a turn is told with the child's last message and its pull requests (#690)")
  func turnEndedDetails() {
    let other = SessionID()
    let events = [
      event(.turnEnded, at: 0),
      event(.stopped, at: 1),
      CoordinationEvent(childID: other, childName: "#352", kind: .turnEnded, date: Date()),
    ]
    let message = CoordinationInbox.message(
      for: events,
      details: [
        child: CoordinationEventDetail(
          lastMessage: "The pull request is open.", pullRequests: ["https://forge/pull/12"])
      ])
    #expect(
      message == """
        [Polyvibe] 3 events:
        - “#351” (\(child.rawValue.uuidString)) finished its turn.
          Its last message: The pull request is open.
          Pull requests: https://forge/pull/12
        - “#351” (\(child.rawValue.uuidString)) stopped: its agent is no longer running.
        - “#352” (\(other.rawValue.uuidString)) finished its turn.
        """)
  }

  @Test("Last messages past the message's budget are left to session_read (#690)")
  func lastMessagesBudget() {
    let long = String(repeating: "a", count: 2_000)
    let ids = (0..<7).map { _ in SessionID() }
    let events = ids.map {
      CoordinationEvent(childID: $0, childName: "c", kind: .turnEnded, date: Date())
    }
    let details = Dictionary(
      uniqueKeysWithValues: ids.map { ($0, CoordinationEventDetail(lastMessage: long)) })
    let message = CoordinationInbox.message(for: events, details: details)
    #expect(message.components(separatedBy: "Its last message: ").count - 1 == 4)
    #expect(message.components(separatedBy: "finished its turn.").count - 1 == 7)
  }

  @Test("A child's last message is written once, with the last of its turns told")
  func lastMessageOnce() {
    let child = SessionID()
    let date = Date()
    let ended = CoordinationEvent(childID: child, childName: "c", kind: .turnEnded, date: date)
    let waits = CoordinationEvent(
      childID: child, childName: "c", kind: .awaitingUser("a question"), date: date)
    let details = [child: CoordinationEventDetail(lastMessage: "Pushed.")]
    let composed = CoordinationInbox.composed(for: [ended, waits, ended], details: details)
    #expect(composed.lastMessages == 1)
    #expect(composed.text.components(separatedBy: "Its last message: ").count - 1 == 1)
    #expect(composed.text.hasSuffix("finished its turn.\n  Its last message: Pushed."))
  }

  @Test("A child seen at rest before its first turn is not told as having ended one")
  func silentTurnOfAWorkingChild() {
    let started = SessionID()
    let reported = SessionID()
    let rested = SessionID()
    let date = Date()
    func ended(_ id: SessionID) -> CoordinationEvent {
      CoordinationEvent(childID: id, childName: "c", kind: .turnEnded, date: date)
    }
    let stopped = CoordinationEvent(childID: started, childName: "c", kind: .stopped, date: date)
    let events = [ended(started), ended(reported), ended(rested), stopped]
    let unread = SessionID()
    let details = [
      started: CoordinationEventDetail(saidNothing: true),
      reported: CoordinationEventDetail(lastMessage: "Pushed."),
      rested: CoordinationEventDetail(saidNothing: true),
    ]
    let told = CoordinationInbox.told(events, details: details, working: [started, reported])
    // Said something, or at rest: told. Only the turn that said nothing of a child at work is not.
    #expect(told == [ended(reported), ended(rested), stopped])
    // A turn nothing is known of is told: its conversation was not read, or it is past those
    // one message shows.
    #expect(
      CoordinationInbox.told([ended(unread)], details: details, working: [unread])
        == [ended(unread)])
    #expect(CoordinationInbox.told(events, details: details, working: []) == events)
  }

  @Test("A coordinator compacted by the application is told so with its next events (#690)")
  func compactedLine() {
    let message = CoordinationInbox.message(for: [event(.turnEnded, at: 0)], compacted: true)
    #expect(message.hasPrefix("[Polyvibe] 1 event:"))
    #expect(message.hasSuffix("- " + CoordinatorInstructions.compactedLine))
    #expect(RelayedMessage(message)?.sender == .application)
  }

  @Test("What arrives while a coordinator is being told stays, for the next message")
  func arrivesWhileTold() {
    var inbox = CoordinationInbox()
    inbox.add(event(.turnEnded, at: 0), for: coordinator)
    let told = inbox.events(for: coordinator)
    let other = CoordinationEvent(
      childID: SessionID(), childName: "#352", kind: .awaitingUser("a question"),
      date: Date(timeIntervalSince1970: 4))
    inbox.add(other, for: coordinator)
    inbox.remove(told, for: coordinator)
    #expect(inbox.events(for: coordinator) == [other])
  }

  @Test("A dropped coordinator is told nothing")
  func dropped() {
    var inbox = CoordinationInbox()
    inbox.add(event(.stopped, at: 0), for: coordinator)
    inbox.forget(coordinator)
    #expect(inbox.isEmpty)
  }
}

@Suite("Coordinators and their children in the sidebar")
struct SessionHierarchyTests {
  let parentID = SessionID()

  @Test("Each child follows its coordinator, in the coordinator's column, whatever its own")
  func childrenUnderParent() {
    let parent = session("V2", id: parentID, task: .doing, rank: 2, coordination: .coordinator)
    let done = session("#351", task: .done, rank: 0, coordination: .child(of: parentID))
    let todo = session("#352", task: .todo, rank: 1, coordination: .child(of: parentID))
    let alone = session("Alone", task: .doing, rank: 3)
    let sessions = [done, todo, parent, alone]
    let filter = SessionFilter(column: .doing, sort: .manual)

    #expect(
      SessionHierarchy.apply(filter, to: sessions).map(\.name) == ["V2", "#351", "#352", "Alone"])
    #expect(SessionHierarchy.apply(SessionFilter(column: .done), to: sessions).isEmpty)
    #expect(SessionHierarchy.apply(SessionFilter(column: .todo), to: sessions).isEmpty)
    let byID = SessionHierarchy.index(sessions)
    #expect(SessionHierarchy.column(of: done, in: byID) == .doing)
  }

  @Test("A child of a child, or two sessions each the other's child, still show")
  func nested() {
    let otherID = SessionID()
    let a = session("A", id: parentID, task: .doing, coordination: .child(of: otherID))
    let b = session("B", id: otherID, task: .doing, coordination: .child(of: parentID))
    let doing = SessionFilter(column: .doing)
    #expect(Set(SessionHierarchy.apply(doing, to: [a, b]).map(\.name)) == ["A", "B"])
    let root = session("Root", task: .doing, coordination: .coordinator)
    let middle = session("Middle", id: otherID, task: .doing, coordination: .child(of: root.id))
    let leaf = session("Leaf", task: .doing, coordination: .child(of: otherID))
    #expect(
      Set(SessionHierarchy.apply(doing, to: [root, middle, leaf]).map(\.name))
        == ["Root", "Middle", "Leaf"])
  }

  @Test("A search that finds a child shows its coordinator, and only the children found")
  func search() {
    let parent = session("V2", id: parentID, task: .doing, coordination: .coordinator)
    let found = session("Dictation", task: .doing, coordination: .child(of: parentID))
    let other = session("Guide", task: .doing, coordination: .child(of: parentID))
    var filter = SessionFilter(column: .doing)
    filter.searchText = "dicta"
    #expect(
      SessionHierarchy.apply(filter, to: [parent, found, other]).map(\.name) == ["V2", "Dictation"])
    filter.searchText = "V2"
    #expect(
      SessionHierarchy.apply(filter, to: [parent, found, other]).map(\.name).count == 3)
  }

  @Test("A child whose coordinator is archived or gone is an ordinary session in its own column")
  func orphan() {
    let archived = session("V2", id: parentID, status: .archived, coordination: .coordinator)
    let child = session("#351", task: .done, coordination: .child(of: parentID))
    let lost = session("#352", task: .done, coordination: .child(of: SessionID()))
    #expect(
      SessionHierarchy.apply(SessionFilter(column: .done), to: [archived, child, lost]).map(\.name)
        .sorted() == ["#351", "#352"])
  }

  @Test("Children stay under a session coordination was turned off for")
  func turnedOff() {
    let parent = session("V2", id: parentID, task: .doing)
    let child = session("#351", task: .done, coordination: .child(of: parentID))
    #expect(
      SessionHierarchy.apply(SessionFilter(column: .doing), to: [child, parent]).map(\.name)
        == ["V2", "#351"])
  }
}

@Suite("What a coordinator reads of its children")
struct CoordinationDigestTests {
  private func request(_ content: AgentRequestContent) -> AgentRequest {
    AgentRequest(
      id: AgentRequestID(sessionID: SessionID(), key: "1"), receivedAt: Date(),
      kind: .approval, content: content, reference: AgentToolReference(tool: "Bash"), isShown: true)
  }

  @Test("A permission says the tool and what it would run, its control characters named")
  func permission() {
    let summary = CoordinationDigest.summary(
      of: request(
        .permission(
          AgentToolPermission(
            tool: .shell, toolName: "Bash", subject: "rm -rf build\u{1B}[2J", purpose: nil,
            details: nil))))
    #expect(summary.hasPrefix("permission to use Bash: rm -rf build"))
    #expect(!summary.contains("\u{1B}"))
  }

  @Test("The last entries are kept, within the limit, in their order")
  func transcript() {
    let entries = (0..<30).map {
      ConversationEntry(id: "\($0)", content: .agentText("answer \($0)"))
    }
    let text = CoordinationDigest.transcript(entries, last: 3)
    #expect(text == "Agent: answer 27\n\nAgent: answer 28\n\nAgent: answer 29")
    let bounded = CoordinationDigest.transcript(entries, last: 100, limit: 40)
    #expect(bounded.count <= 40)
    #expect(bounded.hasSuffix("answer 29"))
  }

  @Test("A turn's last words are told on one line, bounded; a turn that said nothing has none")
  func lastAgentMessage() {
    func entry(_ content: ConversationEntry.Content) -> ConversationEntry {
      ConversationEntry(id: UUID().uuidString, content: content)
    }
    let turn = [
      entry(.agentText("An earlier turn.")),
      entry(.userPrompt("Go on.", attachments: [])),
      entry(.agentText("Working on it.")),
      entry(.agentText("Done:\n- pushed\n- CI green\u{1B}[0m")),
      entry(.agentText("  \n")),
    ]
    let last = CoordinationDigest.lastAgentMessage(turn)
    #expect(last?.hasPrefix("Done: - pushed - CI green") == true)
    #expect(last?.contains("\u{1B}") == false)
    #expect(CoordinationDigest.lastAgentMessage(turn, limit: 10) == "Done: - p…")
    let silent = [entry(.agentText("An earlier turn.")), entry(.userPrompt("Go on.", attachments: []))]
    #expect(CoordinationDigest.lastAgentMessage(silent) == nil)
    #expect(CoordinationDigest.lastAgentMessage([]) == nil)
  }

  @Test("A child asked something as soon as it rested is told by the turn that ended")
  func lastAgentMessageOfTheTurnThatEnded() {
    let ended = Date(timeIntervalSince1970: 1_000)
    func entry(_ content: ConversationEntry.Content, at offset: TimeInterval) -> ConversationEntry {
      ConversationEntry(
        id: UUID().uuidString, date: ended.addingTimeInterval(offset), content: content)
    }
    let report = entry(.agentText("Pushed, CI green."), at: -1)
    let asked = entry(.userPrompt("Now rebase.", attachments: []), at: 1)
    let gone = [entry(.userPrompt("Go on.", attachments: []), at: -60), report, asked]
    // Read as it stands, the child is in a turn that said nothing yet.
    #expect(CoordinationDigest.lastAgentMessage(gone) == nil)
    #expect(CoordinationDigest.lastAgentMessage(gone, endedAt: ended) == "Pushed, CI green.")
    // What the new turn already said is not the ended turn's.
    let further = gone + [entry(.agentText("Rebasing."), at: 2)]
    #expect(CoordinationDigest.lastAgentMessage(further, endedAt: ended) == "Pushed, CI green.")
    // A turn that said nothing stays without words, whatever came after it.
    let silent = [entry(.agentText("Earlier."), at: -90), entry(.userPrompt("Go.", attachments: []), at: -60), asked]
    #expect(CoordinationDigest.lastAgentMessage(silent, endedAt: ended) == nil)
    // Nothing was asked since: the same as without the date.
    #expect(CoordinationDigest.lastAgentMessage([report], endedAt: ended) == "Pushed, CI green.")
  }

  @Test("A prompt the CLI kept and submitted as the turn ended opens the next turn")
  func promptDatedJustBeforeTheEnd() {
    let ended = Date(timeIntervalSince1970: 1_000)
    func entry(_ content: ConversationEntry.Content, at offset: TimeInterval) -> ConversationEntry {
      ConversationEntry(
        id: UUID().uuidString, date: ended.addingTimeInterval(offset), content: content)
    }
    let asked = entry(.userPrompt("Go on.", attachments: []), at: -60)
    let report = entry(.agentText("Pushed, CI green."), at: -1)
    // Submitted by the CLI before the application heard of the end: dated before it.
    let kept = entry(.userPrompt("Now rebase.", attachments: []), at: -0.2)
    #expect(
      CoordinationDigest.lastAgentMessage([asked, report, kept], endedAt: ended)
        == "Pushed, CI green.")
    // A turn as short as that, answered before its end, is the one that ended.
    let short = [asked, report, entry(.userPrompt("Thanks.", attachments: []), at: -3)]
    let answered = short + [entry(.agentText("Welcome."), at: -1)]
    #expect(CoordinationDigest.lastAgentMessage(answered, endedAt: ended) == "Welcome.")
    // What the next turn says after the end does not make its prompt the ended turn's.
    let further = [asked, report, kept, entry(.agentText("Rebasing."), at: 2)]
    #expect(
      CoordinationDigest.lastAgentMessage(further, endedAt: ended) == "Pushed, CI green.")
  }

  @Test("Words older than the agent's start are those of no turn seen to end")
  func lastAgentMessageSinceTheStart() {
    let ended = Date(timeIntervalSince1970: 10_000)
    func entry(_ content: ConversationEntry.Content, at offset: TimeInterval) -> ConversationEntry {
      ConversationEntry(
        id: UUID().uuidString, date: ended.addingTimeInterval(offset), content: content)
    }
    // Resumed with its conversation, seen at rest, then asked: the old report is no news.
    let resumed = [
      entry(.userPrompt("Go on.", attachments: []), at: -7_200),
      entry(.agentText("Pushed, CI green."), at: -7_000),
      entry(.userPrompt("Now rebase.", attachments: []), at: 1),
    ]
    let start = ended.addingTimeInterval(-30)
    #expect(CoordinationDigest.lastAgentMessage(resumed, endedAt: ended, since: start) == nil)
    #expect(
      CoordinationDigest.lastAgentMessage(
        resumed, endedAt: ended, since: ended.addingTimeInterval(-8_000)) == "Pushed, CI green.")
  }
}

@Suite("When the application compacts a coordinator (#690)")
struct CoordinationCompactionTests {
  let now = Date(timeIntervalSince1970: 100_000)

  func context(_ tokens: Int, rest: TimeInterval, compactedBefore: TimeInterval? = nil)
    -> ContextWindowUsage
  {
    ContextWindowUsage(
      usedTokens: tokens, measuredAt: now.addingTimeInterval(-rest),
      lastCompaction: compactedBefore.map { .init(date: now.addingTimeInterval(-$0)) })
  }

  func trigger(
    _ context: ContextWindowUsage?, eventsDue: Bool = false, expectsEvents: Bool = true,
    lastAttempt: TimeInterval? = nil
  ) -> CoordinationCompaction.Trigger? {
    CoordinationCompaction.trigger(
      context: context, eventsDue: eventsDue, expectsEvents: expectsEvents,
      lastAttempt: lastAttempt.map { now.addingTimeInterval(-$0) }, now: now)
  }

  @Test("A context compacted since the last answer is not known: its figure is the one before")
  func knownTokens() {
    #expect(CoordinationCompaction.knownTokens(of: nil) == nil)
    #expect(CoordinationCompaction.knownTokens(of: context(80_000, rest: 30)) == 80_000)
    #expect(
      CoordinationCompaction.knownTokens(of: context(80_000, rest: 30, compactedBefore: 600))
        == 80_000)
    #expect(
      CoordinationCompaction.knownTokens(of: context(300_000, rest: 30, compactedBefore: 5)) == nil)
  }

  @Test("A large context is compacted before it is told anything, a small one is told at once")
  func beforeDelivery() {
    #expect(trigger(context(150_000, rest: 30), eventsDue: true) == .delivery)
    #expect(trigger(context(149_999, rest: 30), eventsDue: true) == nil)
    // Its cache gone or not: what follows is read from a short context either way.
    #expect(trigger(context(400_000, rest: 7_200), eventsDue: true) == .delivery)
  }

  @Test("At rest, a coordinator is compacted while its cache still holds, if it will be told more")
  func atRest() {
    #expect(trigger(context(120_000, rest: 45 * 60)) == .idle)
    #expect(trigger(context(120_000, rest: 44 * 60)) == nil)
    // Little is left to take out of it: the compaction would cost more than it spares.
    #expect(trigger(context(119_999, rest: 50 * 60)) == nil)
    // Past the hour nothing is read from the cache: it waits for something to tell.
    #expect(trigger(context(200_000, rest: 60 * 60)) == nil)
    #expect(trigger(context(200_000, rest: 50 * 60), expectsEvents: false) == nil)
  }

  @Test("Never without its context, nor twice in a row")
  func guards() {
    #expect(trigger(nil, eventsDue: true) == nil)
    #expect(trigger(context(300_000, rest: 30), eventsDue: true, lastAttempt: 599) == nil)
    #expect(trigger(context(300_000, rest: 30), eventsDue: true, lastAttempt: 600) == .delivery)
    // Compacted by its CLI a moment ago.
    #expect(trigger(context(300_000, rest: 30, compactedBefore: 300), eventsDue: true) == nil)
    #expect(
      trigger(context(300_000, rest: 30, compactedBefore: 3_600), eventsDue: true) == .delivery)
    // Compacted since its last answer: the figure is the context before, whatever its age.
    #expect(trigger(context(300_000, rest: 50 * 60, compactedBefore: 40 * 60)) == nil)
  }

  @Test("A compaction asked for is done once the CLI wrote it, and waited for five minutes")
  func outcome() {
    let run = CoordinationCompaction.Run(
      since: now.addingTimeInterval(-60), trigger: .delivery, tokensBefore: 200_000)
    func outcome(_ context: ContextWindowUsage?, after seconds: TimeInterval = 0)
      -> CoordinationCompaction.Outcome
    {
      CoordinationCompaction.outcome(
        of: run, context: context, now: now.addingTimeInterval(seconds))
    }
    #expect(outcome(context(200_000, rest: 120)) == .running)
    #expect(outcome(context(200_000, rest: 120, compactedBefore: 3_600)) == .running)
    #expect(outcome(context(200_000, rest: 120, compactedBefore: 30)) == .done)
    #expect(outcome(nil, after: 239) == .running)
    #expect(outcome(nil, after: 240) == .timedOut)
  }
}

@Suite("What an agent was started with")
struct ProcessArgumentsTests {
  @Test("A running process's arguments are read, its own executable first; a gone one has none")
  func arguments() throws {
    let own = try #require(ProcessArguments.of(getpid()))
    #expect(own.first == CommandLine.arguments.first)
    #expect(ProcessArguments.of(-1) == nil)
  }

  #if os(Linux)
    /// An agent's command line is long: its instructions are in it. From 4096 bytes on, Foundation
    /// gave more bytes than it had read, and the process could stop on them (#850).
    @Test(
      "A long command line is read whole, and nothing after it (#850)",
      arguments: [100, 4_000, 4_096, 5_000, 8_192, 20_000, 100_000])
    func longCommandLine(length: Int) throws {
      let expected = [
        "/bin/sh", "-c", "echo; read -r line", "sh", String(repeating: "é", count: length / 2), "",
        "end",
      ]
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = Array(expected.dropFirst())
      let input = Pipe()
      let output = Pipe()
      process.standardInput = input
      process.standardOutput = output
      try process.run()
      // Its program runs: the kernel may still be writing its arguments as `run` returns.
      #expect(output.fileHandleForReading.availableData == Data("\n".utf8))
      let read = (0..<50).map { _ in ProcessArguments.of(process.processIdentifier) }
      try input.fileHandleForWriting.close()
      process.waitUntilExit()
      // The sizes alone: the lines are long.
      #expect(read.filter { $0 != expected }.map { $0?.map(\.utf8.count) } == [])
      #expect(ProcessArguments.of(process.processIdentifier) == nil)
    }

    @Test("No bytes, a line cut short, bytes that are no UTF-8: read as they can be (#850)")
    func oddCommandLines() {
      #expect(ProcessArguments.split([]) == nil)
      #expect(ProcessArguments.split([0]) == [""])
      #expect(ProcessArguments.split(Array("a\0\0b\0".utf8)) == ["a", "", "b"])
      #expect(ProcessArguments.split(Array("a\0cut".utf8)) == ["a", "cut"])
      let invalid: [UInt8] = [0x61, 0, 0xFF, 0x62, 0xC3, 0]
      #expect(ProcessArguments.split(invalid) == ["a", "\u{FFFD}b\u{FFFD}"])
    }
  #endif
}

@Suite("Messages kept for a child at rest (#464)")
struct OutboxWaitTests {
  let start = Date(timeIntervalSince1970: 1_000)

  @Test("Told once, after two minutes, only for a child kept from them at rest")
  func stuck() {
    var wait = OutboxWait(since: start, block: .promptText)
    #expect(!wait.isStuck(at: start.addingTimeInterval(119)))
    #expect(wait.isStuck(at: start.addingTimeInterval(120)))
    wait.told = true
    #expect(!wait.isStuck(at: start.addingTimeInterval(600)))
    #expect(!OutboxWait(since: start, block: .working).isStuck(at: start.addingTimeInterval(600)))
    #expect(!OutboxWait(since: start).isStuck(at: start.addingTimeInterval(600)))
    #expect(
      !OutboxWait(since: start, block: .awaitingUser).isStuck(at: start.addingTimeInterval(600)))
  }

  @Test("The coordinator is told why, and to call the user when only they can clear it")
  func line() {
    let id = SessionID()
    let event = CoordinationEvent(
      childID: id, childName: "API", kind: .messagesStuck(2, .promptText), date: start)
    #expect(event.line.contains("The 2 messages you sent “API”"))
    #expect(event.line.contains("its prompt holds text the user left there"))
    #expect(event.line.contains("call them"))
    let one = CoordinationEvent(
      childID: id, childName: "API", kind: .messagesStuck(1, .recentKeyboard), date: start)
    #expect(
      one.line.contains("The message you sent “API” (\(id.rawValue.uuidString)) is still not typed")
    )
    #expect(!one.line.contains("call them"))
  }
}
