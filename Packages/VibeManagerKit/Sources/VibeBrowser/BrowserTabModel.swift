import Foundation
import Observation
import VibeApplication
import VibeDomain

#if canImport(AppKit)
  import AppKit
#endif

/// Why a page is not showing.
public enum BrowserLoadFailure: Hashable, Sendable {
  /// Nothing listens yet on a port of this Mac: the development server is probably starting.
  case serverNotStarted(origin: String)
  /// The Mac is not connected.
  case offline(host: String)
  /// The host could not be reached or found.
  case unreachable(host: String, reason: String)
  /// The certificate is not trusted.
  case insecure(host: String, isLocal: Bool)
  /// Anything else, as WebKit said it.
  case other(reason: String)

  /// What the agent is told.
  public var agentDescription: String {
    switch self {
    case .serverNotStarted(let origin):
      return "Nothing is listening on \(origin) yet (connection refused): start the server, then "
        + "call tab_reload."
    case .offline(let host):
      return "\(host) cannot be reached: the \(BrowserToolCatalog.computer) is offline."
    case .unreachable(let host, let reason):
      return "\(host) cannot be reached: \(reason)"
    case .insecure(let host, _):
      return "\(host)'s certificate is not trusted; the page was not loaded."
    case .other(let reason):
      return "The page could not be loaded: \(reason)"
    }
  }
}

/// One tab of a session's web view, and the engine's page that shows it (#69, #506).
///
/// The page belongs to this model, never to a view: the panel only puts it on screen, the way
/// a terminal's pane outlives the view that draws it (ADR 0008). Changing session reloads nothing.
/// A tab restored from a previous launch keeps its address and title and creates no web view until
/// it is shown or an agent reaches for it.
@MainActor
@Observable
public final class BrowserTabModel: Identifiable {
  public let id: BrowserTabID
  public let openedBy: BrowserTab.Opener
  /// The ticket's tab: first, pinned, never closed.
  public let isPinnedTicket: Bool
  /// The user pinned the tab (#536): its browser keeps it among the first, after the ticket's.
  public internal(set) var isPinned: Bool
  /// The sidebar's group the tab is in (#648); its browser keeps it.
  public internal(set) var groupID: BrowserTabGroupID?

  public private(set) var url: URL
  /// The address of the document the page actually holds: set when a navigation commits, and only
  /// then. What an agent may do is decided on it — `url` already names where a navigation is
  /// heading, while the page, its script and its cookies are still the previous site's.
  public private(set) var committedURL: URL?
  /// The HTTP status of the last response the page's own document came with; `nil` before one, and
  /// for what is not HTTP. How a ticket's page tells a missing ticket from a found one (#89).
  public private(set) var mainFrameStatus: Int?
  public private(set) var title: String
  public private(set) var isLoading = false
  public private(set) var progress: Double = 0
  public private(set) var canGoBack = false
  public private(set) var canGoForward = false
  public private(set) var failure: BrowserLoadFailure?
  /// The web content process stopped: the page is gone until it is reloaded.
  public private(set) var hasCrashed = false
  /// The attempts made so far at a local server that is not up yet, and whether they go on.
  public private(set) var retryAttempt = 0
  public private(set) var isRetrying = false
  /// An agent is acting on this tab right now: the tab strip marks it.
  public internal(set) var isAgentActing = false
  public private(set) var console = BrowserConsole()
  #if canImport(WebKit)
    /// The search in the page (#806). It outlives the page: a reload keeps the bar and its text.
    /// WebKit's own search: Windows and Linux have none yet.
    @ObservationIgnored public private(set) lazy var find = BrowserPageFind { [weak self] in
      self?.webView
    }
  #endif

  /// Set once the tab was shown or reached for: the engine's page.
  public private(set) var page: (any BrowserPage)?

