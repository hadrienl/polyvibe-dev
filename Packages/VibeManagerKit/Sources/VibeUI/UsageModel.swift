import AppKit
import Foundation
import Observation
import VibeApplication
import VibeDomain

public typealias SessionUsage = UsageOverview.Session

/// The usage figures the interface shows: the section of a session and the Usage window.
///
/// Transcripts are read only while one of them is on screen — the sessions shown, or all of them
/// for the window — every thirty seconds, and never on the main thread: a transcript can weigh
/// tens of megabytes on its first reading.
@MainActor
@Observable
public final class UsageModel {
  public var period: UsagePeriod = .last7Days {
    didSet { if period != oldValue { scheduleRecompute() } }
  }
  public var grouping: UsageGrouping = .session {
    didSet { if grouping != oldValue { scheduleRecompute() } }
  }
  public private(set) var report = UsageReport()
  /// Only one folder popover is presented. A closed popover watches no transcripts.
  var presentedFolder: SessionFolderKey? {
    didSet {
      guard presentedFolder != oldValue else { return }
      folderGeneration += 1
      folderUsage = nil
      folderMembership = nil
      folderSessions = []
      if presentedFolder != nil { ensureWatching() } else { stopIfUnwatched() }
    }
  }
  private(set) var folderUsage: UsageOverview.Folder?
  private(set) var folderMembership: ProjectUsageMembership?
  private var folderSessions: [WorkSession] = []
  private var folderGeneration = 0
  private var computationGeneration = 0
  private var refreshPending = false
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var pricingTask: Task<Void, Never>?
  private(set) var hasTrackingGaps = false
  /// The whole usage of each session, for its status bar.
  public private(set) var sessionUsage: [SessionID: SessionUsage] = [:]
  /// A coordinator's whole usage with every session under it, for the coordinators shown that
  /// have any (#606).
  public private(set) var familyUsage: [SessionID: SessionUsage] = [:]
  /// Each coordinator of `familyUsage` with its children's names and figures, named when the
  /// figures were computed: the popover that shows them reads no list of sessions.
  private(set) var families: [SessionID: SessionFamilyUsage] = [:]
  /// The context of the current conversation of each session, for its status bar (#407).
  public private(set) var contextWindows: [SessionID: ContextWindowUsage] = [:]
  public private(set) var isReading = false
  public private(set) var isTrackingEnabled = true
  /// When the first run was recorded: running time and runs start there, tokens do not.
  public private(set) var runsRecordedSince: Date?
  /// When the prices the costs are computed with were read (#574); `nil` without any.
  public private(set) var pricesFetchedAt: Date?
  public private(set) var trackingOffSince: Date?
  /// The providers whose CLI writes usage the application can read; `nil` until the registry
  /// has answered, when no agent is said not to report any.
  public var reportingProviderIDs: Set<String>?
  /// The quota of every account plugged in (#599).
  public let quotas: QuotaModel
  /// The currency costs are shown in (#599): the dollar the prices are in, or another converted
  /// at the European Central Bank's rate of the day.
  public var currencyCode: String {
    didSet {
      guard currencyCode != oldValue else { return }
      defaults?.set(currencyCode, forKey: Self.currencyKey)
      Task { await updateConversion(fetch: true) }
    }
  }
  /// The conversion in use: the dollar while no rate of the currency chosen is known.
  public private(set) var conversion = CostConversion.dollar
  /// What each account's last thirty days would have cost at public prices (#599).
  public private(set) var accountCosts: [String: UsageCost.Estimate] = [:]

  static let currencyKey = "costCurrency"
  @ObservationIgnored private let defaults: UserDefaults?

  private let service: UsageService
  private var sessions: () -> [WorkSession] = { [] }
  /// The name and declared window of the endpoint a conversation went through, if any.
  private var endpointWindow: (SessionAgentConfiguration) -> (name: String, window: Int?)? = {
    _ in nil
  }
  /// How many views show every session (the window), and how many show each one.
  private var everythingWatchers = 0
  private var sessionWatchers: [SessionID: Int] = [:]
  private var watchTask: Task<Void, Never>?
  private var recomputeTask: Task<Void, Never>?
  private var sleepObserver: SleepObserver?
  private let refreshInterval: Duration

