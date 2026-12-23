import Foundation
import Observation
import VibeApplication
import VibeBrowser
import VibeDomain
import VibePresentation

/// What the web view's panel shows on Windows and Linux (#506), read from the models as one value:
/// what the Mac's `BrowserPanel` and `BrowserTabSidebar` draw, in words and commands the window
/// lays out.
public struct WebPanelContent: Equatable, Sendable {
  public enum Badge: Equatable, Sendable {
    case local
    case secure
  }

  /// A row of the list of tabs.
  public struct Row: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
      case heading
      case group(isCollapsed: Bool)
      case tab(isActive: Bool, isUnseen: Bool)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let isIndented: Bool
    /// What its menu offers.
    public let menu: [Item]
    /// What a click does.
    public let action: WebPanelAction?
  }

  public struct Item: Equatable, Sendable {
    public let title: String
    public let action: WebPanelAction?
    public let isEnabled: Bool
    public let children: [Item]

    init(
      _ title: String, _ action: WebPanelAction? = nil, isEnabled: Bool = true,
      children: [Item] = []
    ) {
      self.title = title
      self.action = action
      self.isEnabled = isEnabled
      self.children = children
    }
  }

  /// What stands in place of the page: why there is none, and what to do about it.
  public struct Notice: Equatable, Sendable {
    public let title: String
    public let message: String
    /// A command to copy.
    public let command: String?
    public let actions: [Item]
  }

  /// A page asks the user for something: over the page, until it is answered.
  public struct Question: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let deny: String
    public let allow: String
  }

  public var isShown = false
  /// The tab in front, whose page is on screen.
  public var tab: BrowserTabID?
  public var address = ""
  public var badge: Badge?
  public var canGoBack = false
  public var canGoForward = false
  public var isLoading = false
  public var showsTabs = false
  public var tabCount = 0
  public var hasUnseenTabs = false
  public var rows: [Row] = []
  public var more: [Item] = []
  public var notice: Notice?
  public var question: Question?
  /// Counted up each time the address field, or the page, is to take the keyboard.
  public var addressFocus = 0
  public var pageFocus = 0
}

/// A command of the panel.
public enum WebPanelAction: Equatable, Sendable {
  case back, forward, reload, stop, stopRetrying, retry, trustCertificate, look
  case openOutside, newTab, toggleTabs, closeUnpinned
  case activate(BrowserTabID)
  case close(BrowserTabID)
  case reloadTab(BrowserTabID)
  case openTabOutside(BrowserTabID)
  case copyAddress(BrowserTabID)
  case pin(BrowserTabID, Bool)
  case move(BrowserTabID, Int)
  case group(BrowserTabID, BrowserTabGroupID)
  case newGroup(BrowserTabID)
  case ungroupTab(BrowserTabID)
  case collapse(BrowserTabGroupID, Bool)
  case moveGroup(BrowserTabGroupID, Int)
  case dissolve(BrowserTabGroupID)
  case closeGroup(BrowserTabGroupID)
  case editGroup(BrowserTabGroupID)
  case editTicket
  case setTicket(BrowserTabID)
  case removeTicket
  case resetTicket
  case copy(String)
  case download(URL)
}

/// Where the web view goes beside the session, as the Mac decides it (#69).
public enum WebPanelArrangement: Equatable, Sendable {
  case hidden
  case beside
  /// Too narrow for both: they take turns in the same place, and a choice says which one.
  case inTurn(showsWeb: Bool)
}