  /// Told when the address or the title changed, so the session can be kept.
  @ObservationIgnored var didChange: (@MainActor () -> Void)?
  /// Told when a page has loaded.
  @ObservationIgnored var didFinishLoading: (@MainActor () -> Void)?
  /// Asked when a page wants a new window, or the user a new tab (#186): it becomes a tab of the
  /// same session, after this one, in front or behind.
  @ObservationIgnored var openInNewTab:
    (@MainActor (URL, _ byAgent: Bool, _ activate: Bool) -> Void)?
  /// Given the page the engine made for a window a page opened — a sign-in pop-up — to show as a
  /// tab of the same session. It stays that page's opener's: the pop-up hands the sign-in back to
  /// it through `window.opener`, which a tab opened on the same address would not have.
  @ObservationIgnored var openPopup:
    (@MainActor (any BrowserPage, URL, _ byAgent: Bool, _ activate: Bool) -> Void)?
  /// The tab this one was opened from, while the user has not turned to another: the tabs it opens
  /// line up after it in the order they were opened, as in a browser (#186).
  @ObservationIgnored var openerID: BrowserTabID?
  /// Told when the page closes its own window, as a pop-up does once it is done.
  @ObservationIgnored var didCloseWindow: (@MainActor () -> Void)?
  /// Asked before a download or another application's address that an agent caused.
  @ObservationIgnored var confirmAgentEffect:
    (@MainActor (_ kind: BrowserAgentEffect, _ tab: BrowserTabModel) async -> Bool)?
  /// Told before the page leaves for a site away from this Mac while it is the agent's
  /// (`asksBeforeEffects`), so that such a page never loads out of sight (#239).
  @ObservationIgnored var willLeaveThisMac: (@MainActor (BrowserTabModel) -> Void)?
  /// What the page does counts as the agent's doing: from the tab's opening by the agent, or the
  /// agent's first action on it, until the user clicks in the page or types into it (#241). A
  /// click the agent dispatches is no event of the system's and never hands the tab back. Kept between
  /// launches with the tab.
  @ObservationIgnored var isAgentDriven: Bool {
    didSet { if isAgentDriven != oldValue { didChange?() } }
  }
  /// Who drives the page: the session's agent, or its aside (#677).
  @ObservationIgnored var driver: BrowserCaller = .agent
  /// The tab is a window a page of the agent's opened: its opener can still script it, so what it
  /// downloads or opens is asked even once the user has clicked in it (#241).
  let isOpenedByAgentPage: Bool
  /// The tab was closed: a download it started and nobody decided on yet is refused.
  @ObservationIgnored var isClosed = false
  /// Application schemes the user refused on the page in front: not asked again until the user
  /// loads another page (#289).
  @ObservationIgnored private var refusedApplicationSchemes: Set<String> = []
  /// Opens another application's address: the system does, the tests only note it.
  // Opens outside: only called from the navigation policy below, whose every call says why it may
  // open there (#241).
  @ObservationIgnored var openApplicationAddress: @MainActor (URL) -> Void = { url in
    #if canImport(AppKit)
      // Opens outside: see above — this is the one way the policy hands an address to macOS.
      NSWorkspace.shared.open(url)
    #endif
  }

  @ObservationIgnored let engine: any BrowserEngine
  /// The project the page is read for, asked when the page is made.
  @ObservationIgnored var project: @MainActor () -> BrowserProject = { .none }
  /// What the user allowed each site to capture in this document, where the session asks.
  @ObservationIgnored private var allowedCaptures: [String: Set<BrowserMediaRequest>] = [:]
  /// Counts the documents the page held.
  @ObservationIgnored private var documentNumber = 0
  /// Where a file the page downloads is saved.
  @ObservationIgnored var downloadFolder: @MainActor () -> URL = { BrowserDownloadNames.folder }
  @ObservationIgnored private var retryTask: Task<Void, Never>?
  /// Local hosts whose untrusted certificate the user accepted, for this tab's life: told again to
  /// a page made later.
  @ObservationIgnored private var acceptedInsecureHosts: Set<String> = []

