import CompanionCore
import Foundation
import IrohLib
import Observation
import Security
import UIKit

/// The phone's end of the direct channel (#399, #400): the Mac's sessions, the conversation shown,
/// and what the user does to them, over iroh while the application is in the foreground.
///
/// The phone's endpoint keeps one key, in the Keychain: its identifier is what the user's private
/// database lists as paired (`CompanionDevice`), and the Mac admits that identifier alone.
@Observable
@MainActor
final class RemoteChannel {
  enum Phase: Equatable {
    case idle
    /// The Mac has not published an endpoint: Polyvibe closed, or the Mac asleep.
    case noMac
    case connecting
    case connected
    case failed(String)
  }

  private(set) var phase = Phase.idle
  private(set) var macName: String?
  /// The protocol the Mac said it speaks, at its welcome.
  private(set) var macProtocolVersion: Int?
  private(set) var sessions: [RemoteSession] = []
  /// Which Mac `sessions` is the whole list of (#709): the list kept across a reconnection may
  /// still be another Mac's.
  private(set) var listOwner = RemoteListOwner()
  private(set) var conversation: RemoteConversation?
  private(set) var searchResults: [RemoteSearchResult] = []
  /// What a new session can be, once the Mac said.
  private(set) var newSessionOptions: RemoteNewSessionOptions?
  /// The folders listed for the browser, by path.
  private(set) var folderListings: [String: RemoteFolderListing] = [:]
  /// The home folder's path, once listed.
  private(set) var homePath: String?
  /// The web view shown, and the latest picture of its page.
  private(set) var webState: RemoteWebState?
  /// Every account's quota (#630), while the list or the Quotas sheet watches them and the
  /// channel is up: `nil` otherwise, and the dial is grey.
  private(set) var quotas: RemoteQuotas?
  private(set) var sessionUsage: RemoteSessionUsage?
  /// Whether the Mac last connected tells its quotas: kept across a reconnection, for the button
  /// not to come and go with the channel.
  private(set) var macTellsQuotas = false
  @ObservationIgnored private var quotaWatch: RemoteQuotaWatch?
  /// Bumped to reload the phone's web view along with the Mac's.
  var reloadWeb = 0
  /// The requests of the phone's web view the Mac is making, by identifier.
  @ObservationIgnored private var fetches: [Int: CheckedContinuation<RemoteHTTPResponse, Never>] =
    [:]
  @ObservationIgnored private var nextFetch = 0
  private var webSessionID: String?
  /// The project icons of folders, by path: `.some(nil)` for a folder without one.
  private(set) var folderIcons: [String: UIImage?] = [:]
  /// The pictures of the images joined to messages, by their path on the Mac.
  private(set) var attachmentImages: [String: UIImage] = [:]
  @ObservationIgnored private var askedAttachments: Set<String> = []
  /// The project icons the sessions wear, by content: asked once, kept in the caches.
  private(set) var icons: [String: UIImage] = [:]
  @ObservationIgnored private var askedIcons: Set<String> = []
  /// The session just created from the phone, for the list to show it.
  var createdSessionID: String?
  /// The request that session was made of, set before `createdSessionID`: a form brought back
  /// for another request is the user's, and stays (#697).
  private(set) var createdRequest: RemoteNewSession?
  /// What is being created, from the form's closing to the Mac's answer (#470).
  var pendingCreation: RemoteNewSession? { creation.pending }
  /// A creation that failed, for its form to come back.
  var returnedCreation: ReturnedCreation?
  private var creation = RemoteCreation()
  @ObservationIgnored private var creationTimeout: Task<Void, Never>?
  /// The session a tapped notification is about (#401): the list opens it.
  var notifiedSessionID: String?
  /// The parents of the new folders asked for, until their listing comes back.
  @ObservationIgnored private var folderCreations: [String] = []
  /// Why the folder asked for wasn't created, for the alert of the sheet that asked.
  var folderFailure: RemoteFailure?
  /// The last thing the Mac could not do, for an alert.
  var failure: RemoteFailure?
  /// This phone's endpoint, once bound: what pairing writes.
  private(set) var endpointID: String?
  private(set) var path = CompanionPathKind.unknown

