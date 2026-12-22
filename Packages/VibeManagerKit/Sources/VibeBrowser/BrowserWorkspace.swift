import AppKit
import Foundation
import Observation
import VibeApplication
import VibeDomain
import WebKit

/// What the user answered to an agent asking to act as them.
public enum BrowserPermissionAnswer: Sendable {
  case allowOnce
  case alwaysAllow
  case deny
}

/// An agent waiting for the user: to read or act on a page away from this Mac (#69, #239), to
/// download a file, or to open another application.
public struct BrowserPermissionRequest: Identifiable, Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// `page_click`, `page_fill`, `page_evaluate`. `value` is what would be typed, masked in a
    /// sensitive field.
    case act(tool: String, target: String, value: String?)
    /// `page_read`, `page_screenshot`, `page_console` on a site the session may not read yet:
    /// allowed, the site stays readable for the rest of the session (#239).
    case read(tool: String)
    case effect(BrowserAgentEffect)
  }

  public let id: UUID
  public let sessionID: SessionID
  public let tabID: BrowserTabID
  public let kind: Kind
  /// The site, as a person reads it.
  public let site: String
  /// The key an "Always Allow" is kept under; `nil` where it cannot be offered.
  public let grantKey: String?
  public let expiresAt: Date
  /// Who asks: the session's agent, or its aside (#677).
  public var caller: BrowserCaller = .agent
}

/// Every session's web view, and what the agents do in them (#69).
@MainActor
@Observable
public final class BrowserWorkspace {
  public static let permissionTimeout: Duration = .seconds(120)
  static let loadTimeout: Duration = .seconds(15)
  /// A tab nobody has looked at or used for this long, in a session not on screen, lets its page
  /// go: it loads again when it is next wanted.
  static let idleDiscardInterval: TimeInterval = 30 * 60

  public let configuration: BrowserWebConfiguration
  public let preferences: any BrowserPreferences
  public let permissions: any BrowserPermissionStore
  public private(set) var pendingRequests: [BrowserPermissionRequest] = []
  /// What the always-allowed sites are, as the settings list them.
  public private(set) var grants: Set<String>

  /// The session on screen, if any: an agent's page brings the web view forward only there.
  @ObservationIgnored public var selectedSessionID: (@MainActor () -> SessionID?)?
  /// Told when a session's web view should be shown because an agent opened a page in it.
  @ObservationIgnored public var agentDidOpenPage: (@MainActor (SessionID) -> Void)?
  /// Told when a session's web view is shown or hidden, so the layout can follow.
  @ObservationIgnored public var visibilityDidChange: (@MainActor (SessionID) -> Void)?
  /// Told what the pages say, and when to forget it (#811). Without it, no page is read.
  @ObservationIgnored public var pageTextDidChange: (@MainActor (BrowserPageTextChange) -> Void)?
  @ObservationIgnored var pageTextTasks: [BrowserTabID: Task<Void, Never>] = [:]
  /// How many times the browsing data was cleared: a page read before is not handed over after.
  @ObservationIgnored var pageTextClearings = 0
  /// Whether the page taken off screen last held the keyboard, for the page put on screen next to
  /// take it (#165). Kept here rather than by the view that showed the page: the view changes
  /// when the web view moves from beside the terminal to taking turns with it, and the page with
  /// it.
  @ObservationIgnored public var pageLeftWithKeyboard = false