  static let maximumRetries = 30
  static let retryInterval: Duration = .seconds(2)

  init(
    id: BrowserTabID = BrowserTabID(),
    url: URL,
    title: String = "",
    openedBy: BrowserTab.Opener,
    isAgentDriven: Bool? = nil,
    isOpenedByAgentPage: Bool = false,
    isPinnedTicket: Bool = false,
    isPinned: Bool = false,
    groupID: BrowserTabGroupID? = nil,
    engine: any BrowserEngine
  ) {
    self.id = id
    self.url = url
    self.title = title
    self.openedBy = openedBy
    self.isPinnedTicket = isPinnedTicket
    self.isPinned = isPinned
    self.groupID = groupID
    self.engine = engine
    self.isAgentDriven = (isAgentDriven ?? (openedBy == .agent)) || isOpenedByAgentPage
    self.isOpenedByAgentPage = isOpenedByAgentPage
  }

  /// What is kept of this tab.
  public var persisted: BrowserTab {
    BrowserTab(
      id: id, url: url, title: title, openedBy: openedBy, isAgentDriven: asksBeforeEffects,
      isPinned: isPinned, groupID: groupID)
  }

  public var isLoaded: Bool {
    page != nil
  }

  /// The page of a new tab, before anything is typed in its address bar.
  public static let blankPage = URL(string: "about:blank")!

  public var isBlank: Bool { url == Self.blankPage }

  /// What the tab strip calls a simulator.
  public func nameDevice(_ name: String) {
    title = name
  }

  /// The simulator this tab shows instead of a page.
  public var deviceUDID: String? {
    url.scheme == "vibe-device" ? url.host : nil
  }

  /// What the tab strip shows: the title once there is one, else the host.
  public var displayTitle: String {
    if !title.isEmpty { return title }
    if url.isFileURL { return url.lastPathComponent }
    return BrowserOrigin(url: url)?.description ?? url.absoluteString
  }

  /// The site of the document the page holds, or `nil` while none has committed.
  public var committedOrigin: BrowserOrigin? {
    committedURL.flatMap(BrowserOrigin.init(url:))
  }

  public var origin: BrowserOrigin? {
    BrowserOrigin(url: url)
  }

  /// The user clicked in the page or typed into it: what it does next is theirs — except in a
  /// window a page of the agent's opened, which that page can still script.
  public func userDidInteract() {
    isAgentDriven = false
    driver = .agent
  }

  /// A download or another application's address the page causes is asked.
  public var asksBeforeEffects: Bool {
    isAgentDriven || isOpenedByAgentPage
  }

  // MARK: - Loading

  /// The page, created and loaded on first use.
  @discardableResult
  public func ensurePage() -> any BrowserPage {
    if let page { return page }
    let page = engine.makePage(in: project())
    page.delegate = self
    for host in acceptedInsecureHosts { page.acceptCertificate(ofHost: host) }
    self.page = page
    load(url)
    return page
  }

  /// The page is shown in a window, rather than waiting out of sight.
  var isOnScreen: Bool {
    page?.isOnScreen ?? false
  }

  /// Takes a page the engine already made, and is loading, for a pop-up.
  func adopt(_ page: any BrowserPage) {
    page.delegate = self
    self.page = page
  }

  public func load(_ url: URL) {
    if url.scheme == "vibe-device" {
      self.url = url
      return
    }
    stopRetrying()
    self.url = url
    failure = nil
    hasCrashed = false
    didChange?()
    page?.load(url)
  }

  public func reload(ignoringCache: Bool = false) {
    guard let page else {
      ensurePage()
      return
    }
    stopRetrying()
    failure = nil
    if hasCrashed || page.address == nil {
      hasCrashed = false
      load(url)
    } else {
      page.reload(ignoringCache: ignoringCache)
    }
  }

  public func stopLoading() {
    page?.stopLoading()
  }

  public func goBack() {
    page?.goBack()
  }

  public func goForward() {
    page?.goForward()
  }

