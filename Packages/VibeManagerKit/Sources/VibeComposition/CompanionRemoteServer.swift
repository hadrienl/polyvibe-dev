import CompanionCore
import Foundation
import ImageIO
import Observation
import VibeApplication
import VibeConversationUI
import VibeDomain
import VibeUI
import os

/// The application's end of the direct channel (#399, #400): what a paired phone sees and does,
/// read from and done through the same model as the window. The companion agent only relays.
///
/// Each phone gets every session at once and at each change, and the conversation it shows, whole,
/// at each change of it — both served by `feed`, away from the main actor (#919), from what this
/// end reads of the sessions. What it asks is done as the window's own controls do it: a message
/// goes through the conversation's composer, an answer through `AppModel.answer`, a status through
/// `AppModel.setTaskStatus`.
@MainActor
final class CompanionRemoteServer {
  private static let logger = Logger(
    subsystem: "eu.hadrien.VibeManager.companion", category: "remote")
  /// The sessions are read again at most this often: an agent at work changes its session's
  /// activity many times a second, and each reading rebuilds the whole list.
  static let sessionsInterval = Duration.milliseconds(400)

  private struct Peer {
    var protocolVersion = 1
    var shown: SessionID?
    /// The conversation it counts as a viewer of.
    var viewed: ConversationModel?
    /// The web view it shows, mirrored.
    var web: CompanionWebMirror?
  }

  private weak var appModel: AppModel?
  private let send: @Sendable (String, RemoteMessage) -> Void
  /// What the phones read, served away from the main actor: given each phone's words before this
  /// end, by whoever relays them.
  nonisolated let feed: CompanionRemoteFeed
  private let attachmentsFolder: URL
  /// The files phones send ahead of their messages (#698), until a message claims them.
  private let inbox: RemoteTransferInbox
  /// The last of the phones' chunks, which the next one waits for: written in the order sent.
  private var transferWork: Task<Void, Never>?
  /// The chunks of each phone waiting to be written: past twice the window it sends ahead of its
  /// acknowledgements, a phone floods the Mac, and its chunks are refused.
  private var queuedChunks: [String: Int] = [:]
  /// Deletes, every minute, the files of phones that went silent.
  private var sweeping: Task<Void, Never>?
  private var peers: [String: Peer] = [:]
  /// Whether the sessions are read under observation: only while a phone is there.
  private(set) var observesSessions = false
  /// Grows at each start and stop of the observation: a reading of an earlier one is dropped.
  private var sessionsGeneration = 0
  private var lastSessionsRead: ContinuousClock.Instant?
  /// Grows at each reading handed to the feed, which drops one arriving after a later one.
  private var stateRevision = 0
  private var searchIndex: SessionSearchIndex?
  /// The last of the phones' folder requests, which the next one waits for.
  private var folderWork: Task<Void, Never>?
  /// The quotas the phones watch (#630); `nil` without usage tracking at all.
  private lazy var quotaFeed: CompanionQuotaFeed? = appModel?.usage.map { usage in
    CompanionQuotaFeed(usage: usage) { [weak self] peer, quotas in
      self?.send(peer, .quotas(quotas))
    }
  }

  private lazy var usageFeed: CompanionUsageFeed? = appModel?.usage.map { usage in
    CompanionUsageFeed(
      usage: usage, sessions: { [weak self] in self?.appModel?.sessions ?? [] },
      agentNames: { [weak self] in
        Dictionary(
          (self?.appModel?.agentDescriptors ?? []).map { ($0.id.rawValue, $0.displayName) },
          uniquingKeysWith: { first, _ in first })
      }
    ) { [weak self] peer, figures in
      self?.send(peer, .sessionUsage(figures))
    }
  }