/// The web view's panel on Windows and Linux (#506): reads the models, and runs its commands.
@MainActor
public final class DesktopWebPanel {
  /// What is being typed, for a group's name or the session's ticket.
  public struct Editing: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
      case group(BrowserTabGroupID)
      case ticket
    }

    /// The session it is typed for: another one may be selected before it is done.
    public let session: SessionID
    public let target: Target
    public let title: String
    public let text: String
  }

  public let model: AppModel
  public let workspace: BrowserWorkspace
  public let engine: DesktopBrowserEngine
  private let hooks: DesktopHooks
  /// Shows the field that edits a group's name or the ticket.
  public var edit: (Editing) -> Void = { _ in /* Wired by the window. */ }

  /// The width the session and the web view share, once the window measured it.
  @MainActor @Observable
  final class Room {
    var width: Double?
  }
  private let room = Room()

  init(
    model: AppModel, workspace: BrowserWorkspace, engine: DesktopBrowserEngine, hooks: DesktopHooks
  ) {
    self.model = model
    self.workspace = workspace
    self.engine = engine
    self.hooks = hooks
    model.layout.keepsSidebar = true
  }

  // MARK: - Where it goes

  public var roomWidth: Double? { room.width }

  /// The room beside the sidebar, which does not fold here as it does on the Mac: what is left is
  /// what the Mac's rule asks about, a window whose sidebar is folded.
  public func roomChanged(to width: Double) {
    guard width.isFinite, width > 0, width != room.width else { return }
    model.layout.windowWidthChanged(to: width)
    room.width = width
  }

  /// Hidden until the room is measured: beside the session at first, it would widen the window.
  public var arrangement: WebPanelArrangement {
    guard room.width != nil, let browser, browser.isVisible else { return .hidden }
    guard model.layout.columns.browser == .alternating else { return .beside }
    return .inTurn(showsWeb: model.layout.showsBrowserWhenAlternating)
  }

  /// The divider between the session and the web view, dragged to resize it.
  public static let handleWidth: Double = 6

  /// The web view's width beside the session: the user's, which gives way before the session's
  /// 560 points, as on the Mac. Whole points: the window rounds the others up, past its edge.
  public var panelWidth: Double {
    let wanted = model.layout.browserWidth
    guard let container = room.width else { return wanted }
    let upper = WorkspaceLayout.browserWidthUpperBound(
      in: container, handle: Self.handleWidth, terminalMinimum: 560)
    return min(wanted, upper).rounded(.down)
  }

  /// The choice between the two, in a room too narrow for both.
  public func show(web showsWeb: Bool) {
    model.layout.setShowsBrowserWhenAlternating(showsWeb)
    if !showsWeb { model.focusSession() }
  }

  /// Open, and not behind the session in a room too narrow for both.
  private func isInFront(_ browser: SessionBrowser) -> Bool {
    browser.isVisible
      && (model.layout.columns.browser != .alternating || model.layout.showsBrowserWhenAlternating)
  }

  private var browser: SessionBrowser? {
    guard model.isWebViewAvailable, let id = model.selectedSessionID else { return nil }
    return workspace.browser(for: id)
  }

  /// The page to put on screen: the tab in front of the session selected, loaded if it was not.
  public func pageOnScreen() -> (any BrowserPage)? {
    guard let browser, isInFront(browser), let tab = browser.activeTab, engine.missing == nil else {
      return nil
    }
    let page = workspace.present(tab)
    return page is MissingPage ? nil : page
  }

  // MARK: - What it shows

  public var content: WebPanelContent {
    guard let browser, isInFront(browser) else { return WebPanelContent() }
    let tab = browser.activeTab
    var content = WebPanelContent()
    content.isShown = true
    content.tab = tab?.id
    content.addressFocus = model.addressBarFocusRequest
    content.pageFocus = model.webViewFocusRequest
    if let tab {
      content.address = tab.isBlank ? "" : tab.url.absoluteString
      content.canGoBack = tab.canGoBack
      content.canGoForward = tab.canGoForward
      content.isLoading = tab.isLoading
      if tab.failure == nil, let origin = tab.origin {
        if origin.isLocal {
          content.badge = .local
        } else if origin.scheme == "https" {
          content.badge = .secure
        }
      }
    }
    content.showsTabs = model.isTabSidebarShown
    content.tabCount = browser.allTabs.count
    content.hasUnseenTabs = !browser.unseenTabIDs.isEmpty
    if content.showsTabs { content.rows = rows(of: browser) }
    content.more = more(browser, tab: tab)
    content.notice = notice(tab)
    content.question = workspace.requests(for: browser.sessionID).first.map(Self.question)
    return content
  }

  private func rows(of browser: SessionBrowser) -> [WebPanelContent.Row] {
    var rows: [WebPanelContent.Row] = []
    let pinned = (browser.ticketTab.map { [$0] } ?? []) + browser.tabs.prefix(browser.pinnedCount)
    if !pinned.isEmpty {
      rows.append(
        WebPanelContent.Row(
          id: "pinned", kind: .heading, title: String(localized: "Pinned", bundle: .module),
          isIndented: false, menu: [], action: nil))
      rows += pinned.map { row($0, in: browser, isIndented: false) }
    }
    for item in browser.sidebarItems {
      switch item {
      case .tab(let id):
        if let tab = browser.tab(id) { rows.append(row(tab, in: browser, isIndented: false)) }
      case .group(let group, let ids):
        rows.append(
          WebPanelContent.Row(
            id: "group-\(group.id.rawValue)", kind: .group(isCollapsed: group.isCollapsed),
            title: Self.name(of: group) + " (\(ids.count))", isIndented: false,
            menu: menu(of: group, in: browser), action: .collapse(group.id, !group.isCollapsed)))
        if !group.isCollapsed {
          rows += ids.compactMap(browser.tab).map { row($0, in: browser, isIndented: true) }
        }
      }
    }
    return rows
  }

  private func row(_ tab: BrowserTabModel, in browser: SessionBrowser, isIndented: Bool)
    -> WebPanelContent.Row
  {
    WebPanelContent.Row(
      id: "tab-\(tab.id.rawValue)",
      kind: .tab(
        isActive: browser.activeTab?.id == tab.id,
        isUnseen: browser.unseenTabIDs.contains(tab.id)),
      title: tab.isBlank ? String(localized: "New Tab", bundle: .module) : tab.displayTitle,
      isIndented: isIndented, menu: menu(of: tab, in: browser), action: .activate(tab.id))
  }

  static func name(of group: BrowserTabGroup) -> String {
    guard group.name.isEmpty else { return group.name }
    return String(
      localized: "Group \(group.number)", bundle: .module,
      comment: "A group of web tabs not named yet: its number in the session.")
  }

  private func menu(of tab: BrowserTabModel, in browser: SessionBrowser)
    -> [WebPanelContent.Item]
  {
    typealias Item = WebPanelContent.Item
    let id = tab.id
    var items = [
      Item(String(localized: "Reload", bundle: .module), .reloadTab(id)),
      Item(
        String(localized: "Open in Browser", bundle: .module), .openTabOutside(id),
        isEnabled: opensOutside(tab.url)),
      Item(String(localized: "Copy Address", bundle: .module), .copyAddress(id)),
    ]
    guard !tab.isPinnedTicket else { return items }
    items.append(Item(String(localized: "Set as Ticket", bundle: .module), .setTicket(id)))
    items.append(
      tab.isPinned
        ? Item(String(localized: "Unpin Tab", bundle: .module), .pin(id, false))
        : Item(String(localized: "Pin Tab", bundle: .module), .pin(id, true)))
    var places = browser.groups.filter { $0.id != tab.groupID }.map {
      Item(Self.name(of: $0), .group(id, $0.id))
    }
    places.append(Item(String(localized: "New Group", bundle: .module), .newGroup(id)))
    items.append(
      Item(
        String(
          localized: "Move To", bundle: .module, comment: "A submenu of a web tab: its group."),
        children: places))
    if tab.groupID != nil {
      items.append(
        Item(String(localized: "Remove from Group", bundle: .module), .ungroupTab(id)))
    }
    items += [
      Item(
        String(localized: "Move Up", bundle: .module), .move(id, -1),
        isEnabled: browser.canMoveTab(id, by: -1)),
      Item(
        String(localized: "Move Down", bundle: .module), .move(id, 1),
        isEnabled: browser.canMoveTab(id, by: 1)),
      Item(String(localized: "Close Tab", bundle: .module), .close(id)),
    ]
    return items
  }

  private func menu(of group: BrowserTabGroup, in browser: SessionBrowser)
    -> [WebPanelContent.Item]
  {
    typealias Item = WebPanelContent.Item
    return [
      Item(String(localized: "Rename…", bundle: .module), .editGroup(group.id)),
      Item(
        group.isCollapsed
          ? String(localized: "Expand", bundle: .module)
          : String(localized: "Collapse", bundle: .module),
        .collapse(group.id, !group.isCollapsed)),
      Item(
        String(localized: "Move Up", bundle: .module), .moveGroup(group.id, -1),
        isEnabled: browser.canMoveGroup(group.id, by: -1)),
      Item(
        String(localized: "Move Down", bundle: .module), .moveGroup(group.id, 1),
        isEnabled: browser.canMoveGroup(group.id, by: 1)),
      Item(
        String(
          localized: "Ungroup", bundle: .module,
          comment: "Dissolves a group of web tabs; its tabs stay."), .dissolve(group.id)),
      Item(String(localized: "Close Group", bundle: .module), .closeGroup(group.id)),
    ]
  }

  private func more(_ browser: SessionBrowser, tab: BrowserTabModel?) -> [WebPanelContent.Item] {
    typealias Item = WebPanelContent.Item
    var items: [Item] = []
    if let tab {
      items.append(
        Item(
          String(localized: "Open in Browser", bundle: .module), .openOutside,
          isEnabled: opensOutside(tab.url)))
      items.append(Item(String(localized: "Copy Address", bundle: .module), .copyAddress(tab.id)))
    }
    items.append(
      Item(
        String(localized: "Close Unpinned Tabs", bundle: .module), .closeUnpinned,
        isEnabled: browser.tabs.count != browser.pinnedCount))
    if let tab, !tab.isPinnedTicket {
      items.append(Item(String(localized: "Set as Ticket", bundle: .module), .setTicket(tab.id)))
    }
    items.append(Item(String(localized: "Change Ticket…", bundle: .module), .editTicket))
    if let ticket = browser.ticket {
      items.append(Item(String(localized: "Remove Ticket", bundle: .module), .removeTicket))
      if ticket.origin != .branch {
        items.append(
          Item(String(localized: "Use the Branch's Ticket", bundle: .module), .resetTicket))
      }
    } else if model.selectedSession?.ticket != nil {
      items.append(
        Item(String(localized: "Use the Branch's Ticket", bundle: .module), .resetTicket))
    }
    return items
  }

  /// A file of this computer is not offered: `HookOpener` does not hand it to the browser.
  private func opensOutside(_ url: URL) -> Bool {
    model.opensOutside(url) && !url.isFileURL
  }

  // MARK: - In place of the page

  private func notice(_ tab: BrowserTabModel?) -> WebPanelContent.Notice? {
    typealias Item = WebPanelContent.Item
    let tryAgain = String(localized: "Try Again", bundle: .module)
    switch engine.missing?.component {
    case .webView2(let download):
      return WebPanelContent.Notice(
        title: String(localized: "WebView2 is not installed", bundle: .module),
        message: String(
          localized:
            "The web view needs Microsoft Edge WebView2. Install it, then try again.",
          bundle: .module),
        command: nil,
        actions: [
          Item(String(localized: "Get WebView2", bundle: .module), .download(download)),
          Item(tryAgain, .look),
        ])
    case .webKitGTK(let command):
      return WebPanelContent.Notice(
        title: String(localized: "WebKitGTK is not installed", bundle: .module),
        message: String(
          localized:
            "The web view needs WebKitGTK 6.0. Install it with this command, then try again.",
          bundle: .module),
        command: command,
        actions: [
          Item(String(localized: "Copy Command", bundle: .module), .copy(command)),
          Item(tryAgain, .look),
        ])
    case nil:
      break
    }
    guard let tab else {
      return WebPanelContent.Notice(
        title: String(localized: "No page open", bundle: .module),
        message: String(localized: "Type an address above.", bundle: .module), command: nil,
        actions: [Item(String(localized: "Set Ticket…", bundle: .module), .editTicket)])
    }
    if let failure = tab.failure { return notice(failure, of: tab) }
    if tab.hasCrashed {
      return WebPanelContent.Notice(
        title: String(localized: "This page crashed", bundle: .module),
        message: String(
          localized:
            "Its web content process stopped. Other tabs and the terminal were not affected.",
          bundle: .module),
        command: nil, actions: [Item(String(localized: "Reload", bundle: .module), .retry)])
    }
    return nil
  }

  private func notice(_ failure: BrowserLoadFailure, of tab: BrowserTabModel)
    -> WebPanelContent.Notice
  {
    typealias Item = WebPanelContent.Item
    var actions = [Item(String(localized: "Try Again", bundle: .module), .retry)]
    if opensOutside(tab.url) {
      actions.append(Item(String(localized: "Open in Browser", bundle: .module), .openOutside))
    }
    switch failure {
    case .serverNotStarted(let origin):
      var actions = [Item(String(localized: "Retry Now", bundle: .module), .retry)]
      if tab.isRetrying {
        actions.append(Item(String(localized: "Stop Retrying", bundle: .module), .stopRetrying))
      }
      return WebPanelContent.Notice(
        title: String(localized: "Nothing is listening on \(origin) yet", bundle: .module),
        message: tab.isRetrying
          ? String(
            localized:
              "The development server may still be starting. Retrying every 2 seconds — attempt \(tab.retryAttempt + 1).",
            bundle: .module)
          : String(localized: "The development server may still be starting.", bundle: .module),
        command: nil, actions: actions)
    case .offline(let host):
      return WebPanelContent.Notice(
        title: String(localized: "Can’t reach \(host)", bundle: .module),
        message: String(localized: "You appear to be offline.", bundle: .module), command: nil,
        actions: actions)
    case .unreachable(let host, let reason):
      return WebPanelContent.Notice(
        title: String(localized: "Can’t reach \(host)", bundle: .module), message: reason,
        command: nil, actions: actions)
    case .insecure(let host, let isLocal):
      return WebPanelContent.Notice(
        title: String(localized: "The certificate of \(host) is not trusted", bundle: .module),
        message: isLocal
          ? String(
            localized:
              "A development server often signs its own certificate. Continue only if it is yours.",
            bundle: .module)
          : String(localized: "The page was not loaded.", bundle: .module),
        command: nil,
        actions: isLocal
          ? [Item(String(localized: "Continue Anyway", bundle: .module), .trustCertificate)] : [])
    case .other(let reason):
      return WebPanelContent.Notice(
        title: String(localized: "The page could not be loaded", bundle: .module),
        message: reason, command: nil, actions: actions)
    }
  }

  // MARK: - What a page asks

  static func question(_ request: BrowserPermissionRequest) -> WebPanelContent.Question {
    WebPanelContent.Question(
      id: request.id, text: text(of: request), deny: String(localized: "Deny", bundle: .module),
      allow: String(localized: "Allow Once", bundle: .module))
  }

  private static func text(of request: BrowserPermissionRequest) -> String {
    switch request.kind {
    case .effect(.capture(.microphone, let site, _)):
      return String(localized: "\(site) wants to use the microphone.", bundle: .module)
    case .effect(.capture(.camera, let site, _)):
      return String(localized: "\(site) wants to use the camera.", bundle: .module)
    case .effect(.capture(.cameraAndMicrophone, let site, _)):
      return String(
        localized: "\(site) wants to use the camera and the microphone.", bundle: .module)
    case .effect(.microphone(let site)):
      return String(
        localized: "The agent’s page on \(site) wants to use the microphone.", bundle: .module)
    case .effect(.download(let filename)):
      return String(localized: "The agent’s action downloads “\(filename)”.", bundle: .module)
    case .effect(.externalApplication(let url)):
      let scheme = url.scheme ?? ""
      return String(
        localized: "The agent’s action opens \(scheme) in another application.",
        bundle: .module)
    case .effect(.pageApplication(let url, let site)):
      let scheme = url.scheme ?? ""
      return String(
        localized: "\(site) wants to open \(scheme) in another application.",
        bundle: .module)
    case .effect(.networkAddress(let url)):
      let address = url.host.map { "\(url.scheme ?? "")://\($0)" } ?? (url.scheme ?? "")
      return String(
        localized:
          "The page opens \(address) in another application, which connects to another computer.",
        bundle: .module)
    case .act, .read:
      // An agent's tools are not there yet (#507): nothing asks these.
      return request.site
    }
  }

  // MARK: - What it does

  public func answer(_ id: UUID, allowing: Bool) {
    guard let request = workspace.pendingRequests.first(where: { $0.id == id }) else { return }
    workspace.answer(request, with: allowing ? .allowOnce : .deny)
  }

  public func go(to text: String) {
    model.navigateWebTab(to: text)
  }

  public func finish(_ editing: Editing, with text: String) {
    switch editing.target {
    case .group(let id):
      workspace.browser(for: editing.session).renameGroup(id, to: text)
    case .ticket:
      Task { await model.setTicket(text, for: editing.session) }
    }
  }

  public func perform(_ action: WebPanelAction) {
    guard let browser else { return }
    let tab = browser.activeTab
    switch action {
    case .back: tab?.goBack()
    case .forward: tab?.goForward()
    case .reload, .retry: tab?.reload()
    case .stop: tab?.stopLoading()
    case .stopRetrying: tab?.stopRetrying()
    case .trustCertificate: tab?.acceptInsecureCertificate()
    case .look: look()
    case .openOutside: if let tab { model.openOutside(tab.url) }
    case .newTab: model.newWebTab()
    case .toggleTabs:
      model.toggleTabSidebar()
      if model.isTabSidebarShown { browser.markTabsSeen() }
    case .closeUnpinned: workspace.closeUnpinnedTabs(in: browser.sessionID)
    case .copy(let text): hooks.copy(text)
    case .download(let url):
      // Opens outside: `DesktopWebViewMissing.webView2`, a constant https address of Microsoft's.
      hooks.openURL(url)
    case .removeTicket: Task { await model.setTicket("", for: browser.sessionID) }
    case .resetTicket: Task { await model.resetTicket(for: browser.sessionID) }
    case .editTicket:
      edit(
        Editing(
          session: browser.sessionID, target: .ticket,
          title: String(localized: "Ticket address or #number", bundle: .module),
          text: browser.ticket?.url.absoluteString ?? ""))
    default: performOnList(action, in: browser)
    }
  }

  private func performOnList(_ action: WebPanelAction, in browser: SessionBrowser) {
    switch action {
    case .activate(let id): browser.activate(id)
    case .close(let id): workspace.close(id, in: browser.sessionID)
    case .reloadTab(let id): browser.tab(id)?.reload()
    case .openTabOutside(let id): if let tab = browser.tab(id) { model.openOutside(tab.url) }
    case .copyAddress(let id): if let tab = browser.tab(id) { hooks.copy(tab.url.absoluteString) }
    case .pin(let id, let isPinned): browser.setPinned(id, isPinned)
    case .move(let id, let offset): browser.moveTab(id, by: offset)
    case .group(let id, let group): browser.move(id, to: .group(group, .end))
    case .newGroup(let id): browser.newGroup(with: id)
    case .ungroupTab(let id): browser.removeFromGroup(id)
    case .collapse(let id, let isCollapsed): browser.setCollapsed(id, isCollapsed)
    case .moveGroup(let id, let offset): browser.moveGroup(id, by: offset)
    case .dissolve(let id): browser.dissolveGroup(id)
    case .closeGroup(let id): workspace.closeGroup(id, in: browser.sessionID)
    case .editGroup(let id):
      guard let group = browser.groups.first(where: { $0.id == id }) else { return }
      edit(
        Editing(
          session: browser.sessionID, target: .group(id),
          title: String(localized: "Group Name", bundle: .module),
          text: group.name))
    case .setTicket(let id):
      guard let tab = browser.tab(id) else { return }
      Task { await model.setTicket(tab.url.absoluteString, for: browser.sessionID) }
    default: break
    }
  }

  /// The component was installed meanwhile: the pages opened without it are made again.
  private func look() {
    guard engine.start() != nil else { return }
    workspace.remakePages(where: { $0 is MissingPage })
  }

  // MARK: - The words of its buttons

  public enum Label: Sendable {
    case back, forward, reload, stop, address, openOutside, newTab, showTabs, hideTabs, more
    case cancel, save, local, secure, webView, mainView, session, web
  }

  public static func label(_ label: Label) -> String {
    switch label {
    case .back: String(localized: "Back", bundle: .module)
    case .forward: String(localized: "Forward", bundle: .module)
    case .reload: String(localized: "Reload", bundle: .module)
    case .stop: String(localized: "Stop", bundle: .module)
    case .address: String(localized: "Enter an address or #ticket", bundle: .module)
    case .openOutside: String(localized: "Open in Browser", bundle: .module)
    case .newTab: String(localized: "New Tab", bundle: .module)
    case .showTabs: String(localized: "Show Tabs", bundle: .module)
    case .hideTabs: String(localized: "Hide Tabs", bundle: .module)
    case .more: String(localized: "More", bundle: .module)
    case .cancel: String(localized: "Cancel", bundle: .module)
    case .save: String(localized: "Save", bundle: .module)
    case .local: String(localized: "LOCAL", bundle: .module)
    case .secure: String(localized: "Secure connection", bundle: .module)
    case .webView: String(localized: "Web view", bundle: .module)
    case .mainView: String(localized: "Main View", bundle: .module)
    case .session: String(localized: "Session", bundle: .module)
    case .web: String(localized: "Web", bundle: .module)
    }
  }
}