  var conversationDrafts: [String: RemoteConversationDraft] = [:]

  /// How much of a message's files the Mac has received, by session, while they are sent ahead of
  /// it (#698): from 0 to 1.
  private(set) var uploadProgress: [String: Double] = [:]
  @ObservationIgnored private var uploads: [String: Upload] = [:]
  /// The messages with files being sent, from their first chunk to the Mac's answer: the screen
  /// stays awake, and the application finishes them in the background before letting go.
  @ObservationIgnored private var activeSends = 0
  @ObservationIgnored private var closesWhenIdle = false
  @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
  /// The messages naming transfers, until the Mac says whether they went.
  @ObservationIgnored private var transferredSubmissions:
    [String: CheckedContinuation<SendOutcome, Never>] = [:]

  /// A message's files on their way, and the loop sending them, woken by the Mac's answers.
  private final class Upload {
    var run: RemoteUploadRun
    var wake: CheckedContinuation<Void, Never>?

    init(_ run: RemoteUploadRun) { self.run = run }

    func resume() {
      let wake = wake
      self.wake = nil
      wake?.resume()
    }
  }

  /// What became of a message with files.
  struct SendOutcome {
    var sent: Bool
    var quoted = false
    /// Why the Mac did not send it, when it said; `nil` and not sent: no answer came.
    var failure: RemoteFailure?
  }

  /// What a message carries of its files, once they are ready to go.
  private enum PreparedFiles {
    /// Whole on a Mac of protocol 7, named by their transfers.
    case transferred([String])
    /// Inline, for an older Mac.
    case inline([RemoteFile])
  }

  private var replyPreparations: [String: CheckedContinuation<RemoteReply?, Never>] = [:]
  private var replySubmissions: [String: CheckedContinuation<(sent: Bool, quoted: Bool), Never>] =
    [:]

  private var endpoint: Endpoint?
  private var macAddress: (id: String, relay: String?)?
  private var connection: Connection?
  private var sending: RemoteFrameQueue?
  private var tasks: [Task<Void, Never>] = []
  private var attempt = 0
  private var conversationFollow = RemoteConversationFollow()
  private var shownSessionID: String? { conversationFollow.sessionID }
  /// The earlier pages of the conversation shown asked for (#936): read at each scroll near the
  /// top, drawn by nothing.
  @ObservationIgnored private var paging = RemoteConversationPaging()
  private var searchToken = 0
  private let deviceName: String
  /// Called with the endpoint's identifier as soon as it is bound, for the pairing record.
  var onEndpoint: ((String) async -> Void)?

  init(deviceName: String) {
    self.deviceName = deviceName
    // No draft outlives the application: what it joined is left over.
    OutgoingFiles.clearAll()
  }

  // MARK: - Connection

  func open(to mac: CompanionMac?) {
    close()
    listOwner.opened(mac?.installationID)
    guard let mac, let endpointID = mac.irohEndpointID else {
      phase = .noMac
      return
    }
    let attempt = self.attempt
    phase = .connecting
    tasks.append(
      Task { await connect(endpointID: endpointID, relay: mac.irohRelayURL, attempt: attempt) })
  }

  func close() {
    let preparations = replyPreparations
    replyPreparations = [:]
    preparations.values.forEach { $0.resume(returning: nil) }
    let submissions = replySubmissions
    replySubmissions = [:]
    submissions.values.forEach { $0.resume(returning: (false, false)) }
    for (id, continuation) in fetches {
      continuation.resume(
        returning: RemoteHTTPResponse(
          id: id, status: 0, headers: [:], body: Data(),
          failure: String(localized: "Connection lost")))
    }
    fetches = [:]
    // What the Mac received of them goes with the connection: sent again whole on the next one.
    for upload in uploads.values {
      upload.run.connectionLost()
      upload.resume()
    }
    let transferred = transferredSubmissions
    transferredSubmissions = [:]
    transferred.values.forEach { $0.resume(returning: SendOutcome(sent: false)) }
    creation.connectionLost()
    attempt += 1
    tasks.forEach { $0.cancel() }
    tasks = []
    let (endpoint, connection) = (endpoint, connection)
    self.endpoint = nil
    self.connection = nil
    sending?.finish()
    sending = nil
    Task.detached {
      try? connection?.close(errorCode: 0, reason: Data("background".utf8))
      try? await endpoint?.close()
    }
    if phase == .connecting || phase == .connected { phase = .idle }
    path = .unknown
    // No longer said by the Mac: told again once connected.
    quotas = nil
    sessionUsage = nil
    // The next Mac says its own in its welcome.
    macProtocolVersion = nil
  }