  public func stopRetrying() {
    retryAttempt = 0
    retryTask?.cancel()
    retryTask = nil
    isRetrying = false
  }

  /// "Continue Anyway" on a local server with a certificate of its own.
  public func acceptInsecureCertificate() {
    guard case .insecure(let host, true) = failure else { return }
    acceptedInsecureHosts.insert(host)
    page?.acceptCertificate(ofHost: host)
    reload()
  }

  /// Frees the page, keeping where it was: it loads again when it is next wanted.
  public func discard() {
    stopRetrying()
    page?.close()
    page?.delegate = nil
    page = nil
    committedURL = nil
    mainFrameStatus = nil
    isLoading = false
  }

  /// Waits until the page has loaded or failed, within `timeout`. A page that is still loading then
  /// is reported as such rather than as a failure.
  public func waitUntilSettled(timeout: Duration = .seconds(15)) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    // The navigation may not have started yet when this is called.
    try? await Task.sleep(for: .milliseconds(50))
    while clock.now < deadline, isLoading || (page?.isLoadingPage ?? false) {
      try? await Task.sleep(for: .milliseconds(50))
    }
    await readTitle(before: deadline)
  }

  /// Asks the loaded page for its title. The engine reports it after saying the load finished, and a
  /// busy machine lets whatever waited on that read the tab in between, with the previous title or
  /// none. Given up on at `deadline`, for a page too busy to answer.
  private func readTitle(before deadline: ContinuousClock.Instant) async {
    guard let page, !isLoading, !page.isLoadingPage, failure == nil, !hasCrashed else { return }
    let title = await Self.string("document.title", from: page, before: deadline)
    guard let title, !title.isEmpty, title != self.title else { return }
    self.title = title
    didChange?()
  }

  /// What the page shows, as text (#811). `nil` when there is no page to read, or when it does not
  /// answer within `timeout`.
  func readText(limit: Int, timeout: Duration = .seconds(2)) async -> String? {
    guard let page, deviceUDID == nil, !isBlank, !isLoading, failure == nil, !hasCrashed,
      !isClosed
    else { return nil }
    let address = committedURL
    let text = await Self.string(
      "(document.body ? document.body.innerText : '').slice(0, \(limit))", from: page,
      before: .now + timeout)
    // The page closed, let go or left meanwhile has nothing to say any more.
    guard !isClosed, self.page === page, committedURL == address else { return nil }
    return text
  }

  /// A string a page is asked for, given up on at `deadline`: a busy page may never answer.
  private static func string(
    _ script: String, from page: any BrowserPage, before deadline: ContinuousClock.Instant
  ) async -> String? {
    let reading = PageReading()
    return await withCheckedContinuation { continuation in
      reading.continuation = continuation
      reading.tasks = [
        Task {
          let value = try? await page.evaluate(script, in: .application)
          reading.finish(value as? String)
        },
        Task {
          try? await Task.sleep(until: deadline)
          reading.finish(nil)
        },
      ]
    }
  }

  /// Where the document is now — which a single-page application changes without a navigation —
  /// and the titles it gives itself, in the order a ticket's title is looked for: `og:title`,
  /// `twitter:title`, then the document's title. Read together, from the same document. `nil`
  /// when the page cannot be asked.
  func readTitleMetadata() async -> (address: URL?, titles: [String])? {
    guard let page, !hasCrashed else { return nil }
    let script = """
      (() => {
        const meta = (selector) => {
          const element = document.querySelector(selector);
          return element ? (element.getAttribute('content') || '') : '';
        };
        return [location.href, meta('meta[property="og:title"]'),
          meta('meta[name="twitter:title"]'), document.title || ''];
      })()
      """
    let value = try? await page.evaluate(script, in: .application)
    guard let strings = (value as? [Any])?.map({ ($0 as? String) ?? "" }), !strings.isEmpty
    else { return nil }
    return (URL(string: strings[0]), Array(strings.dropFirst()))
  }

  func record(console entry: BrowserConsoleEntry) {
    console.append(entry)
  }

  private func failed(_ error: BrowserPageFailure) {
    // A navigation replaced by another one, or turned into a download, is not a failure.
    if error.kind == .cancelled { return }
    let host = error.host ?? url.host ?? ""
    let origin = BrowserOrigin(url: url)
    let isLocal = origin?.isLocal ?? false
    let kind: BrowserLoadFailure
    switch error.kind {
    case .cannotConnect where isLocal:
      kind = .serverNotStarted(origin: origin?.description ?? host)
    case .offline:
      kind = .offline(host: host)
    case .insecure:
      kind = .insecure(host: host, isLocal: isLocal)
    case .unreachable, .cannotConnect:
      kind = .unreachable(host: host, reason: error.reason)
    case .other, .cancelled:
      kind = .other(reason: error.reason)
    }
    failure = kind
    isLoading = false
    console.append(
      BrowserConsoleEntry(
        level: .error, text: "Failed to load \(url.absoluteString): \(kind.agentDescription)"))
    if case .serverNotStarted = kind { scheduleRetry() }
  }

  /// A local server that is not up yet is tried again every two seconds, for a minute: the
  /// preview appears on its own once `npm run dev` is ready.
  private func scheduleRetry() {
    guard retryTask == nil, retryAttempt < Self.maximumRetries else {
      isRetrying = false
      return
    }
    isRetrying = true
    retryTask = Task { [weak self] in
      try? await Task.sleep(for: Self.retryInterval)
      guard !Task.isCancelled, let self else { return }
      self.retryTask = nil
      self.retryAttempt += 1
      self.page?.load(self.url)
    }
  }
}