  @ObservationIgnored private var browsers: [SessionID: SessionBrowser] = [:]
  @ObservationIgnored private var restoreTasks: [SessionID: Task<Void, Never>] = [:]
  /// The tabs of sessions whose web view was not asked for since the launch, read once (#810).
  @ObservationIgnored private var storedTabs: [SessionID: [BrowserTab]] = [:]
  @ObservationIgnored private var saveTasks: [SessionID: Task<Void, Never>] = [:]
  @ObservationIgnored private var logSaveTasks: [SessionID: Task<Void, Never>] = [:]
  @ObservationIgnored private var answers: [UUID: CheckedContinuation<AnswerOutcome, Never>] = [:]
  @ObservationIgnored private var lastUse: [BrowserTabID: Date] = [:]
  /// The tab each ticket of a session is read in (#89): found again by it once a sign-in page has
  /// taken it elsewhere.
  @ObservationIgnored var ticketTabIDs: [TicketTabKey: BrowserTabID] = [:]
  /// The tabs waiting on a sign-in page, and the ticket address each goes back to.
  @ObservationIgnored var signInWaits: [BrowserTabID: URL] = [:]
  @ObservationIgnored private let stateStore: any BrowserStateStore
  @ObservationIgnored private let logStore: any BrowserActionLogStore
  @ObservationIgnored private let saveDelay: Duration
  @ObservationIgnored private var permissionsLoading: Task<Void, Never>?
  @ObservationIgnored private var renderingWatch: PageRenderingWatch?
  @ObservationIgnored private var renderingProbe: (any PageRenderingProbe)?
  @ObservationIgnored private var renderingCheck: Task<Void, Never>?
  @ObservationIgnored private var renderingCheckAgain = false
  /// Names the sidebar's groups from their tabs, on this Mac (#666). `nil` — tests, a Mac without
  /// Apple Intelligence — leaves them « Group N ».
  @ObservationIgnored public var groupTitler: (any BrowserTabGroupTitler)?
  /// What the group of the tabs an aside opens is named (#677), in the application's language.
  @ObservationIgnored public var asideGroupName = "Aside"

  public init(
    stateStore: any BrowserStateStore = InMemoryBrowserStateStore(),
    logStore: any BrowserActionLogStore = InMemoryBrowserActionLogStore(),
    permissions: any BrowserPermissionStore = InMemoryBrowserPermissionStore(),
    preferences: any BrowserPreferences = InMemoryBrowserPreferences(),
    configuration: BrowserWebConfiguration = BrowserWebConfiguration(storeIdentifierFile: nil),
    saveDelay: Duration = .milliseconds(500)
  ) {
    self.stateStore = stateStore
    self.logStore = logStore
    self.permissions = permissions
    self.preferences = preferences
    self.configuration = configuration
    self.saveDelay = saveDelay
    grants = permissions.grants
    // The store may read its sites in the background (the keychain, #239): the list Settings
    // shows follows once it has. The policy reads the store itself, never this copy.
    permissionsLoading = Task { [weak self, permissions] in
      await permissions.loaded()
      self?.grants = permissions.grants
    }
  }

  /// Gives a new web view to the pages that no longer draw, WebKit having lost its GPU process:
  /// they stay grey otherwise (#613).
  public func watchPageRendering() {
    watchPageRendering(
      probe: SnapshotRenderingProbe(), afterScreenChange: PageRenderingWatch.afterScreenChange)
  }

  func watchPageRendering(probe: any PageRenderingProbe, afterScreenChange delays: [Duration]) {
    renderingProbe = probe
    renderingWatch = PageRenderingWatch(afterScreenChange: delays) { [weak self] in
      await self?.checkRendering().value
    }
  }

  /// Looks whether the pages on screen draw. When one does not, WebKit lost its GPU process, and
  /// every page made before is in the same state: each page is looked at, and those that do not
  /// draw are replaced. A page that crashed keeps its own notice, a simulator has no page, and a
  /// page an agent is acting on is left to it until its next look. Asked while a look is under
  /// way, another follows it: the page just put on screen was not among those looked at.
  @discardableResult
  func checkRendering() -> Task<Void, Never> {
    if let renderingCheck {
      renderingCheckAgain = true
      return renderingCheck
    }
    guard let probe = renderingProbe else { return Task {} }
    let task = Task { [weak self] in
      guard let self else { return }
      repeat {
        self.renderingCheckAgain = false
        await self.replaceBlankPages(probe)
      } while self.renderingCheckAgain
      self.renderingCheck = nil
    }
    renderingCheck = task
    return task
  }