  public init(
    service: UsageService, refreshInterval: Duration = .seconds(30),
    quotas: QuotaModel = QuotaModel(), defaults: UserDefaults? = nil
  ) {
    self.service = service
    self.refreshInterval = refreshInterval
    self.quotas = quotas
    self.defaults = defaults
    currencyCode =
      defaults?.string(forKey: Self.currencyKey).flatMap {
        CostCurrency.codes.contains($0) ? $0 : nil
      } ?? CostCurrency.defaultCode()
    sleepObserver = SleepObserver(recorder: service.recorder)
    quotas.isTrackingEnabled = { [weak self] in self?.isTrackingEnabled ?? false }
  }

  /// Where the sessions come from: the workspace's own list, archived ones included.
  public func connect(
    sessions: @escaping () -> [WorkSession],
    endpointWindow: @escaping (SessionAgentConfiguration) -> (name: String, window: Int?)? = {
      _ in nil
    }
  ) {
    self.sessions = sessions
    self.endpointWindow = endpointWindow
    // The accounts the sessions of the last day ran on: the ones the header's gauge follows.
    quotas.recentlyUsed = {
      Self.accounts(of: sessions(), since: Date().addingTimeInterval(-86_400))
    }
  }

  /// The agents the sessions changed since `date` ran on.
  static func accounts(of sessions: [WorkSession], since date: Date) -> Set<String> {
    var accounts = Set<String>()
    for session in sessions where session.updatedAt >= date {
      accounts.formUnion(session.conversations.map(\.providerID))
      if let agent = session.agent { accounts.insert(agent.providerID) }
    }
    return accounts
  }

  /// Settles what the previous run of the application left open, once the terminal host has
  /// said which agents are still running. A copy that only reads the data writes nothing.
  public func settleLaunch(running: Set<SessionID>, sessions: [WorkSession], readOnly: Bool)
    async
  {
    if readOnly {
      await service.recorder.seal()
    } else {
      // Sealed by an earlier launch attempt that found the host unavailable, and tried again.
      await service.recorder.unseal()
      var closedAt: [SessionID: Date] = [:]
      for session in sessions {
        if let date = session.closedAt { closedAt[session.id] = date }
      }
      await service.recorder.settleLaunch(running: running, closedAt: closedAt)
    }
    await loadTracking()
  }

  // MARK: - Watching

  /// Called when a view that shows usage appears — one session's, or every session's when
  /// `session` is `nil` — and balanced by `stopWatching` with the same argument.
  public func startWatching(_ session: SessionID? = nil) {
    if let session {
      sessionWatchers[session, default: 0] += 1
    } else {
      everythingWatchers += 1
    }
    ensureWatching()
  }

  private func ensureWatching() {
    if watchTask == nil {
      let interval = refreshInterval
      watchTask = Task { [weak self] in
        while !Task.isCancelled {
          await self?.refresh()
          try? await Task.sleep(for: interval)
        }
      }
    } else {
      // Something new is on screen: it is read now rather than at the next tick.
      Task { await refresh() }
    }
  }

  public func stopWatching(_ session: SessionID? = nil) {
    if let session {
      let count = (sessionWatchers[session] ?? 0) - 1
      sessionWatchers[session] = count > 0 ? count : nil
    } else {
      everythingWatchers = max(everythingWatchers - 1, 0)
    }
    stopIfUnwatched()
  }

  private func stopIfUnwatched() {
    guard everythingWatchers == 0, sessionWatchers.isEmpty, presentedFolder == nil else { return }
    watchTask?.cancel()
    watchTask = nil
  }

  /// The sessions whose transcripts are worth reading now: those shown, and every session under
  /// a coordinator shown (#606) — never one under a coordinator nobody looks at.
  private func watchedSessions(families: [SessionID: [UsageFamily.Member]]) -> [WorkSession] {
    let all = sessions()
    guard everythingWatchers == 0 else { return all }
    let under = Set(families.values.joined().map(\.id))
    return all.filter {
      sessionWatchers[$0.id] != nil || under.contains($0.id)
        || folderMembership?.ids.contains($0.id) == true
    }
  }

  /// The sessions under each coordinator shown.
  private func watchedFamilies() -> [SessionID: [UsageFamily.Member]] {
    UsageFamily.families(of: sessionWatchers.keys, among: sessions())
  }

  /// Reads the transcripts again, then the figures.
  public func refresh() async {
    if let refreshTask {
      refreshPending = true
      await refreshTask.value
      return
    }
    isReading = true
    // The local reader belongs to the coalesced requests, not to the watcher that happened
    // to start it. Closing that watcher cannot cancel a newer observer's pending reading.
    let task = Task { await readPendingUsage() }
    refreshTask = task
    await task.value
  }