  /// The Mac this channel last spoke to left the list (#521). `close` keeps what it said, for the
  /// list to stay as it was across a reconnection; here no reconnection may ever replace it.
  func forgetMac() {
    OutgoingFiles.discard(conversationDrafts.values.flatMap(\.files))
    macName = nil
    sessions = []
    listOwner.forgotten()
    conversation = nil
    conversationFollow = RemoteConversationFollow()
    paging = RemoteConversationPaging()
    macTellsQuotas = false
    conversationDrafts = [:]
  }

  private func connect(endpointID: String, relay: String?, attempt: Int) async {
    do {
      let endpoint = try await Endpoint.bind(
        options: CompanionIroh.options(secretKey: try Self.secretKey()))
      guard self.attempt == attempt else {
        try? await endpoint.close()
        return
      }
      self.endpoint = endpoint
      let own = endpoint.id().description
      self.endpointID = own
      await onEndpoint?(own)
      macAddress = (endpointID, relay)
      let address = EndpointAddr(
        id: try EndpointId.fromString(s: endpointID), relayUrl: relay, addresses: [])
      let connection = try await endpoint.connect(addr: address, alpn: CompanionIroh.remoteALPN)
      guard self.attempt == attempt else { return }
      self.connection = connection
      let stream = try await connection.openBi()
      guard self.attempt == attempt else { return }
      let send = stream.send()
      sending = RemoteFrameQueue(
        write: { try await send.writeAll(buf: $0) },
        failed: { [weak self] error in
          await self?.fail(CompanionIroh.describe(error), attempt: attempt)
        })
      phase = .connected
      path = CompanionIroh.pathKind(connection.paths())
      CompanionIroh.logger.notice(
        "remote: connected, \(CompanionIroh.describe(connection.paths()), privacy: .public)")
      folderCreations = []
      write(.hello(protocolVersion: CompanionRemote.protocolVersion, deviceName: deviceName))
      if let shownSessionID { write(.show(sessionID: shownSessionID)) }
      // Shown again from its last page: the earlier pages read are asked again with it (#936).
      if let resume = paging.resumed() { write(resume) }
      if let webSessionID { write(.showWeb(sessionID: webSessionID)) }
      // A Mac older than protocol 4 skips it without a word.
      if let quotaWatch { write(.watchQuotas(quotaWatch)) }
      // Icons asked while the channel was down are asked again.
      for id in askedIcons where icons[id] == nil { write(.icon(id: id)) }
      for path in askedAttachments where attachmentImages[path] == nil {
        write(.attachmentImage(path: path))
      }
      tasks.append(
        Task.detached { [weak self] in await self?.receive(on: stream, attempt: attempt) })
      tasks.append(
        Task { [weak self] in
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.attempt == attempt else { return }
            self.path = CompanionIroh.pathKind(connection.paths())
          }
        })
    } catch {
      fail(CompanionIroh.describe(error), attempt: attempt)
    }
  }

  private nonisolated func receive(on stream: BiStream, attempt: Int) async {
    let receiving = stream.recv()
    var decoder = RemoteFrame.Decoder()
    do {
      while !Task.isCancelled {
        let header = try await receiving.readExact(size: 4)
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length <= RemoteFrame.maximumLength else { throw RemoteFrame.Failure.tooLong(length) }
        let body = length == 0 ? Data() : try await receiving.readExact(size: UInt32(length))
        let messages = try decoder.append(header + body)
        await MainActor.run {
          for message in messages { self.apply(message, attempt: attempt) }
        }
      }
    } catch {
      await fail(CompanionIroh.describe(error), attempt: attempt)
    }
  }

  private func apply(_ message: RemoteMessage, attempt: Int) {
    guard self.attempt == attempt else { return }
    switch message {
    case .welcome(let version, let macName):
      self.macName = macName
      macProtocolVersion = version
      macTellsQuotas = CompanionRemote.takesQuotas(version)
    case .sessions(let sessions):
      self.sessions = sessions
      listOwner.listed()
      if let answer = creation.listed(sessions, noAnswer: Self.noAnswer) { settle(answer) }
    case .conversation(let conversation):
      guard conversation.sessionID == shownSessionID else { return }
      self.conversation = conversation
    case .replyPrepared(_, let requestID, let reply):
      replyPreparations.removeValue(forKey: requestID)?.resume(returning: reply)
    case .replySent(_, let requestID, let sent, let quoted):
      replySubmissions.removeValue(forKey: requestID)?.resume(returning: (sent, quoted))
    case .searchResults(let token, let results):
      guard token == searchToken else { return }
      searchResults = results
    case .newSessionOffer(let options):
      newSessionOptions = options
    case .webState(let state):
      guard state.sessionID == webSessionID else { return }
      webState = state
    case .sessionUsage(let usage):
      guard usage.sessionID == shownSessionID else { return }
      sessionUsage = usage
    case .quotas(let quotas):
      guard quotaWatch != nil else { return }
      self.quotas = quotas
    case .httpResponse(let response):
      fetches.removeValue(forKey: response.id)?.resume(returning: response)
    case .folderIconData(let path, let png):
      folderIcons[path] = png.flatMap(UIImage.init(data:)).map(Optional.some) ?? .some(nil)
    case .attachmentData(let path, let jpeg):
      attachmentImages[path] = UIImage(data: jpeg)
    case .iconData(let id, let png):
      guard let image = UIImage(data: png) else { return }
      icons[id] = image
      try? FileManager.default.createDirectory(
        at: Self.iconFolder, withIntermediateDirectories: true)
      try? png.write(to: Self.iconFolder.appendingPathComponent("\(id).png"))
    case .folderListing(let listing):
      folderListings[listing.path] = listing
      if let reply = folderCreations.firstIndex(of: listing.path) {
        // The answer to a new folder, not the home folder being waited for.
        folderCreations.remove(at: reply)
      } else if pendingHome {
        pendingHome = false
        homePath = listing.path
      }
    case .folderNotCreated(let reason):
      folderFailure = reason
    case .created(let id):
      if let answer = creation.created(id) { settle(answer) }
    case .failure(let reason):
      if let answer = creation.failed(reason) { settle(answer) } else { failure = reason }
    case .transferReceived(let transferID, let chunks):
      for (sessionID, upload) in uploads where upload.run.received(transferID, chunks: chunks) {
        uploadProgress[sessionID] = upload.run.fractionReceived
        upload.resume()
      }
    case .transferRefused(let transferID, let reason):
      for upload in uploads.values where upload.run.refused(transferID, reason) {
        upload.resume()
      }
    case .transferredSent(_, let requestID, let sent, let quoted, let failure):
      transferredSubmissions.removeValue(forKey: requestID)?.resume(
        returning: SendOutcome(sent: sent, quoted: quoted, failure: failure))
    case .hello, .show, .send, .sendFiles, .prepareReply, .sendReply, .answer, .answers, .setStatus,
      .search,
      .newSessionOptions, .createSession, .listFolder, .createFolder, .icon, .interrupt, .showWeb,
      .web, .attachmentImage, .restart, .httpRequest, .folderIcon, .close, .watchQuotas,
      .fileChunk, .cancelTransfer, .sendTransferred, .sendReplyTransferred, .showEntries:
      break
    }
  }

  private func fail(_ reason: String, attempt: Int) {
    guard self.attempt == attempt else { return }
    CompanionIroh.logger.error("remote: failed: \(reason, privacy: .public)")
    close()
    phase = .failed(reason)
  }

  private func write(_ message: RemoteMessage) {
    guard let sending else { return }
    sending.enqueue(RemoteFrame.encode(message))
  }

  /// A connection of the simulators' mirror, beside the sessions' channel.
  func mirrorConnection() async throws -> Connection {
    guard let endpoint, let macAddress else { throw CancellationError() }
    let address = EndpointAddr(
      id: try EndpointId.fromString(s: macAddress.id), relayUrl: macAddress.relay, addresses: [])
    return try await endpoint.connect(addr: address, alpn: CompanionIroh.mirrorALPN)
  }

  // MARK: - What the user does

  func show(_ sessionID: String?) {
    if shownSessionID != sessionID { sessionUsage = nil }
    if conversation?.sessionID != sessionID { conversation = nil }
    paging.show(sessionID)
    write(conversationFollow.show(sessionID))
  }

  /// Asks the Mac for the page before the first entry of the conversation shown (#936), once: not
  /// again while it is on its way, nor of a Mac that sends no earlier pages.
  func showEarlier(_ sessionID: String) {
    guard sessionID == shownSessionID,
      let request = paging.earlier(than: conversation, macProtocolVersion: macProtocolVersion)
    else { return }
    write(request)
  }

  /// Stop the requested watch even if its first conversation frame has not arrived yet.
  func hide(_ sessionID: String) {
    guard let stop = conversationFollow.hide(sessionID) else { return }
    conversation = nil
    paging.show(nil)
    sessionUsage = nil
    write(stop)
  }

  func send(_ text: String, to sessionID: String) {
    write(.send(sessionID: sessionID, text: text))
  }

  /// A message with files, or a reply (#698): the files sent ahead, in chunks, to a Mac of protocol
  /// 7, then the message naming them; inline to an older Mac, which takes 12 MB at most. `nil`
  /// when the files never went — `failure` says why — or the user cancelled them.
  func send(
    _ text: String, files: [RemoteOutgoingFile], reply: RemoteReply?, to sessionID: String
  ) async -> SendOutcome? {
    activeSends += 1
    sendsChanged()
    defer {
      activeSends -= 1
      sendsChanged()
    }
    guard let prepared = await prepare(files, for: sessionID) else { return nil }
    switch prepared {
    case .transferred(let transferIDs):
      return await sendTransferred(text, transferIDs: transferIDs, reply: reply, to: sessionID)
    case .inline(let files):
      if let reply {
        let result = await sendReply(text, files: files, reply: reply, to: sessionID)
        return SendOutcome(sent: result.sent, quoted: result.quoted)
      }
      // An older Mac says nothing of a message that went.
      write(.sendFiles(sessionID: sessionID, text: text, files: files))
      return SendOutcome(sent: true)
    }
  }

  private func prepare(_ files: [RemoteOutgoingFile], for sessionID: String) async
    -> PreparedFiles?
  {
    guard phase == .connected else {
      failure = .other(String(localized: "Not connected to the Mac"))
      return nil
    }
    if !files.isEmpty, CompanionRemote.takesFileTransfers(macProtocolVersion) {
      return await upload(files, for: sessionID).map { .transferred($0) }
    }
    guard RemoteOutgoingFile.fits(0, joining: files, forMac: macProtocolVersion) else {
      failure = .other(
        String(
          localized:
            "The Polyvibe on this Mac takes 12 MB of files per message at most. Update it to send up to 500 MB."
        ))
      return nil
    }
    do {
      return .inline(try await Task.detached { try files.map { try $0.inline() } }.value)
    } catch {
      failure = .other(String(localized: "A file couldn’t be read. Attach it again."))
      return nil
    }
  }

  /// Stops sending a message's files: the Mac deletes what it received of them.
  func cancelUpload(for sessionID: String) {
    guard let upload = uploads[sessionID] else { return }
    upload.run.cancel()
    upload.resume()
  }

  /// Sends the files' chunks, `RemoteTransfer.window` at a time, each acknowledgement letting the
  /// next go; their transfers once the Mac holds every file whole.
  private func upload(_ files: [RemoteOutgoingFile], for sessionID: String) async -> [String]? {
    let upload = Upload(RemoteUploadRun(files: files))
    cancelUpload(for: sessionID)
    uploads[sessionID] = upload
    uploadProgress[sessionID] = 0
    let attempt = self.attempt
    // Past a minute without an acknowledgement, the Mac is no longer receiving.
    let watch = Task { [weak upload] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(5))
        guard let upload else { return }
        if upload.run.checkStall() { upload.resume() }
      }
    }
    defer {
      watch.cancel()
      if uploads[sessionID] === upload {
        uploads[sessionID] = nil
        uploadProgress[sessionID] = nil
      }
    }
    while upload.run.outcome == nil {
      if let piece = upload.run.next() {
        // Read and encoded away from the main actor.
        let frame = await Task.detached { () -> Data? in
          (try? piece.load()).map { RemoteFrame.encode(.fileChunk($0)) }
        }.value
        guard self.attempt == attempt, upload.run.outcome == nil else { continue }
        guard let frame else {
          upload.run.unreadable(piece.file.name)
          break
        }
        sending?.enqueue(frame)
        continue
      }
      await withCheckedContinuation { upload.wake = $0 }
    }
    if case .sent(let transferIDs) = upload.run.outcome { return transferIDs }
    if self.attempt == attempt {
      for id in upload.run.transfersToCancel { write(.cancelTransfer(transferID: id)) }
    }
    if case .failed(let reason) = upload.run.outcome { failure = Self.failure(reason) }
    return nil
  }

  /// What the user is told of files that did not reach the Mac.
  private static func failure(_ reason: RemoteUploadRun.Failure) -> RemoteFailure {
    switch reason {
    case .refused(let failure): failure
    case .connectionLost:
      .other(String(localized: "The files weren’t sent: the connection to the Mac was lost."))
    case .stalled: .other(String(localized: "The Mac stopped receiving the files. Try again."))
    case .unreadable(let name):
      .other(String(localized: "“\(name)” couldn’t be read. Attach it again."))
    }
  }

  /// The message naming its files, and the Mac's answer: until it comes, the files stay.
  private func sendTransferred(
    _ text: String, transferIDs: [String], reply: RemoteReply?, to sessionID: String
  ) async -> SendOutcome {
    guard phase == .connected else { return SendOutcome(sent: false) }
    let requestID = UUID().uuidString
    return await withCheckedContinuation { continuation in
      transferredSubmissions[requestID] = continuation
      if let reply {
        write(
          .sendReplyTransferred(
            sessionID: sessionID, requestID: requestID, text: text, transferIDs: transferIDs,
            reply: reply))
      } else {
        write(
          .sendTransferred(
            sessionID: sessionID, requestID: requestID, text: text, transferIDs: transferIDs))
      }
      // Past the Mac's own waits for the session's input: unconfirmed, the files stay.
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(60))
        self?.transferredSubmissions.removeValue(forKey: requestID)?.resume(
          returning: SendOutcome(sent: false))
      }
    }
  }

  /// The application goes to the background: the channel closes now, or once the messages with
  /// files on their way are sent — for as long as iOS gives it.
  func closeInBackground() {
    guard activeSends > 0 else {
      close()
      return
    }
    closesWhenIdle = true
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Sending files") {
      [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.closesWhenIdle = false
        self.close()
        self.endBackgroundTask()
      }
    }
  }

  /// Back in the foreground: the channel stays.
  func returnedToForeground() {
    closesWhenIdle = false
    endBackgroundTask()
  }

  private func sendsChanged() {
    UIApplication.shared.isIdleTimerDisabled = activeSends > 0
    guard activeSends == 0, closesWhenIdle else { return }
    closesWhenIdle = false
    close()
    endBackgroundTask()
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  func prepareReply(to entry: RemoteEntry, excerpt: String, in sessionID: String) async
    -> RemoteReply?
  {
    guard phase == .connected, CompanionRemote.takesReplies(macProtocolVersion) else { return nil }
    let requestID = UUID().uuidString
    return await withCheckedContinuation { continuation in
      replyPreparations[requestID] = continuation
      write(
        .prepareReply(
          sessionID: sessionID, requestID: requestID, sourceID: entry.id, excerpt: excerpt))
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(15))
        self?.replyPreparations.removeValue(forKey: requestID)?.resume(returning: nil)
      }
    }
  }

  func sendReply(
    _ text: String, files: [RemoteFile], reply: RemoteReply, to sessionID: String
  ) async -> (sent: Bool, quoted: Bool) {
    guard phase == .connected, CompanionRemote.takesReplies(macProtocolVersion) else {
      return (false, false)
    }
    let requestID = UUID().uuidString
    return await withCheckedContinuation { continuation in
      replySubmissions[requestID] = continuation
      write(
        .sendReply(
          sessionID: sessionID, requestID: requestID, text: text, files: files, reply: reply))
      // Past the Mac's own waits for the session's input, its prompt and a relayed answer: a
      // reply said unconfirmed while still on its way would be sent twice.
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(60))
        self?.replySubmissions.removeValue(forKey: requestID)?.resume(returning: (false, false))
      }
    }
  }

  func answer(_ request: RemoteRequest, in sessionID: String, choiceIDs: [String], text: String?) {
    write(.answer(sessionID: sessionID, requestID: request.id, choiceIDs: choiceIDs, text: text))
  }

  /// One answer per question (#428); to a Mac of protocol 1, which shows a single question, the
  /// first only.
  func answer(_ request: RemoteRequest, in sessionID: String, answers: [RemoteAnswer]) {
    if CompanionRemote.takesAnswers(macProtocolVersion) {
      write(.answers(sessionID: sessionID, requestID: request.id, answers: answers))
    } else if let first = answers.first {
      answer(request, in: sessionID, choiceIDs: first.choiceIDs, text: first.text)
    }
  }

  func setStatus(_ status: RemoteTaskStatus, of sessionID: String) {
    // Moved at once on the phone; the Mac's list follows.
    if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
      sessions[index].status = status
    }
    write(.setStatus(sessionID: sessionID, status: status))
  }

  func search(_ query: String) {
    searchToken += 1
    write(.search(query: query, token: searchToken))
  }

  func askNewSessionOptions() {
    write(.newSessionOptions)
  }

  private var pendingHome = false

  /// A project icon: from memory, the caches, or asked of the Mac once.
  func icon(_ id: String) -> UIImage? {
    if let image = icons[id] { return image }
    guard !askedIcons.contains(id) else { return nil }
    askedIcons.insert(id)
    let file = Self.iconFolder.appendingPathComponent("\(id).png")
    if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
      // Set after the view that asked has drawn: never during its body.
      Task { @MainActor in self.icons[id] = image }
      return nil
    }
    Task { @MainActor in self.write(.icon(id: id)) }
    return nil
  }

  private static var iconFolder: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ProjectIcons", isDirectory: true)
  }

  /// Shows a session's web view, mirrored; `nil` when the phone leaves it.
  func showWeb(_ sessionID: String?) {
    webSessionID = sessionID
    if webState?.sessionID != sessionID { webState = nil }
    write(.showWeb(sessionID: sessionID))
  }

  /// What shows the quotas now (#630): the list's dial, the Quotas sheet, or nothing.
  func watchQuotas(_ watch: RemoteQuotaWatch?) {
    guard watch != quotaWatch else { return }
    // The last figures stay while nothing watches: back on the list, the dial keeps them until
    // the Mac's answer, rather than going grey.
    quotaWatch = watch
    write(.watchQuotas(watch))
  }

  func web(_ action: RemoteWebAction, in sessionID: String) {
    write(.web(sessionID: sessionID, action))
  }

  /// A request of the web view for a page of the Mac's own, made by the Mac.
  func fetch(url: URL, method: String, headers: [String: String], body: Data?) async
    -> RemoteHTTPResponse
  {
    nextFetch += 1
    let id = nextFetch
    guard sending != nil else {
      return RemoteHTTPResponse(
        id: id, status: 0, headers: [:], body: Data(),
        failure: String(localized: "Not connected to the Mac"))
    }
    return await withCheckedContinuation { continuation in
      fetches[id] = continuation
      write(
        .httpRequest(
          RemoteHTTPRequest(
            id: id, url: url.absoluteString, method: method, headers: headers, body: body)))
    }
  }

  /// The picture of an image joined to a message: asked of the Mac once.
  func attachmentImage(_ path: String) -> UIImage? {
    if let image = attachmentImages[path] { return image }
    if askedAttachments.insert(path).inserted {
      Task { @MainActor in self.write(.attachmentImage(path: path)) }
    }
    return nil
  }

  /// Asks for a folder's project icon, once.
  func askFolderIcon(_ path: String) {
    guard folderIcons[path] == nil else { return }
    write(.folderIcon(path: path))
  }

  func close(_ sessionID: String) {
    write(.close(sessionID: sessionID))
  }

  func restart(_ sessionID: String) {
    write(.restart(sessionID: sessionID))
  }

  /// Stops what the agent does.
  func interrupt(_ sessionID: String) {
    write(.interrupt(sessionID: sessionID))
  }

  /// Asks for a folder's subfolders; `nil` for the home folder.
  func list(_ path: String?) {
    if path == nil { pendingHome = true }
    write(.listFolder(path: path))
  }

  /// Whether a folder can be asked for now: the channel is up, to a Mac that reads the request.
  var canCreateFolders: Bool {
    guard case .connected = phase else { return false }
    return CompanionRemote.takesFolderCreation(macProtocolVersion)
  }

  func createFolder(named name: String, in parent: String) {
    guard sending != nil else {
      folderFailure = .other(String(localized: "Not connected to the Mac"))
      return
    }
    folderCreations.append(parent)
    write(.createFolder(parent: parent, name: name))
  }

  func create(_ session: RemoteNewSession) {
    if creation.submit(session, listed: sessions) { write(.createSession(session)) }
    awaitCreation()
  }

  /// A creation that came back: what to show now, on the waiting screen; kept otherwise, for
  /// `takeKeptCreation`.
  func show(_ returned: ReturnedCreation, isWaiting: Bool) -> ReturnedCreation? {
    creation.returned(returned, isWaiting: isWaiting)
  }

  /// What New Session opens with: a creation that came back while the user was elsewhere, once.
  func takeKeptCreation() -> ReturnedCreation? {
    creation.takeKept()
  }

  /// No answer in this time, and the form comes back: the Mac may be asleep, or out of reach. One
  /// asked before the channel closed may have been made, until the Mac's first list on the next
  /// connection says: the form says to look at the list rather than to try again.
  private func awaitCreation() {
    creationTimeout?.cancel()
    creationTimeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(30))
      guard !Task.isCancelled, let self else { return }
      let mayExist = self.creation.isUnanswered
      guard let expired = self.creation.expire() else { return }
      let error: String
      if mayExist {
        error = String(
          localized:
            "The connection to the Mac was lost before it answered. The session may already exist: check the list before trying again."
        )
      } else if expired.wasWritten {
        error = Self.noAnswer
      } else {
        // Held behind a request the Mac has not answered yet, it never went out (#697): the Mac
        // is not silent, and trying again holds it again.
        error = String(
          localized:
            "The Mac is still creating your previous session. Check the list before trying again.",
          comment:
            "New session form: the request was not sent, because the Mac has not answered the previous one yet."
        )
      }
      self.returnedCreation = ReturnedCreation(request: expired.request, error: error)
    }
  }

  /// Why a creation came back when nothing says the Mac received it.
  private static var noAnswer: String {
    String(localized: "The Mac didn’t answer. Check that it’s awake, then try again.")
  }

  private func settle(_ answer: RemoteCreation.Answer) {
    if creation.pending == nil { creationTimeout?.cancel() }
    switch answer {
    case .created(let id, let request):
      createdRequest = request
      createdSessionID = id
    case .failed(let request, let reason):
      returnedCreation = ReturnedCreation(request: request, error: reason.text)
    case .send(let request):
      write(.createSession(request))
      awaitCreation()
    case .ignored:
      break
    }
  }

  // MARK: - Key

  private static let keyService = "eu.hadrien.VibeManager.Companion.iroh"

  /// The endpoint's key, made once and kept in the Keychain, on this device only.
  private static func secretKey() throws -> Data {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keyService,
      kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data, data.count == 32
    {
      return data
    }
    let key = SecretKey.generate().toBytes()
    let add: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keyService,
      // No user presence asked: the channel opens by itself at each return to the foreground, and
      // the key never leaves this device. As the Mac keeps its endpoints' secrets.
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      kSecValueData as String: key,
    ]
    SecItemDelete(
      [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keyService]
        as CFDictionary)
    SecItemAdd(add as CFDictionary, nil)
    return key
  }
}