  private func replaceBlankPages(_ probe: any PageRenderingProbe) async {
    let pages = browsers.values.flatMap(\.allTabs).filter {
      $0.isLoaded && !$0.hasCrashed && $0.deviceUDID == nil && !$0.isAgentActing
    }
    guard await !Self.blank(pages.filter(\.isOnScreen), probe).isEmpty else { return }
    let blank = await Self.blank(pages, probe)
    // A page closed, let go or given another web view meanwhile is not the one looked at.
    let leftWithKeyboard = pageLeftWithKeyboard
    for (tab, webView) in blank where !tab.isClosed && tab.webView === webView && !tab.isAgentActing
    {
      tab.replaceWebView()
    }
    pageLeftWithKeyboard = leftWithKeyboard
  }

  /// The pages among `tabs` that give no picture of themselves, all asked at once, with the web
  /// view each was asked through.
  private static func blank(_ tabs: [BrowserTabModel], _ probe: any PageRenderingProbe) async
    -> [(BrowserTabModel, WKWebView)]
  {
    let asks = tabs.compactMap { tab -> (BrowserTabModel, WKWebView, Task<Bool, Never>)? in
      guard let webView = tab.webView else { return nil }
      return (tab, webView, Task { await probe.draws(webView) })
    }
    var blank: [(BrowserTabModel, WKWebView)] = []
    for (tab, webView, ask) in asks where await !ask.value { blank.append((tab, webView)) }
    return blank
  }

  /// Waits for the sites always allowed to have been read, and listed.
  public func permissionsLoaded() async {
    await permissionsLoading?.value
  }

  // MARK: - Sessions

  /// The session's web view, read back from its document the first time it is asked for.
  public func browser(for id: SessionID) -> SessionBrowser {
    if let browser = browsers[id] { return browser }
    let browser = SessionBrowser(sessionID: id)
    browser.titler = groupTitler
    browser.stateDidChange = { [weak self] in self?.scheduleSave(id) }
    browser.logDidChange = { [weak self] in self?.scheduleLogSave(id) }
    browsers[id] = browser
    restoreTasks[id] = Task { [weak self, stateStore, logStore] in
      let state = await stateStore.load(id)
      let records: [BrowserActionRecord] = await logStore.load(id)
      guard let self else { return }
      browser.restore(state, records: records) { tab in
        self.makeTab(
          tab.url, id: tab.id, title: tab.title, openedBy: tab.openedBy,
          isAgentDriven: tab.isAgentDriven, isPinned: tab.isPinned, groupID: tab.groupID, in: id)
      }
      self.restoreTasks[id] = nil
      self.visibilityDidChange?(id)
    }
    return browser
  }

  /// The session's web view, once what was kept has been read.
  public func restoredBrowser(for id: SessionID) async -> SessionBrowser {
    let browser = browser(for: id)
    await restoreTasks[id]?.value
    return browser
  }

  /// The tabs of these sessions, for Open Quickly (#810). A session whose web view was not asked for
  /// yet has them read from its document, once: no web view is made and no page is loaded.
  public func openTabs(of ids: [SessionID]) async -> [SessionID: [BrowserTab]] {
    var tabs: [SessionID: [BrowserTab]] = [:]
    for id in ids {
      if let browser = browsers[id], browser.isRestored {
        storedTabs[id] = nil
        tabs[id] = browser.allTabs.map(\.persisted)
      } else if let stored = storedTabs[id] {
        tabs[id] = stored
      } else {
        let stored = await stateStore.load(id).tabs
        storedTabs[id] = stored
        tabs[id] = stored
      }
    }
    return tabs
  }

  /// A tab of any session.
  func tabAnywhere(_ id: BrowserTabID) -> BrowserTabModel? {
    for browser in browsers.values {
      if let tab = browser.tab(id) { return tab }
    }
    return nil
  }

  /// The session's web view if it has one already: never makes one for a session that is gone.
  func existingBrowser(for id: SessionID) -> SessionBrowser? {
    browsers[id]
  }