/// Whichever answers first of the page and the deadline.
@MainActor
private final class PageReading {
  var continuation: CheckedContinuation<String?, Never>?
  var tasks: [Task<Void, Never>] = []

  func finish(_ answer: String?) {
    continuation?.resume(returning: answer)
    continuation = nil
    for task in tasks { task.cancel() }
  }
}

/// What an agent's action may cause that leaves the page: a file saved, another application opened,
/// the microphone.
public enum BrowserAgentEffect: Hashable, Sendable {
  case download(filename: String)
  case externalApplication(URL)
  /// Another application's address a page of the user's sends after a click of theirs: asked
  /// too, without speaking of the agent — the page's script may have chosen it. `site` is the
  /// frame's that sends it, which may be another site's (#289).
  case pageApplication(URL, site: String)
  /// Another application's address that reaches another computer — a share to mount, a remote
  /// screen or shell: asked whoever's the tab is, even after a click of the user's (#241).
  case networkAddress(URL)
  /// A page wants the microphone (#315): `site` is the one that asks, which may be a frame's.
  case microphone(site: String)
  /// A page wants the camera, or a page of the user's the microphone, where the session asks
  /// rather than the engine (#506): never on the Mac.
  case capture(BrowserMediaRequest, site: String, byAgent: Bool)

  /// The schemes macOS hands to an application that connects to another computer: Finder mounts
  /// `smb:`, `afp:`, `nfs:`, `cifs:` and `ftp:` shares, Screen Sharing opens `vnc:`, Terminal
  /// `ssh:` and `telnet:`.
  static let networkSchemes: Set<String> = [
    "smb", "afp", "vnc", "nfs", "ftp", "ssh", "telnet", "cifs",
  ]

  static func reachesAnotherComputer(_ url: URL) -> Bool {
    networkSchemes.contains(url.scheme?.lowercased() ?? "")
  }
}

// MARK: - What the page tells and asks

extension BrowserTabModel: BrowserPageDelegate {
  public func pageTitleChanged(_ title: String?) {
    guard let title, !title.isEmpty, title != self.title else { return }
    self.title = title
    didChange?()
  }

  public func pageAddressChanged(_ url: URL?) {
    guard let url, url != self.url, url.absoluteString != "about:blank" else { return }
    self.url = url
    didChange?()
  }