  /// `incomingFolder` holds the files still on their way, apart from `attachmentsFolder`'s: what
  /// it holds at launch is a previous run's leftovers, and is deleted. `send` queues a message to
  /// a phone and returns at once, in the order it is called, from any actor.
  init(
    appModel: AppModel, macName: String, attachmentsFolder: URL, incomingFolder: URL,
    send: @escaping @Sendable (String, RemoteMessage) -> Void
  ) {
    self.appModel = appModel
    self.attachmentsFolder = attachmentsFolder
    inbox = RemoteTransferInbox(folder: incomingFolder)
    self.send = send
    let transcripts = appModel.conversations.transcripts
    feed = CompanionRemoteFeed(
      macName: macName, send: send,
      snapshots: { id in await transcripts?.watch(id) })
    let inbox = inbox
    sweeping = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        await inbox.sweep()
      }
    }
  }

  deinit { sweeping?.cancel() }

  /// The endpoint a connection is (#698): a phone's files are bounded across its connections.
  func identify(_ peer: String, endpointID: String) {
    let inbox = inbox
    inOrder { await inbox.identify(peer, as: endpointID) }
  }

  /// The link to the companion's agent is gone: no phone's files will ever be named, and no
  /// phone will say it left.
  func linkLost() {
    queuedChunks = [:]
    let inbox = inbox
    inOrder { await inbox.dropAll() }
    for peer in peers.keys {
      release(peer)
      peers[peer]?.web?.stop()
      quotaFeed?.stop(peer)
    }
    peers = [:]
    stopObservingSessions()
    let feed = feed
    Task { await feed.linkLost() }
  }

  func receive(_ message: RemoteMessage, from peer: String) {
    switch message {
    case .hello(let version, let deviceName):
      Self.logger.notice(
        "\(peer, privacy: .public): hello from \(deviceName, privacy: .public)")
      // A phone saying hello again starts over: what it watched before goes.
      release(peer)
      peers[peer]?.web?.stop()
      quotaFeed?.stop(peer)
      dropTransfers(of: peer)
      // Welcomed by the feed already, with the sessions it knew.
      peers[peer] = Peer(protocolVersion: version)
      observeSessions()
    case .show(let id):
      guard peers[peer] != nil else { return }
      let sessionID = id.flatMap(UUID.init(uuidString:)).map(SessionID.init(rawValue:))
      release(peer)
      peers[peer]?.shown = sessionID
      if let sessionID { follow(sessionID, for: peer) }
    case .send(let id, let text):
      Task {
        let result = await self.type(text, into: id, for: peer)
        if let failure = result.failure { self.send(peer, .failure(failure)) }
      }
    case .sendFiles(let id, let text, let files):
      Task {
        let result = await self.type(text, into: id, files: .inline(files), for: peer)
        if let failure = result.failure { self.send(peer, .failure(failure)) }
      }
    case .fileChunk(let chunk):
      guard peers[peer] != nil else { return }
      receive(chunk, from: peer)
    case .cancelTransfer(let transferID):
      let inbox = inbox
      inOrder { await inbox.cancel(transferID, from: peer) }
    case .sendTransferred(let id, let requestID, let text, let transferIDs):
      Task {
        let result = await self.type(text, into: id, files: .transferred(transferIDs), for: peer)
        self.send(
          peer,
          .transferredSent(
            sessionID: id, requestID: requestID, sent: result.sent, quoted: false,
            failure: result.failure))
      }
    case .sendReplyTransferred(let id, let requestID, let text, let transferIDs, let reply):
      Task {
        let result = await self.type(
          text, into: id, files: .transferred(transferIDs), for: peer, reply: reply)
        self.send(
          peer,
          .transferredSent(
            sessionID: id, requestID: requestID, sent: result.sent, quoted: result.quoted,
            failure: result.failure))
      }
    case .prepareReply(let id, let requestID, let sourceID, let excerpt):
      let entries = peers[peer]?.viewed?.snapshot.entries ?? []
      let reply =
        peers[peer]?.shown == Self.sessionID(id)
        ? CompanionRemoteReply.prepare(sourceID: sourceID, excerpt: excerpt, entries: entries) : nil
      send(peer, .replyPrepared(sessionID: id, requestID: requestID, reply: reply))
    case .sendReply(let id, let requestID, let text, let files, let reply):
      Task {
        let result = await self.type(
          text, into: id, files: .inline(files), for: peer, reply: reply)
        self.send(
          peer,
          .replySent(sessionID: id, requestID: requestID, sent: result.sent, quoted: result.quoted))
      }
    case .answer(let id, let requestID, let choiceIDs, let text):
      Task {
        await self.answer(
          id, requestID: requestID, answers: [RemoteAnswer(choiceIDs: choiceIDs, text: text)],
          for: peer)
      }
    case .answers(let id, let requestID, let answers):
      Task { await self.answer(id, requestID: requestID, answers: answers, for: peer) }
    case .setStatus(let id, let status):
      guard let appModel, let sessionID = Self.sessionID(id),
        let taskStatus = SessionTaskStatus(rawValue: status.rawValue)
      else { return }
      Task { await appModel.setTaskStatus(taskStatus, for: sessionID) }
    case .search(let query, let token):
      Task { await self.search(query, token: token, for: peer) }
    case .newSessionOptions:
      Task { await self.offerNewSession(to: peer) }
    case .createSession(let request):
      Task { await self.create(request, for: peer) }
    case .icon(let id):
      Task {
        guard let png = await appModel?.companionIconPNG(id).flatMap({ Self.thumbnail($0) })
        else { return }
        send(peer, .iconData(id: id, png: png))
      }
    case .folderIcon(let path):
      Task {
        let png = await appModel?.companionProjectIcon(inFolder: path).flatMap {
          Self.thumbnail($0)
        }
        send(peer, .folderIconData(path: path, png: png))
      }
    case .close(let id):
      guard let appModel, let sessionID = Self.sessionID(id) else { return }
      Task { await appModel.close(sessionID) }
    case .restart(let id):
      guard let appModel, let sessionID = Self.sessionID(id) else { return }
      Task {
        await appModel.restart(sessionID)
        if appModel.pendingRestart?.sessionID == sessionID {
          send(peer, .failure(.restartNeedsMac))
        }
      }
    case .interrupt(let id):
      guard let sessionID = Self.sessionID(id) else { return }
      Self.logger.notice("\(peer, privacy: .public): interrupt \(id, privacy: .public)")
      Task { await appModel?.companionInterrupt(sessionID) }
    case .showWeb(let id):
      peers[peer]?.web?.stop()
      peers[peer]?.web = nil
      guard let appModel, let sessionID = id.flatMap(Self.sessionID) else { return }
      let mirror = CompanionWebMirror(
        sessionID: sessionID, appModel: appModel,
        send: { [weak self] message in self?.send(peer, message) })
      peers[peer]?.web = mirror
      mirror.start()
    case .web(let id, let action):
      guard let mirror = peers[peer]?.web, mirror.sessionID.rawValue.uuidString == id else {
        return
      }
      Task { await mirror.perform(action) }
    case .httpRequest(let request):
      let folders = peers[peer]?.web?.fileFolders ?? []
      Task {
        let response = await CompanionWebMirror.fetch(request, fileFolders: folders)
        send(peer, .httpResponse(response))
      }
    case .listFolder(let path):
      onDisk(for: peer) { [.folderListing(Self.listing(of: path))] }
    case .createFolder(let parent, let name):
      onDisk(for: peer) {
        let failure = Self.createFolder(named: name, in: parent)
        // Always, for the phone's list not to contradict the refusal.
        return [.folderListing(Self.listing(of: parent))]
          + (failure.map { [.folderNotCreated($0)] } ?? [])
      }
    case .watchQuotas(let watch):
      guard peers[peer] != nil else { return }
      quotaFeed?.watch(watch, for: peer)
    case .welcome, .sessions, .conversation, .searchResults, .failure, .newSessionOffer, .created,
      .folderListing, .folderNotCreated, .iconData, .webState, .attachmentData, .httpResponse,
      .folderIconData, .quotas, .sessionUsage, .replyPrepared, .replySent, .transferReceived,
      .transferRefused, .transferredSent, .attachmentImage:
      // A picture of an attachment is the feed's to send.
      break
    }
  }

  func closed(_ peer: String) {
    release(peer)
    // What it was sending will never be named: deleted.
    dropTransfers(of: peer)
    peers[peer]?.web?.stop()
    quotaFeed?.stop(peer)
    peers[peer] = nil
    if peers.isEmpty { stopObservingSessions() }
    Self.logger.notice("\(peer, privacy: .public): gone")
  }

  /// Chunks and cancellations, one after the other in the order they came, off the main actor.
  private func inOrder(_ work: @escaping @MainActor () async -> Void) {
    let previous = transferWork
    transferWork = Task {
      await previous?.value
      await work()
    }
  }

  private func dropTransfers(of peer: String) {
    queuedChunks[peer] = nil
    let inbox = inbox
    inOrder { await inbox.drop(peer) }
  }

  /// A chunk written in its turn, unless the phone sends far more than it is acknowledged.
  private func receive(_ chunk: RemoteFileChunk, from peer: String) {
    let inbox = inbox
    guard queuedChunks[peer, default: 0] < 2 * RemoteTransfer.window else {
      send(peer, .transferRefused(transferID: chunk.transferID, .fileNotReceived))
      inOrder { await inbox.cancel(chunk.transferID, from: peer) }
      return
    }
    queuedChunks[peer, default: 0] += 1
    inOrder { [weak self] in
      let answer = await inbox.receive(chunk, from: peer)
      guard let self else { return }
      if let queued = self.queuedChunks[peer] {
        self.queuedChunks[peer] = queued > 1 ? queued - 1 : nil
      }
      self.send(peer, answer)
    }
  }

  /// The files the inbox still holds once what was asked before is done, for the tests.
  var heldTransfers: Int {
    get async {
      await transferWork?.value
      return await inbox.heldCount
    }
  }

  /// The phone no longer shows its conversation: one viewer less.
  private func release(_ peer: String) {
    usageFeed?.stop(peer)
    guard let model = peers[peer]?.viewed else { return }
    model.remoteViewers = max(0, model.remoteViewers - 1)
    peers[peer]?.viewed = nil
  }

  // MARK: - Sessions

  /// Reads the sessions under observation and hands them to the feed at each change, at most
  /// every `sessionsInterval`, until no phone is left.
  private func observeSessions() {
    guard !observesSessions else { return }
    observesSessions = true
    sessionsGeneration += 1
    readSessions(generation: sessionsGeneration)
  }

  /// The last phone went: nothing reads the sessions until the next one says hello. The feed
  /// keeps the last list, for that phone to have one at once.
  private func stopObservingSessions() {
    observesSessions = false
    sessionsGeneration += 1
  }

  private func readSessions(generation: Int) {
    guard let appModel, observesSessions, generation == sessionsGeneration else { return }
    lastSessionsRead = .now
    let state = withObservationTracking {
      Self.macState(of: appModel)
    } onChange: { [weak self] in
      Task { @MainActor in self?.sessionsChanged(generation: generation) }
    }
    hand(state)
  }

  /// Read again once `sessionsInterval` has passed since the last reading: the changes made
  /// meanwhile come together in it.
  private func sessionsChanged(generation: Int) {
    guard observesSessions, generation == sessionsGeneration else { return }
    let elapsed = lastSessionsRead.map { $0.duration(to: .now) } ?? Self.sessionsInterval
    let wait = Self.sessionsInterval - elapsed
    guard wait > .zero else { return readSessions(generation: generation) }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: wait)
      self?.readSessions(generation: generation)
    }
  }

  /// To the feed, which sends the list to every phone unless it is what was sent last.
  @discardableResult
  private func hand(_ state: CompanionRemoteFeed.MacState) -> Task<Void, Never> {
    stateRevision += 1
    let revision = stateRevision
    let feed = feed
    return Task { await feed.publish(state, revision: revision) }
  }

  /// The sessions, with the request each waits on and its theme: what the phones read that only
  /// the main actor knows.
  static func macState(of appModel: AppModel) -> CompanionRemoteFeed.MacState {
    var state = CompanionRemoteFeed.MacState(sessions: remoteSessions(of: appModel))
    // Most sessions share a theme: each is made once.
    var themes: [String?: RemoteTheme] = [:]
    for session in appModel.sessions {
      let id = session.id.rawValue.uuidString
      let theme = themes[session.conversationTheme] ?? theme(of: session, in: appModel)
      themes[session.conversationTheme] = theme
      state.themes[id] = theme
      state.requests[id] = appModel.shownActivity(for: session.id)?.requests.first.flatMap(
        request(of:))
    }
    return state
  }

  static func remoteSessions(of appModel: AppModel) -> [RemoteSession] {
    let names = Dictionary(
      appModel.agentDescriptors.map { ($0.id.rawValue, $0.displayName) },
      uniquingKeysWith: { first, _ in first })
    return appModel.sessions.map { session in
      // Its group, as the sidebar files it: a worktree's under its repository (#525).
      let path = appModel.folderKey(for: session)?.path ?? ""
      let label =
        appModel.folderLabels[SessionFolderKey(path: path)]
        ?? (path.isEmpty ? "" : (path as NSString).lastPathComponent)
      let state = appModel.shownActivity(for: session.id)
      let providerID = session.agent?.providerID ?? ""
      var coordinatorID: String?
      var isCoordinator = false
      switch session.coordination {
      case .coordinator: isCoordinator = true
      case .child(let id): coordinatorID = id.rawValue.uuidString
      case nil: break
      }
      return RemoteSession(
        id: session.id.rawValue.uuidString, name: session.name, folderPath: path,
        folderName: label, agentName: names[providerID] ?? providerID,
        status: RemoteTaskStatus(rawValue: session.taskStatus.rawValue) ?? .doing,
        activity: activity(
          of: session, state: state, isLaunching: appModel.companionAgentRuns(session.id)),
        appearance: RemoteAppearance(
          symbol: session.appearance.symbolName, color: session.appearance.colorHex,
          iconID: session.appearance.iconID?.sha256),
        coordinatorID: coordinatorID, isCoordinator: isCoordinator,
        waitingFor: state?.requests.first.map(wait(of:)), updatedAt: session.updatedAt,
        rank: session.rank, hasStarted: session.hasEverStarted,
        hasShellMode: appModel.conversations.hasShellMode(session))
    }
  }

  /// - Parameter isLaunching: whether its agent runs or is being launched, which a session stored
  ///   closed until its process exists can be (#697). Told stopped, the phone would offer to
  ///   start it; told working, its field waits as for any agent at work, and no older phone needs
  ///   to learn a new state.
  private static func activity(
    of session: WorkSession, state: AgentActivityState?, isLaunching: Bool
  ) -> RemoteActivity {
    guard session.status == .active else { return isLaunching ? .working : .stopped }
    switch state?.activity {
    case .working: return .working
    case .awaitingUser: return .needsAttention
    case .idle, nil: return .idle
    }
  }

  /// What the request waits on, for the phone to say.
  private static func wait(of request: AgentRequest) -> RemoteWait {
    switch request.content {
    case .permission(let permission): .permission(permission.subject ?? permission.toolName)
    case .questions(let questions): .question(questions.first?.text ?? "")
    case .plan: .plan
    default: .other
    }
  }

  // MARK: - Conversation

  /// Counts the phone as a viewer of the conversation — read and published at the pace of one on
  /// screen — and hands the feed what its model holds, which the feed sends while its follow says
  /// nothing yet.
  private func follow(_ id: SessionID, for peer: String) {
    guard let appModel, let session = appModel.sessions.first(where: { $0.id == id }) else {
      send(peer, .failure(.sessionGone))
      return
    }
    if (peers[peer]?.protocolVersion ?? 1) >= 5 { usageFeed?.follow(id, for: peer) }
    let model = appModel.conversations.show(session)
    model.remoteViewers += 1
    peers[peer]?.viewed = model
    let snapshot = model.latestSnapshot
    let feed = feed
    Task { await feed.seed(snapshot, of: id, for: peer) }
  }

  /// The session's theme as the Mac draws it, in both appearances.
  static func theme(of session: WorkSession?, in appModel: AppModel) -> RemoteTheme {
    let themes = appModel.conversations.themes
    let appearance = appModel.conversations.appearance
    func palette(dark: Bool) -> (RemotePalette, ConversationTheme) {
      let theme = themes.displayed(
        appearance, session: session?.conversationTheme, isDark: dark, increasedContrast: false,
        reducedTransparency: false)
      func hex(_ color: ThemeColor) -> String {
        color.opacity < 1
          ? color.hex + String(format: "%02X", Int((color.opacity * 255).rounded())) : color.hex
      }
      return (
        RemotePalette(
          background: hex(theme.background), surface: hex(theme.surface),
          raised: hex(theme.raised), text: hex(theme.text),
          secondaryText: hex(theme.secondaryText), border: hex(theme.border),
          accent: hex(theme.accent), onAccent: hex(theme.onAccent), bubble: hex(theme.bubble),
          bubbleText: hex(theme.bubbleText), codeBackground: hex(theme.codeBackground),
          codeText: hex(theme.codeText), success: hex(theme.success), failure: hex(theme.failure),
          warning: hex(theme.warning), warningBackground: hex(theme.warningBackground)),
        theme
      )
    }
    let (light, lightTheme) = palette(dark: false)
    let (dark, _) = palette(dark: true)
    return RemoteTheme(light: light, dark: dark, fontStyle: lightTheme.fontStyle.rawValue)
  }

  /// `sources` says the entry each reply quotes, by the reply's id: the model's `replyLinks`,
  /// kept up to date as it lays out, so that no push searches the history again. Left out, they
  /// are read from `entries` themselves.
  nonisolated static func entries(
    _ entries: some Sequence<ConversationEntry>, replies: Bool = false,
    sources: [String: String]? = nil, limit: Int? = nil
  ) -> [RemoteEntry] {
    let entries = Array(entries)
    let sources = replies ? sources ?? CompanionRemoteReply.sources(of: entries) : [:]
    return entries.indices.suffix(limit ?? entries.count).compactMap { index in
      let entry = entries[index]
      let kind: RemoteEntry.Kind
      var relayed: RemoteRelayed?
      switch entry.content {
      case .userPrompt(let text, let attachments):
        relayed = RelayedMessage(text, attachments: attachments).map(Self.relayed)
        kind = .user(
          AttachedPaths.displayText(
            text, joinedCount: attachments.filter(\.isWrittenInText).count),
          attachments: attachments.enumerated().map { index, attachment in
            let url: URL? =
              switch attachment.source {
              case .file(let url), .fileWithEmbedded(let url, _): url
              default: nil
              }
            return RemoteAttachment(
              id: attachment.id,
              name: attachment.name ?? url?.lastPathComponent ?? "Image \(index + 1)",
              isImage: attachment.kind == .image, path: url?.path)
          })
      case .agentText(let text):
        kind = .agent(text)
      case .tool(let call):
        let title = ToolCallSummary.title(for: call)
        let running: Bool
        let failed: Bool
        switch call.state {
        case .running, .awaitingPermission: (running, failed) = (true, false)
        case .failed, .refused: (running, failed) = (false, true)
        default: (running, failed) = (false, false)
        }
        kind = .tool(
          symbol: title.symbolName, title: title.title, detail: title.outcome ?? title.detail,
          running: running, failed: failed)
      case .notice(let notice):
        switch notice {
        case .error(let text): kind = .notice(.error(text))
        case .interrupted: kind = .notice(.interrupted)
        case .compacted: kind = .notice(.compacted)
        case .shell(let run): kind = .notice(.shell(run.command))
        default: return nil
        }
      case .reasoning:
        return nil
      }
      if replies,
        let shown = CompanionRemoteReply.shown(
          entry, quoting: sources[entry.id], before: entries[..<index]),
        case .user(_, let attachments) = kind
      {
        return RemoteEntry(
          id: entry.id, kind: .user(shown.message, attachments: attachments), date: entry.date,
          reply: shown.reply)
      }
      return RemoteEntry(id: entry.id, kind: kind, date: entry.date, relayed: relayed)
    }
  }

  private nonisolated static func relayed(_ message: RelayedMessage) -> RemoteRelayed {
    let coordinator: String? =
      switch message.sender {
      case .application: nil
      case .coordinator(let name): name
      }
    return RemoteRelayed(
      coordinator: coordinator, children: message.children, body: message.body)
  }

  nonisolated static func request(of request: AgentRequest) -> RemoteRequest? {
    let id = request.id.key
    switch request.content {
    case .permission(let permission):
      // Labelled by the phone, in its language.
      var choices = [RemoteChoice(id: "allowOnce", label: "")]
      if permission.alwaysAllow != nil {
        choices.append(RemoteChoice(id: "allowAlways", label: ""))
      }
      choices.append(RemoteChoice(id: "deny", label: "", isDestructive: true))
      return RemoteRequest(
        id: id, kind: .permission, title: permission.purpose ?? "",
        subject: permission.subject ?? permission.toolName, choices: choices)
    case .questions(let questions):
      guard !questions.isEmpty else { return nil }
      return RemoteRequest(
        id: id,
        questions: questions.map { question in
          RemoteQuestion(
            header: question.header, title: question.text,
            choices: question.options.enumerated().map { index, option in
              RemoteChoice(id: String(index), label: option.label, detail: option.description)
            },
            allowsSeveral: question.allowsMultipleChoices, allowsText: question.allowsFreeText)
        })
    default:
      return nil
    }
  }

  private var sendingMessages: Set<String> = []

  // MARK: - Actions

  /// A message's files: inline from a phone of protocol 6 and before, sent ahead from a later one.
  enum MessageFiles {
    case inline([RemoteFile])
    case transferred([String])
  }

  /// Through the conversation's composer, as if typed in the window: a working agent gets it
  /// queued, an answer to a question goes as one. What the user left in the composer stays.
  /// Whether it went, its quote with it, and what to tell the phone when it did not.
  @discardableResult
  func type(
    _ text: String, into id: String, files: MessageFiles = .inline([]), for peer: String,
    reply: RemoteReply? = nil
  ) async -> (sent: Bool, quoted: Bool, failure: RemoteFailure?) {
    // The files named first, whatever becomes of the message: they were sent for it alone, and
    // are deleted if it does not go.
    let urls: [URL]
    switch files {
    case .inline(let files):
      urls = saved(files)
    case .transferred(let transferIDs):
      await transferWork?.value
      switch await inbox.claim(transferIDs, from: peer, into: newAttachmentFolder()) {
      case .files(let claimed): urls = claimed
      case .missing: return (false, false, .filesMissing)
      case .notStored: return (false, false, .fileNotReceived)
      }
    }
    let isTransferred = if case .transferred = files { true } else { false }
    func abandon() {
      // Files sent ahead are sent again with the next try; inline ones stay as they always did.
      guard isTransferred, let folder = urls.first?.deletingLastPathComponent() else { return }
      try? FileManager.default.removeItem(at: folder)
    }
    guard let appModel, let sessionID = Self.sessionID(id),
      let session = appModel.sessions.first(where: { $0.id == sessionID })
    else {
      abandon()
      return (false, false, .sessionGone)
    }
    // Remote sends on one conversation cannot borrow each other's temporary composer state.
    guard sendingMessages.insert(id).inserted else {
      abandon()
      return (false, false, .messageNotSent)
    }
    defer { sendingMessages.remove(id) }
    let model = appModel.conversations.show(session)
    let prepared: RemoteReply?
    if let reply {
      guard let sourceID = reply.sourceID,
        let checked = CompanionRemoteReply.prepare(
          sourceID: sourceID, excerpt: reply.excerpt, entries: model.snapshot.entries),
        checked == reply
      else {
        abandon()
        return (false, false, nil)
      }
      prepared = checked
    } else {
      prepared = nil
    }
    let target = prepared.flatMap { prepared in
      prepared.sourceID.map { sourceID in
        ReplyTarget(
          quote: ReplyQuote(
            excerpt: prepared.excerpt,
            author: prepared.author == .agent ? .agent : .user, date: prepared.date),
          blockID: sourceID)
      }
    }
    let result = await model.sendFromCompanion(text, files: urls, reply: target)
    if !result.sent { abandon() }
    return (result.sent, result.quoted, result.sent ? nil : .messageNotSent)
  }

  private func answer(
    _ id: String, requestID: String, answers: [RemoteAnswer], for peer: String
  ) async {
    if let failure = await give(id, requestID: requestID, answers: answers) {
      send(peer, .failure(failure))
    }
  }

  /// An answer from a notification of the phone (#401), given like one from the channel. Nobody
  /// waits for it: a request answered meanwhile on the Mac is left as it is.
  func answer(_ answer: CompanionAnswer) async {
    let failure = await give(
      answer.sessionID, requestID: answer.requestID,
      answers: [RemoteAnswer(choiceIDs: [answer.choice.rawValue])])
    if let failure {
      Self.logger.notice(
        "notification answer to \(answer.requestID, privacy: .public) not given: \(String(describing: failure), privacy: .public)"
      )
    }
  }

  /// Gives an answer as the window's request card does; what kept it from being given, if anything.
  private func give(
    _ id: String, requestID: String, answers: [RemoteAnswer]
  ) async -> RemoteFailure? {
    guard let appModel, let sessionID = Self.sessionID(id),
      let request = appModel.activity(for: sessionID)?.requests.first(where: {
        $0.id.key == requestID
      })
    else {
      return .requestGone
    }
    guard let answer = Self.answer(to: request.content, with: answers) else {
      return .answerNotGiven
    }
    return await appModel.answer(answer, to: request.id) ? nil : .answerNotGiven
  }

  /// The answer the phone's words give: a permission's choice, or one answer per question, as the
  /// Mac's own panel sends them. `nil` when it leaves a question unanswered — a notification's
  /// Allow on a question, a phone of protocol 1 on a request of several — which the agent would
  /// get half of.
  static func answer(to content: AgentRequestContent, with answers: [RemoteAnswer])
    -> AgentAnswer?
  {
    switch content {
    case .permission:
      switch answers.first?.choiceIDs.first {
      case "allowAlways": return .allowAlways
      case "deny": return .deny
      default: return .allowOnce
      }
    case .questions(let questions):
      guard !questions.isEmpty, answers.count == questions.count else { return nil }
      var given: [AgentQuestionAnswer] = []
      for (question, answer) in zip(questions, answers) {
        let indices = answer.choiceIDs.compactMap(Int.init).filter(
          question.options.indices.contains)
        let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The choices taken win over stray words; a question of several choices takes no words,
        // its dialog has no field for them.
        if question.allowsMultipleChoices, !indices.isEmpty {
          given.append(.options(Set(indices)))
        } else if let index = indices.first {
          given.append(.option(index))
        } else if !text.isEmpty, !question.allowsMultipleChoices {
          given.append(.text(text))
        } else {
          return nil
        }
      }
      return .answers(given)
    default:
      return nil
    }
  }

  private func search(_ query: String, token: Int, for peer: String) async {
    guard let appModel else { return }
    let index: SessionSearchIndex
    if let searchIndex {
      index = searchIndex
    } else {
      index = SessionSearchIndex()
      searchIndex = index
    }
    await index.update(sessions: appModel.sessions)
    let answer = await index.search(query)
    send(
      peer,
      .searchResults(
        token: token,
        answer.results.map {
          RemoteSearchResult(
            sessionID: $0.sessionID.rawValue.uuidString,
            reason: QuickOpenPresentation.reason($0.reason), isArchived: $0.isArchived)
        }))
  }

  private func offerNewSession(to peer: String) async {
    guard let appModel else { return }
    var agents: [RemoteAgent] = []
    for descriptor in await appModel.companionAgentDescriptors() {
      let models = await appModel.companionModels(of: descriptor.id.rawValue)
      agents.append(
        RemoteAgent(
          id: descriptor.id.rawValue, name: descriptor.displayName,
          models: models.map {
            RemoteModel(id: $0.id, name: $0.displayName, isDefault: $0.isDefault)
          }))
    }
    let palette = appModel.appearancePalette.offered
    let folders = appModel.companionRecentFolders
    let templates = appModel.companionTemplates.map { template in
      RemoteTemplate(
        id: template.id.rawValue.uuidString, name: template.name, body: template.body,
        folder: template.workingDirectoryPath.map { ($0 as NSString).expandingTildeInPath },
        appearance: template.appearance.map {
          RemoteAppearance(symbol: $0.symbolName, color: $0.colorHex)
        })
    }
    let folderAgents = await appModel.companionAgents(
      forFolders: folders + templates.compactMap(\.folder))
    let defaultAgent = await appModel.companionDefaultAgent()
    send(
      peer,
      .newSessionOffer(
        RemoteNewSessionOptions(
          folders: folders, agents: agents, symbols: palette.symbols,
          colors: palette.swatches.map(\.hex), templates: templates, folderAgents: folderAgents,
          defaultAgentID: defaultAgent)))
  }

  private func create(_ request: RemoteNewSession, for peer: String) async {
    guard let appModel else { return }
    do {
      let id = try await appModel.createCompanionSession(
        name: request.name, folder: request.folder, providerID: request.agentID,
        modelID: request.modelID, prompt: request.prompt, start: request.start,
        coordinates: request.coordinates,
        appearance: request.appearance.map {
          SessionAppearance(symbolName: $0.symbol, colorHex: $0.color)
        })
      // The list with the session first, without waiting for the observation's next turn: the
      // phone opens what it is told was created, and must find it there (#697).
      await hand(Self.macState(of: appModel)).value
      send(peer, .created(sessionID: id.rawValue.uuidString))
    } catch CompanionCreationError.noAgent {
      send(peer, .failure(.noAgent))
    } catch CompanionCreationError.folderMissing {
      send(peer, .failure(.folderMissing))
    } catch CompanionCreationError.rejected(let words) {
      send(peer, .failure(.other(words)))
    } catch {
      send(peer, .failure(.other(error.localizedDescription)))
    }
  }

  /// The phone's folder requests, done away from the main actor — a network volume that hangs
  /// does not freeze the window — one after the other: their answers come in the order asked.
  private func onDisk(
    for peer: String, _ work: @escaping @Sendable () -> [RemoteMessage]
  ) {
    let previous = folderWork
    folderWork = Task {
      await previous?.value
      for message in await Task.detached(operation: work).value {
        send(peer, await withFolderAgent(message))
      }
    }
  }

  /// A listing, with the agent a new session in its folder proposes (#634): read on the main
  /// actor, once the disk was read away from it. From the sessions, so even for a folder that
  /// could not be read.
  private func withFolderAgent(_ message: RemoteMessage) async -> RemoteMessage {
    guard case .folderListing(var listing) = message, let appModel else {
      return message
    }
    listing.agentID = await appModel.companionAgents(forFolders: [listing.path])[listing.path]
    return .folderListing(listing)
  }

  /// The subfolders of a folder of the Mac, hidden ones and packages left out, as the Finder
  /// shows them.
  nonisolated static func listing(of path: String?) -> RemoteFolderListing {
    let folder = URL(
      fileURLWithPath: path.map { ($0 as NSString).expandingTildeInPath }
        ?? FileManager.default.homeDirectoryForCurrentUser.path, isDirectory: true
    ).standardizedFileURL
    do {
      let entries = try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
      let names = entries.filter {
        let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
      }.map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      return RemoteFolderListing(path: folder.path, folders: names)
    } catch {
      return RemoteFolderListing(path: folder.path, folders: [], isUnreadable: true)
    }
  }

  /// Whether a name is one name of its folder, that the folder's listing would show: never a way
  /// out of it, nor a hidden folder.
  nonisolated static func isFolderName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 255
      && !name.unicodeScalars.contains {
        $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control
      }
  }

  /// Creates a subfolder of `parent`; what kept it from being created, if anything. Never in a
  /// hidden folder nor in `~/Library`, which the phone's browser does not show: where a folder
  /// starts a program or holds its settings — `~/Library/LaunchAgents`, `~/.config`.
  nonisolated static func createFolder(named name: String, in parent: String) -> RemoteFailure? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isFolderName(name) else { return .folderNameInvalid }
    let parent = CompanionWebMirror.canonical(
      URL(fileURLWithPath: (parent as NSString).expandingTildeInPath, isDirectory: true))
    guard !parent.pathComponents.contains(where: { $0.hasPrefix(".") }),
      !CompanionWebMirror.isInLibrary(parent.path)
    else { return .folderNotAllowed }
    let folder = parent.appendingPathComponent(name, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      return nil
    } catch CocoaError.fileWriteFileExists {
      return .folderExists
    } catch CocoaError.fileWriteNoPermission, CocoaError.fileWriteVolumeReadOnly {
      return .folderNotAllowed
    } catch CocoaError.fileNoSuchFile {
      return .folderMissing
    } catch {
      return .other(error.localizedDescription)
    }
  }

  /// The phone's files, written where the agent can read them: one folder per message, under the
  /// companion's own folder of the data folder.
  private func saved(_ files: [RemoteFile]) -> [URL] {
    guard !files.isEmpty else { return [] }
    let folder = newAttachmentFolder()
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      return []
    }
    return files.compactMap { file in
      // The name alone: never a path the phone could point elsewhere with.
      let url = folder.appendingPathComponent(RemoteTransfer.safeName(file.name))
      return (try? file.data.write(to: url)) == nil ? nil : url
    }
  }

  private func newAttachmentFolder() -> URL {
    attachmentsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
  }

  /// A project icon at the size the phone draws it, 96 pixels: the stored one can be 1024.
  nonisolated static func thumbnail(
    _ png: Data, side: Int = 96, type: String = "public.png"
  ) -> Data? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    else { return nil }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, type as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  private static func sessionID(_ text: String) -> SessionID? {
    UUID(uuidString: text).map(SessionID.init(rawValue:))
  }
}