  public func isVisible(_ id: SessionID) -> Bool {
    browsers[id]?.isVisible ?? false
  }

  public func setVisible(_ isVisible: Bool, for id: SessionID) {
    let browser = browser(for: id)
    browser.setVisible(isVisible)
    visibilityDidChange?(id)
  }

  /// The session is on screen: whatever its agent opened meanwhile has been seen.
  public func sessionDidAppear(_ id: SessionID) {
    browsers[id]?.hasUnseenAgentPage = false
    discardIdlePages(except: id)
  }

  /// The ticket of a session, as its store and its branch say it now.
  public func updateTicket(
    stored: SessionTicket?, branch: String?, repository: RepositoryWebAddress?, for id: SessionID
  ) {
    let resolved = TicketResolution.resolve(stored: stored, branch: branch, repository: repository)
    browser(for: id).setTicket(resolved) { url in
      self.makeTab(url, openedBy: .user, isPinnedTicket: true, in: id)
    }
  }

  /// The session is archived: its pages are let go, what it was is kept.
  public func release(_ id: SessionID) {
    browsers[id]?.discardAll()
    browsers[id]?.forgetReadableSites()
    pageTextDidChange?(.released(session: id))
    cancelRequests(of: id)
  }

  /// The session is deleted: its web view goes with it.
  public func forget(_ id: SessionID) async {
    release(id)
    browsers[id] = nil
    storedTabs[id] = nil
    saveTasks[id]?.cancel()
    logSaveTasks[id]?.cancel()
    await stateStore.remove(id)
    await logStore.remove(id)
  }

  /// Writes whatever is pending, when the application quits.
  public func flush() async {
    for (id, browser) in browsers where browser.isRestored {
      saveTasks[id]?.cancel()
      logSaveTasks[id]?.cancel()
      await stateStore.save(browser.persisted, for: id)
      await logStore.save(browser.actionLog.records, for: id)
    }
    saveTasks = [:]
    logSaveTasks = [:]
  }

  // MARK: - Tabs

  /// Opens an address in a new tab of a session, after the tab it was opened from — the tab in
  /// front unless said — and after the tabs that one already opened (#186).
  @discardableResult
  public func open(
    _ url: URL, in id: SessionID, openedBy: BrowserTab.Opener, activate: Bool = true,
    from origin: BrowserTabID? = nil
  ) -> BrowserTabModel {
    let browser = browser(for: id)
    // A tab the agent's page opens stays asked of whatever its opener scripts in it (#241).
    let tab = makeTab(
      url, openedBy: openedBy, isOpenedByAgentPage: openedBy == .agent && origin != nil, in: id)
    if let origin, let opener = browser.tab(origin) { tab.driver = opener.driver }
    browser.append(tab, activate: activate, after: anchor(origin, in: browser), opener: origin)
    if activate || openedBy != .agent { tab.ensureWebView() }
    touch(tab)
    if !browser.isVisible {
      if openedBy != .agent || preferences.showsWebViewWhenAgentOpensPage {
        setVisible(true, for: id)
      }
    }
    return tab
  }

  /// A window a page opened, shown as a tab after its opener's: in front, unless the user
  /// ⇧⌘-clicked the link that opened it.
  private func adoptPopup(
    _ popup: WKWebView, url: URL, byAgent: Bool, activate: Bool, from origin: BrowserTabID?,
    in id: SessionID
  ) {
    let browser = browser(for: id)
    let tab = makeTab(
      url, openedBy: byAgent ? .agent : .user, isOpenedByAgentPage: byAgent, in: id)
    if let origin, let opener = browser.tab(origin) { tab.driver = opener.driver }
    tab.adopt(popup)
    browser.append(tab, activate: activate, after: anchor(origin, in: browser), opener: origin)
    touch(tab)
  }