  public func pageLoadingChanged(_ isLoading: Bool) {
    self.isLoading = isLoading
  }

  public func pageProgressChanged(_ progress: Double) {
    self.progress = progress
  }

  public func pageHistoryChanged(canGoBack: Bool, canGoForward: Bool) {
    if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
    if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
  }

  public func pageStartedNavigation() {
    failure = nil
    hasCrashed = false
  }

  public func pageCommitted(_ url: URL?) {
    committedURL = url
    refusedApplicationSchemes = []
    allowedCaptures = [:]
    documentNumber += 1
    // A redirection the policy was not asked about still comes to the front once it commits.
    if let url, BrowserWorkspace.isRemote(url), asksBeforeEffects {
      willLeaveThisMac?(self)
    }
    console.reset()
    #if canImport(WebKit)
      find.pageDidChange()
    #endif
    stopRetrying()
  }

  public func pageFinishedNavigation() {
    isLoading = false
    failure = nil
    didFinishLoading?()
  }

  public func pageFailed(_ failure: BrowserPageFailure) {
    failed(failure)
  }

  public func pageCrashed() {
    hasCrashed = true
    isLoading = false
    console.append(
      BrowserConsoleEntry(level: .error, text: "The page's web content process stopped."))
  }

  public func pageAnswered(status: Int?) {
    mainFrameStatus = status
  }

  public func pageLogged(_ entry: BrowserConsoleEntry) {
    record(console: entry)
  }

  // Every navigation is allowed on purpose: the tab is a browser (ADR 0023). Top-level schemes are
  // filtered here and by `BrowserActionPolicy`; what an agent does on a page is decided there.
  public func decideNavigation(_ navigation: BrowserNavigation) -> BrowserNavigationDecision {
    let target = navigation.url
    guard let scheme = target.scheme?.lowercased() else { return .allow }
    #if os(Windows)
      // A page of this computer could send the user's sign-in to a share it names.
      if target.isFileElsewhere {
        record(
          console: BrowserConsoleEntry(
            level: .warn, text: "Blocked opening a file of another computer."))
        return .cancel
      }
    #endif
    // ⌘-click, ⇧⌘-click and the middle button on a link: a new tab, as in a browser (#186). A link
    // meant for a new window reaches `pageOpensWindow` instead, which decides the same way.
    // Only after a press of the user's with the same keys — a click the page's script dispatched
    // carries keys too — and to a file only from a file.
    if ["http", "https", "file"].contains(scheme), navigation.hasTarget,
      case .newTab(let activate) = BrowserLinkGesture.decide(
        modifiers: navigation.modifiers, button: navigation.button, isLink: navigation.isLink,
        isAgentDriven: isAgentDriven),
      navigation.followsPress,
      BrowserLinkGesture.mayOpen(target, from: navigation.pageURL)
    {
      openInNewTab?(target, false, activate)
      return .cancel
    }
    // A page the agent drives never goes to a site away from this Mac out of sight: brought to
    // the front before the request leaves, redirections included (#239).
    if navigation.isMainFrame, BrowserWorkspace.isRemote(target), asksBeforeEffects {
      willLeaveThisMac?(self)
    }
    if BrowserPageSchemes.contains(target) {
      // `data:` and `blob:` are refused as a top-level destination by the agent's tools, but a
      // page may use them for its own frames and downloads. A `download` link is a download,
      // decided with every other one.
      return navigation.isDownload ? .download : .allow
    }
    // Another application's address is always asked, as in Safari and Chrome. One that reaches
    // another computer — a share to mount, a remote screen — says so. In the user's tab it is
    // asked only after a click of theirs: a click the page's script dispatches follows a link
    // too, and is refused without a question (#241, #289).
    if BrowserAgentEffect.reachesAnotherComputer(target) {
      // Opens outside: nothing yet, `openApplication(_:_:)` asks the user first.
      return .openApplication(target, .networkAddress(target))
    }
    if asksBeforeEffects {
      // Opens outside: nothing yet, `openApplication(_:_:)` asks the user first.
      return .openApplication(target, .externalApplication(target))
    }
    guard navigation.isLink, navigation.followsPress else {
      record(
        console: BrowserConsoleEntry(
          level: .warn, text: "Blocked opening \(scheme): not a click of the user's."))
      return .cancel
    }
    // The click may have been on something else: the page's script chose the address. One
    // press, one question; a refusal holds for this scheme until the user loads another page.
    page?.spendPress()
    if refusedApplicationSchemes.contains(scheme) {
      record(
        console: BrowserConsoleEntry(
          level: .warn, text: "Blocked opening \(scheme): the user refused it on this page."))
      return .cancel
    }
    // Opens outside: nothing yet, `openApplication(_:_:)` asks the user first.
    return .openApplication(target, .pageApplication(target, site: navigation.sourceSite()))
  }