  private func readPendingUsage() async {
    defer {
      isReading = false
      refreshTask = nil
    }
    repeat {
      refreshPending = false
      await resolveWatchedFolder()
      await service.refreshTokens(for: watchedSessions(families: watchedFamilies()))
      await refreshContexts(sessions().filter { sessionWatchers[$0.id] != nil })
      await recompute()
      await updateConversion(fetch: false)
    } while refreshPending
    updatePricingInBackground()
  }

  /// Network latency never holds the local reader or a caller awaiting fresh transcripts.
  /// Keep one request in flight; hold the service, but not the model or its session source,
  /// across network waits. Only a still-observed model needs to publish the new prices.
  private func updatePricingInBackground() {
    guard pricingTask == nil else { return }
    let service = service
    let code = currencyCode
    pricingTask = Task { [weak self] in
      let pricesChanged = await service.updatePricesIfDue()
      await service.updateRatesIfDue(currency: code)
      guard let self else { return }
      self.pricingTask = nil
      guard self.watchTask != nil else { return }
      if pricesChanged { await self.recompute() }
      await self.updateConversion(fetch: false)
    }
  }

  /// Session metadata can change while a folder is open. Do not retain its previous attribution.
  func folderSessionsChanged() {
    guard presentedFolder != nil else { return }
    folderGeneration += 1
    folderUsage = nil
    folderMembership = nil
    Task { await refresh() }
  }

  private func resolveWatchedFolder() async {
    guard let folder = presentedFolder else { return }
    let generation = folderGeneration
    let all = sessions()
    let paths = Set(all.compactMap(SessionFolderKey.primaryPath(of:))).union([folder.path])
    let resolution = await SessionFolderResolution.resolve(paths)
    guard !Task.isCancelled, generation == folderGeneration, sessions() == all else { return }
    let key = resolution.keys[folder.path] ?? folder
    folderMembership = ProjectUsageMembership.resolve(
      folder: key, sessions: all, resolution: resolution)
    folderSessions = all
  }

  /// Reads the context of a session again, if it is on screen: its agent just ended a turn.
  public func agentTurnEnded(_ id: SessionID) {
    guard sessionWatchers[id] != nil, let session = sessions().first(where: { $0.id == id })
    else { return }
    Task { await refreshContexts([session]) }
  }

  /// The context of a session read now, on screen or not: for a coordinator the application may
  /// compact (#690). `nil` while tracking is off.
  func currentContext(of session: WorkSession) async -> ContextWindowUsage? {
    await service.contextWindow(for: session)
  }

  private func refreshContexts(_ shown: [WorkSession]) async {
    for session in shown {
      var usage = await service.contextWindow(for: session)
      if let agent = session.agent, let endpoint = endpointWindow(agent) {
        usage = usage?.declared(
          by: endpoint.name, window: endpoint.window,
          harnessIsCodex: agent.harnessID == "codex")
      }
      contextWindows[session.id] = usage
    }
  }

  /// A change of period or grouping replaces the computation under way, so an earlier one that
  /// finishes last cannot put its figures back on screen.
  private func scheduleRecompute() {
    recomputeTask?.cancel()
    recomputeTask = Task { [weak self] in await self?.recompute() }
  }

  private func recompute() async {
    computationGeneration += 1
    let computation = computationGeneration
    await loadTracking()
    let folderGeneration = folderGeneration
    let all = sessions()
    let folder = presentedFolder
    let membership = folderMembership
    let folderReady = folder != nil && folderSessions == all && membership != nil
    let period = period
    let grouping = grouping
    let families = watchedFamilies()
    let members = Set(families.values.joined().map(\.id))
    var folders: [SessionFolderKey: Set<SessionID>] = [:]
    if folderReady, let folder, let membership { folders[folder] = membership.ids }
    let overview = await service.overview(
      period: period, grouping: grouping, sessions: Array(members.union(sessionWatchers.keys)),
      families: families.mapValues { $0.map(\.id) },
      folders: folders)
    guard !Task.isCancelled, computation == computationGeneration,
      folderGeneration == self.folderGeneration, sessions() == all,
      period == self.period, grouping == self.grouping
    else { return }
    if folderReady, let folder { folderUsage = overview.folders[folder] }
    report = overview.report
    sessionUsage = overview.sessions
    familyUsage = overview.families
    self.families = Self.families(
      families, totals: overview.families, figures: overview.sessions, sessions: sessions())
    runsRecordedSince = overview.runsRecordedSince
    pricesFetchedAt = overview.pricesFetchedAt
    accountCosts = await service.accountCosts()
  }