  /// The tab a new one follows: the one it was opened from, else the one in front — never the
  /// ticket's, which stays first.
  private func anchor(_ origin: BrowserTabID?, in browser: SessionBrowser) -> BrowserTabID? {
    let tab = origin.flatMap { browser.tab($0) } ?? browser.activeTab
    return tab.flatMap { $0.isPinnedTicket ? nil : $0.id }
  }

  /// A link from a terminal: the tab that already shows it comes forward, else a new one opens.
  public func openLink(_ url: URL, in id: SessionID) {
    let browser = browser(for: id)
    if let existing = browser.allTabs.first(where: { $0.url == url }) {
      browser.activate(existing.id)
      existing.ensureWebView()
      setVisible(true, for: id)
      return
    }
    open(url, in: id, openedBy: .terminalLink)
  }

  /// Closes the tabs the user did not pin (#536): the pinned ones and the ticket's stay.
  public func closeUnpinnedTabs(in id: SessionID) {
    guard let browser = browsers[id] else { return }
    for tab in browser.tabs where !tab.isPinned { close(tab.id, in: id) }
  }

  /// Closes every tab of a group (#648), each as `close` would: the group goes with its last.
  public func closeGroup(_ groupID: BrowserTabGroupID, in id: SessionID) {
    guard let browser = browsers[id] else { return }
    for tab in browser.members(of: groupID) { close(tab.id, in: id) }
  }

  public func close(_ tabID: BrowserTabID, in id: SessionID) {
    guard let browser = browsers[id], let tab = browser.tab(tabID), !tab.isPinnedTicket else {
      return
    }
    // A download it started and nobody decided on yet is refused (#241).
    tab.isClosed = true
    browser.remove(tabID)
    lastUse[tabID] = nil
    forgetPageText(of: tabID)
  }

  /// The tab is on screen: it is loaded if it was not, and taken out of the parking window.
  public func show(_ tab: BrowserTabModel) -> WKWebView {
    let webView = tab.ensureWebView()
    // A page coming out of the parking window is looked at once it is on screen (#613).
    let comesOnScreen = webView.window is ParkingWindow
    configuration.unpark(webView)
    touch(tab)
    if comesOnScreen, renderingProbe != nil {
      Task { [weak self] in self?.checkRendering() }
    }
    return webView
  }

  /// The tab left the screen: its page waits in the parking window.
  public func hide(_ webView: WKWebView) {
    webView.removeFromSuperview()
    configuration.park(webView)
    guard pageTextDidChange != nil else { return }
    for (id, browser) in browsers {
      guard let tab = browser.allTabs.first(where: { $0.webView === webView }) else { continue }
      Task { await readPageText(of: tab, in: id) }
      return
    }
  }

  public func clearTrace(of id: SessionID) {
    browsers[id]?.clearTrace()
  }

  /// Takes back what the user answered about reading `site` in a session: its next read asks.
  public func forgetReading(_ site: String, in id: SessionID) {
    browsers[id]?.forgetReading(site)
  }

  public func revokeGrant(_ key: String) {
    permissions.revoke(key)
    grants = permissions.grants
  }