  // Opens outside: once the user said yes to the question asked here.
  public func openApplication(_ url: URL, _ effect: BrowserAgentEffect) async {
    let allowed = await confirmAgentEffect?(effect, self) ?? false
    if !allowed, case .pageApplication = effect, let scheme = url.scheme?.lowercased() {
      refusedApplicationSchemes.insert(scheme)
    }
    // Opens outside: the user allowed this address in the question just answered.
    if allowed, !isClosed { openApplicationAddress(url) }
  }

  /// `target="_blank"` and `window.open`: a tab of the same session, never a window of its own.
  public func pageOpensWindow(_ window: BrowserWindowRequest, make: () -> any BrowserPage) -> Bool {
    // A window a page opens comes to the front, unless the user ⇧⌘-clicked the link that opens it.
    let activate: Bool
    if case .newTab(let inFront) = BrowserLinkGesture.decide(
      modifiers: window.modifiers, button: window.button, isLink: window.isLink,
      isAgentDriven: isAgentDriven)
    {
      activate = inFront
    } else {
      activate = true
    }
    guard let openPopup else {
      openInNewTab?(window.url, asksBeforeEffects, activate)
      return false
    }
    openPopup(make(), window.url, asksBeforeEffects, activate)
    return true
  }

  public func pageClosedItself() {
    didCloseWindow?()
  }

  /// A refusal reaches the page as a `NotAllowedError` (#315).
  public func decideCapture(
    _ request: BrowserMediaRequest, site: String? = nil, isOnScreen: Bool
  ) async -> BrowserMediaDecision {
    switch BrowserMediaCapture.decide(
      request: request, asksBeforeEffects: asksBeforeEffects, isOnScreen: isOnScreen,
      rules: engine.mediaRules)
    {
    case .prompt:
      return .prompt
    case .askUser:
      // Answered in the session, not by the engine: granted once, never asked twice.
      let site = site ?? (committedOrigin ?? origin)?.description ?? url.absoluteString
      let byAgent = asksBeforeEffects
      // As WebKit does on the Mac: what the user allowed holds for the document's life.
      let isKept = !byAgent && !engine.mediaRules.enginePrompts
      if isKept, allowedCaptures[site]?.contains(request) == true { return .grant }
      let document = documentNumber
      let effect: BrowserAgentEffect =
        byAgent && request == .microphone
        ? .microphone(site: site) : .capture(request, site: site, byAgent: byAgent)
      guard !isClosed, let confirmAgentEffect, await confirmAgentEffect(effect, self), !isClosed
      else {
        record(
          console: BrowserConsoleEntry(
            level: .warn,
            text: byAgent
              ? "\(request.name) refused: the user did not allow the agent's page."
              : "\(request.name) refused: the user did not allow it."))
        return .deny
      }
      // Answered after the page went elsewhere: the answer was for the page that left. On the Mac
      // WebKit drops the request of a document that left by itself.
      guard engine.mediaRules.enginePrompts || document == documentNumber else { return .deny }
      if isKept { allowedCaptures[site, default: []].insert(request) }
      return .grant
    case .deny(let reason):
      record(console: BrowserConsoleEntry(level: .warn, text: reason))
      return .deny
    }
  }