  /// The rate of the currency chosen, fetched again when a day old; costs are drawn again.
  func updateConversion(fetch: Bool) async {
    let code = currencyCode
    if fetch { await service.updateRatesIfDue(currency: code) }
    let rates = await service.exchangeRates()
    guard code == currencyCode else { return }
    let next = CostConversion.make(code: code, rates: rates)
    guard next != conversion else { return }
    conversion = next
    CostConversion.current = next
    // The figures carry no currency: computed again, they are drawn in the new one.
    await recompute()
  }

  private func loadTracking() async {
    let intervals = await service.trackingIntervals()
    hasTrackingGaps = intervals.contains { $0.to != nil }
    isTrackingEnabled = intervals.isTracking
    trackingOffSince = isTrackingEnabled ? nil : intervals.last?.to
  }

  // MARK: - Settings

  public func setTracking(_ enabled: Bool) async {
    await service.setTracking(enabled)
    await loadTracking()
    if !enabled { contextWindows = [:] }
    await quotas.trackingChanged(enabled)
    if enabled { await refresh() } else { await recompute() }
  }

  public func clear() async {
    computationGeneration += 1
    folderGeneration += 1
    folderUsage = nil
    await service.clear()
    await refresh()
  }

  /// A coordinator's figures with every session under it, and each one's own (#606): `nil`
  /// while it has no children, or nothing was read for them yet.
  func family(of id: SessionID) -> SessionFamilyUsage? {
    families[id]
  }

  /// Each family whose total was computed, its children named. A child no longer in the list
  /// keeps its place under the name it was last given — none here: its identifier.
  static func families(
    _ members: [SessionID: [UsageFamily.Member]], totals: [SessionID: SessionUsage],
    figures: [SessionID: SessionUsage], sessions: [WorkSession]
  ) -> [SessionID: SessionFamilyUsage] {
    guard !totals.isEmpty else { return [:] }
    let names = Dictionary(
      sessions.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    var families: [SessionID: SessionFamilyUsage] = [:]
    for (id, total) in totals {
      families[id] = SessionFamilyUsage(
        total: total,
        children: (members[id] ?? []).map { member in
          SessionFamilyUsage.Child(
            id: member.id, name: names[member.id] ?? member.id.description,
            depth: member.depth, figures: figures[member.id])
        })
    }
    return families
  }

  // MARK: - What a figure means

  /// Why a session shows no tokens, when it shows none. `nil` when it has some, or when nothing
  /// has been read for it yet.
  public func tokenUnavailability(for session: WorkSession) -> UsageUnavailability? {
    guard let usage = sessionUsage[session.id] else { return nil }
    if usage.total.hasReportedTokens { return nil }
    let providers = Set(
      session.conversations.map(\.providerID) + [session.agent?.providerID].compactMap { $0 })
    if let reporting = reportingProviderIDs, !providers.isEmpty,
      providers.isDisjoint(with: reporting)
    {
      return .notReportedByAgent
    }
    if !isTrackingEnabled { return .trackingOff }
    return .noTranscript
  }

  /// Why a session shows no context, when it shows none.
  public func contextUnavailability(for session: WorkSession) -> ContextWindowUnavailability? {
    if !isTrackingEnabled { return .trackingOff }
    if let agent = session.agent, let reporting = reportingProviderIDs,
      !reporting.contains(agent.providerID)
    {
      return .notReportedByAgent
    }
    return contextWindows[session.id] == nil ? .noResponseYet : nil
  }
}

/// Tells the recorder when the Mac sleeps and wakes: the time between is not running time.
private final class SleepObserver: @unchecked Sendable {
  private var tokens: [NSObjectProtocol] = []

  init(recorder: UsageRecorder) {
    let center = NSWorkspace.shared.notificationCenter
    tokens.append(
      center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) {
        _ in Task { await recorder.systemWillSleep() }
      })
    tokens.append(
      center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) {
        _ in Task { await recorder.systemDidWake() }
      })
  }

  deinit {
    for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
  }
}