  func makeTab(
    _ url: URL, id tabID: BrowserTabID = BrowserTabID(), title: String = "",
    openedBy: BrowserTab.Opener, isAgentDriven: Bool? = nil, isOpenedByAgentPage: Bool = false,
    isPinnedTicket: Bool = false, isPinned: Bool = false, groupID: BrowserTabGroupID? = nil,
    in id: SessionID
  ) -> BrowserTabModel {
    let tab = BrowserTabModel(
      id: tabID, url: url, title: title, openedBy: openedBy, isAgentDriven: isAgentDriven,
      isOpenedByAgentPage: isOpenedByAgentPage, isPinnedTicket: isPinnedTicket,
      isPinned: isPinned, groupID: groupID, configuration: configuration)
    tab.didFinishLoading = { [weak self, weak tab] in
      if let tab { self?.schedulePageText(of: tab, in: id) }
    }
    tab.didChange = { [weak self, weak tab] in
      // A single-page application moves on without loading anything.
      if let tab, tab.isLoaded { self?.schedulePageText(of: tab, in: id) }
      guard !isPinnedTicket else { return }
      self?.scheduleSave(id)
    }
    tab.openInNewTab = { [weak self] url, byAgent, activate in
      self?.open(url, in: id, openedBy: byAgent ? .agent : .user, activate: activate, from: tabID)
    }
    tab.openPopup = { [weak self] popup, url, byAgent, activate in
      self?.adoptPopup(
        popup, url: url, byAgent: byAgent, activate: activate, from: tabID, in: id)
    }
    tab.didCloseWindow = { [weak self, weak tab] in
      guard let self, let tab, !tab.isPinnedTicket else { return }
      self.close(tab.id, in: id)
    }
    tab.willLeaveThisMac = { [weak self] tab in
      self?.bringForward(tab, in: id)
    }
    tab.confirmAgentEffect = { [weak self] effect, tab in
      guard let self else { return false }
      // Asked from WebKit's callbacks, outside the tool's call: the tab says who drives it.
      let outcome = await BrowserCaller.$current.withValue(tab.driver) {
        await self.ask(.effect(effect), tab: tab, in: id, grantKey: nil)
      }
      return outcome.isAllowed
    }
    return tab
  }

  /// A page the agent drives is about to load a site away from this Mac: it is the tab in front,
  /// and the web view is shown as when the agent opens a page (#239).
  func bringForward(_ tab: BrowserTabModel, in id: SessionID) {
    guard let browser = browsers[id], browser.tab(tab.id) != nil else { return }
    if browser.activeTab?.id != tab.id { browser.activate(tab.id, byUser: false) }
    // "In front" is not "on screen": whatever route the page took — a tool, a redirection, a
    // script — the row of a session not shown says so, and the web view of the one shown comes
    // in front of its terminal, as when the agent opens a page (#288).
    noteAgentOpenedPage(in: id)
    if !browser.isVisible, preferences.showsWebViewWhenAgentOpensPage {
      setVisible(true, for: id)
    }
  }

  func touch(_ tab: BrowserTabModel) {
    lastUse[tab.id] = Date()
  }

  private func discardIdlePages(except visible: SessionID) {
    let limit = Date().addingTimeInterval(-Self.idleDiscardInterval)
    for (id, browser) in browsers where id != visible {
      for tab in browser.allTabs where tab.isLoaded && !tab.isAgentActing {
        guard (lastUse[tab.id] ?? .distantPast) < limit else { continue }
        Task {
          // What it says last is kept for Open Quickly (#811); shown or used meanwhile, it stays.
          await readPageText(of: tab, in: id)
          guard (lastUse[tab.id] ?? .distantPast) < limit, !tab.isAgentActing, !tab.isOnScreen
          else { return }
          tab.discard()
        }
      }
    }
  }

  private func scheduleSave(_ id: SessionID) {
    guard let browser = browsers[id], browser.isRestored else { return }
    saveTasks[id]?.cancel()
    saveTasks[id] = Task { [weak self, stateStore, saveDelay] in
      try? await Task.sleep(for: saveDelay)
      guard !Task.isCancelled else { return }
      await stateStore.save(browser.persisted, for: id)
      self?.saveTasks[id] = nil
    }
  }

  private func scheduleLogSave(_ id: SessionID) {
    guard let browser = browsers[id], browser.isRestored else { return }
    logSaveTasks[id]?.cancel()
    logSaveTasks[id] = Task { [weak self, logStore, saveDelay] in
      try? await Task.sleep(for: saveDelay)
      guard !Task.isCancelled else { return }
      await logStore.save(browser.actionLog.records, for: id)
      self?.logSaveTasks[id] = nil
    }
  }

  // MARK: - Asking the user

  enum AnswerOutcome {
    case allowed(always: Bool)
    case denied
    case expired

    var isAllowed: Bool {
      if case .allowed = self { return true }
      return false
    }
  }

  public func requests(for id: SessionID) -> [BrowserPermissionRequest] {
    pendingRequests.filter { $0.sessionID == id }
  }