  public func downloadDestination(suggested name: String, asks: Bool) async -> URL? {
    let name = BrowserDownloadNames.safeName(name)
    if asks {
      // A tab closed before the answer arrived cannot show the question: the download is refused.
      guard !isClosed, let confirmAgentEffect,
        await confirmAgentEffect(.download(filename: name), self),
        !isClosed
      else { return nil }
    }
    return BrowserDownloadNames.freeName(for: name, in: downloadFolder())
  }
}

/// The addresses a page may go to itself, rather than hand to another application.
public enum BrowserPageSchemes {
  public static func contains(_ url: URL) -> Bool {
    ["http", "https", "file", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "")
  }
}

/// The names downloaded files are saved under.
public enum BrowserDownloadNames {
  /// The user's Downloads folder.
  public static var folder: URL {
    FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
  }

  /// The name a page suggests, without what would make it read as another — a right-to-left
  /// override shows `fdp.command` as `dnammoc.pdf` — nor control characters or a folder.
  public static func safeName(_ suggested: String) -> String {
    let hidden: Set<Unicode.Scalar> = [
      "\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}",
      "\u{202E}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
    ]
    var scalars = String.UnicodeScalarView()
    for scalar in suggested.unicodeScalars
    where !hidden.contains(scalar) && !CharacterSet.controlCharacters.contains(scalar) {
      scalars.append(scalar)
    }
    var name = (String(scalars) as NSString).lastPathComponent
    #if os(Windows)
      name = windowsName(name)
    #endif
    return name.isEmpty || name == "/" ? "download" : name
  }

  public static func freeName(for name: String, in folder: URL) -> URL {
    let base = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension
    var candidate = folder.appendingPathComponent(name)
    var index = 2
    while FileManager.default.fileExists(atPath: candidate.path) {
      let numbered = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
      candidate = folder.appendingPathComponent(numbered)
      index += 1
    }
    return candidate
  }

  /// A name Windows takes as one file's: no character it reserves — `a:b` would name a stream of
  /// `a` —, no space or point at the end, which it drops, and none of its devices' names.
  static func windowsName(_ name: String) -> String {
    let reserved = CharacterSet(charactersIn: "<>:\"/\\|?*")
    var name = String(
      String.UnicodeScalarView(name.unicodeScalars.map { reserved.contains($0) ? "_" : $0 }))
    while let last = name.last, last == "." || last == " " { name.removeLast() }
    let base = name.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces).uppercased()
    let devices: Set<String> = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
    let isPort =
      base.count == 4 && (base.hasPrefix("COM") || base.hasPrefix("LPT"))
      && "0123456789¹²³".contains(base.last ?? " ")
    return devices.contains(base) || isPort ? "_" + name : name
  }
}

// MARK: - Console

public struct BrowserConsoleEntry: Hashable, Sendable {
  public enum Level: String, Sendable, CaseIterable, Comparable {
    case debug, log, info, warn, error

    public static func < (lhs: Self, rhs: Self) -> Bool {
      allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
  }

  public let date: Date
  public let level: Level
  public let text: String

  public init(date: Date = Date(), level: Level, text: String) {
    self.date = date
    self.level = level
    self.text = text
  }
}

/// The last messages of a page's console, bounded.
public struct BrowserConsole: Hashable, Sendable {
  public static let capacity = 500
  public private(set) var entries: [BrowserConsoleEntry] = []

  public init() {
    // An empty console.
  }

  mutating func append(_ entry: BrowserConsoleEntry) {
    entries.append(entry)
    if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
  }

  /// A new document starts a new console; what the previous one said about failing to load stays,
  /// since that is the story of this load.
  mutating func reset() {
    entries.removeAll { !$0.text.hasPrefix("Failed to load ") }
  }
}