  public func answer(_ request: BrowserPermissionRequest, with answer: BrowserPermissionAnswer) {
    switch answer {
    case .allowOnce:
      resolve(request.id, with: .allowed(always: false))
    case .alwaysAllow:
      if let key = request.grantKey {
        permissions.grant(key)
        grants = permissions.grants
      }
      resolve(request.id, with: .allowed(always: true))
    case .deny:
      resolve(request.id, with: .denied)
    }
  }

  /// - Parameter site: the site the answer is about, as a person reads it: the one decided on,
  ///   which is not always the tab's own address — a blank page a site opened, a frame.
  func ask(
    _ kind: BrowserPermissionRequest.Kind, tab: BrowserTabModel, in id: SessionID,
    grantKey: String?, site: String? = nil
  ) async -> AnswerOutcome {
    let request = BrowserPermissionRequest(
      id: UUID(), sessionID: id, tabID: tab.id, kind: kind,
      site: site ?? tab.origin?.description ?? tab.url.absoluteString, grantKey: grantKey,
      expiresAt: Date().addingTimeInterval(
        TimeInterval(Self.permissionTimeout.components.seconds)),
      caller: BrowserCaller.current)
    pendingRequests.append(request)
    // The session's web view comes forward with the question in it.
    if !(browsers[id]?.isVisible ?? false) { setVisible(true, for: id) }
    let timeout = Task { [weak self] in
      try? await Task.sleep(for: Self.permissionTimeout)
      guard !Task.isCancelled else { return }
      self?.resolve(request.id, with: .expired)
    }
    let outcome = await withCheckedContinuation { continuation in
      answers[request.id] = continuation
    }
    timeout.cancel()
    return outcome
  }

  private func resolve(_ requestID: UUID, with outcome: AnswerOutcome) {
    pendingRequests.removeAll { $0.id == requestID }
    answers.removeValue(forKey: requestID)?.resume(returning: outcome)
  }

  /// What an aside waited for the user on goes with it (#677): unanswered, not refused — a refusal
  /// to read a site would hold for the session's agent too.
  public func cancelAsideRequests(of id: SessionID) {
    for request in pendingRequests where request.sessionID == id && request.caller == .aside {
      resolve(request.id, with: .expired)
    }
  }

  private func cancelRequests(of id: SessionID) {
    for request in pendingRequests where request.sessionID == id {
      resolve(request.id, with: .denied)
    }
  }

  // MARK: - Tools

  /// The tab a tool names, in this session only: an identifier from another session is as unknown
  /// here as one that never existed.
  func target(_ arguments: JSONValue, in browser: SessionBrowser) throws
    -> BrowserTabModel
  {
    if let name = arguments["tab"]?.stringValue, !name.isEmpty {
      guard let tab = browser.tab(named: name) else {
        throw BrowserToolFailure("No tab \(name) in this session's web view: call tabs_list.")
      }
      return tab
    }
    guard let tab = browser.activeTab else {
      throw BrowserToolFailure(
        "This session's web view has no tab. Open one with tab_open.")
    }
    return tab
  }

  /// The tab becomes the agent's until the user acts in it: what its page does later — a download,
  /// another application's address — is the agent's doing, however long after (#241).
  func willAct(on tab: BrowserTabModel) {
    tab.isAgentActing = true
    tab.isAgentDriven = true
    tab.driver = BrowserCaller.current
    touch(tab)
  }

  func didAct(on tab: BrowserTabModel) {
    tab.isAgentActing = false
  }

  func noteAgentOpenedPage(in id: SessionID) {
    if selectedSessionID?() != id {
      browsers[id]?.hasUnseenAgentPage = true
    }
    agentDidOpenPage?(id)
  }
}

/// A tool that could not do what it was asked, and why, as the agent reads it.
public struct BrowserToolFailure: Error, Sendable {
  public let message: String

  public init(_ message: String) {
    self.message = message
  }
}
