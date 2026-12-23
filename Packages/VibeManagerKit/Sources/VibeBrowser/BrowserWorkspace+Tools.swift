import Foundation
import VibeApplication
import VibeDomain

#if os(macOS)
  import VibeDevices
#endif

// The tools of the web view (#69), over the engine's page: the same on the Mac, Windows and Linux
// (#507).
extension BrowserWorkspace: BrowserToolRunning {
  static let defaultReadLimit = 20_000
  static let maximumReadLimit = 100_000
  static let evaluateLimit = 20_000

  public func run(tool name: String, arguments: JSONValue, session id: SessionID) async
    -> BrowserToolResult
  {
    guard let tool = BrowserToolCatalog.tool(named: name) else {
      return .error("Unknown tool \(name).")
    }
    let browser = await restoredBrowser(for: id)
    do {
      switch name {
      case "tabs_list":
        let result = listTabs(browser)
        record(
          tool, in: browser, tab: nil, target: "\(browser.allTabs.count) tabs", decision: .automatic
        )
        return result
      case "tab_open":
        return try await openTab(arguments, browser: browser, tool: tool)
      #if os(macOS)
        case "devices_list":
          let listing = await DeviceCatalog.listing()
          let list = JSONValue.array(
            listing.devices.map { ["id": .string($0.id), "name": .string($0.name)] }
          ).jsonText
          let pending =
            listing.isDiscoveringSimulators
            ? [
              "Simulator discovery is still running; call devices_list again for the updated list."
            ]
            : []
          return .text(([list] + Self.phoneNotes(listing) + pending).joined(separator: "\n"))
        case "device_open":
          let id = arguments["device"]?.stringValue ?? ""
          guard let device = await DeviceCatalog.device(id: id),
            let url = DeviceCatalog.url(of: id)
          else {
            throw BrowserToolFailure("\(id) is not running: see devices_list, or boot it first.")
          }
          let tab = open(url, in: browser.sessionID, openedBy: .agent, activate: true)
          tab.nameDevice(device.name)
          noteAgentOpenedPage(in: browser.sessionID)
          record(tool, in: browser, tab: tab, target: id, decision: .automatic)
          return .text("\(device.name) is in tab \(tab.id), in front.")
      #endif
      default:
        let tab = try target(arguments, in: browser)
        return try await run(tool, on: tab, arguments: arguments, browser: browser)
      }
    } catch let failure as BrowserToolFailure {
      record(tool, in: browser, tab: nil, target: "", decision: .automatic, succeeded: false)
      return .error(failure.message)
    } catch {
      record(tool, in: browser, tab: nil, target: "", decision: .automatic, succeeded: false)
      return .error(Self.describe(error))
    }
  }

  private func run(
    _ tool: BrowserToolCatalog.Tool, on tab: BrowserTabModel, arguments: JSONValue,
    browser: SessionBrowser
  ) async throws -> BrowserToolResult {
    // A device's tab holds no page: its web view would be read blank, after asking the user,
    // and would fail to load the device's address or put a page in its place.
    if tab.deviceUDID != nil,
      tool.name.hasPrefix("page_") || tool.name == "tab_navigate" || tool.name == "tab_reload"
    {
      throw BrowserToolFailure(
        "Tab \(tab.id) shows a device, not a page: \(tool.name) does not work on it."
          + " Open an address in a new tab with tab_open.")
    }
    switch tool.name {
    case "tab_navigate":
      let url = try Self.address(arguments["url"]?.stringValue)
      guard !tab.isPinnedTicket else {
        throw BrowserToolFailure(
          "The ticket's tab stays on the ticket: open the address in a new tab with tab_open.")
      }
      // A page away from this Mac is never loaded out of sight (#239): the tab comes to the front
      // before it leaves, whatever address it ends on.
      let wasInFront = browser.activeTab?.id == tab.id
      if Self.isRemote(url) { bringForward(tab, in: browser.sessionID) }
      willAct(on: tab)
      defer { didAct(on: tab) }
      tab.ensurePage()
      tab.load(url)
      await tab.waitUntilSettled(timeout: Self.loadTimeout)
      record(
        tool, in: browser, tab: tab, target: url.absoluteString, decision: .automatic,
        succeeded: tab.failure == nil)
      return status(
        of: tab, in: browser, given: url,
        broughtForward: !wasInFront && browser.activeTab?.id == tab.id)
    case "tab_reload":
      willAct(on: tab)
      defer { didAct(on: tab) }
      if tab.isLoaded {
        tab.reload(ignoringCache: arguments["ignoreCache"]?.boolValue ?? false)
      } else {
        tab.ensurePage()
      }
      await tab.waitUntilSettled(timeout: Self.loadTimeout)
      record(
        tool, in: browser, tab: tab, target: "", decision: .automatic,
        succeeded: tab.failure == nil)
      return status(of: tab, in: browser)
    case "tab_activate":
      browser.activate(tab.id, byUser: false)
      if tab.deviceUDID == nil { tab.ensurePage() }
      record(tool, in: browser, tab: tab, target: tab.displayTitle, decision: .automatic)
      return .text("Tab \(tab.id) is in front.")
    case "tab_close":
      guard !tab.isPinnedTicket else {
        throw BrowserToolFailure("The ticket's tab is pinned and cannot be closed.")
      }
      close(tab.id, in: browser.sessionID)
      record(tool, in: browser, tab: tab, target: tab.displayTitle, decision: .automatic)
      return .text("Tab \(tab.id) is closed.")
    case "page_read":
      let page = try await ready(tab)
      let read = try await mayRead(tool, tab, page: page, browser: browser)
      let limit = min(
        max(arguments["maxChars"]?.intValue ?? Self.defaultReadLimit, 1_000), Self.maximumReadLimit)
      let mode = arguments["mode"]?.stringValue == "text" ? "text" : "snapshot"
      // The page is asked for its origin in the same turn as the read: the web process may have
      // committed a navigation the application has not heard of yet.
      let text = try await page.callAgent(
        "if (expected !== null && (expected === 'file:' ? location.protocol !== 'file:' : location.origin !== expected)) { throw new Error('The page changed before it could be read: nothing was read.'); } return window.__vibeAgent.\(mode)(limit);",
        arguments: ["limit": limit, "expected": Self.expectedInPage(read.origin) ?? NSNull()])
      try stillOn(read, tab)
      record(tool, in: browser, tab: tab, target: mode, decision: read.decision)
      return .text((text as? String) ?? "")
    case "page_screenshot":
      let page = try await ready(tab)
      let read = try await mayRead(tool, tab, page: page, browser: browser)
      // What frames of other sites show is captured too: each site is asked like the page's.
      try await mayCaptureFrames(of: tab, page: page, browser: browser, tool: tool)
      try stillOn(read, tab)
      let png = try await page.capture()
      try stillOn(read, tab)
      record(tool, in: browser, tab: tab, target: "", decision: read.decision)
      return BrowserToolResult(content: [.image(png, mimeType: "image/png")])
    case "page_console":
      // A page that failed to load still has a console worth reading: it says why.
      let page = tab.isLoaded ? tab.ensurePage() : try await ready(tab)
      let read = try await mayRead(
        tool, tab, page: page, browser: browser, evenWhileLoading: true)
      try stillOn(read, tab)
      let minimum =
        arguments["level"]?.stringValue.flatMap(BrowserConsoleEntry.Level.init) ?? .debug
      let limit = min(max(arguments["limit"]?.intValue ?? 200, 1), 200)
      let entries = tab.console.entries.filter { $0.level >= minimum }.suffix(limit)
      record(
        tool, in: browser, tab: tab, target: "\(entries.count) messages", decision: read.decision)
      guard !entries.isEmpty else { return .text("The console is empty since the page loaded.") }
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withTime, .withColonSeparatorInTime]
      return .text(
        entries.map { "[\(formatter.string(from: $0.date))] \($0.level.rawValue): \($0.text)" }
          .joined(separator: "\n"))
    case "page_click", "page_fill", "page_evaluate":
      return try await act(tool, on: tab, arguments: arguments, browser: browser)
    default:
      throw BrowserToolFailure("Unknown tool \(tool.name).")
    }
  }

  // MARK: - Acting

  private func act(
    _ tool: BrowserToolCatalog.Tool, on tab: BrowserTabModel, arguments: JSONValue,
    browser: SessionBrowser
  ) async throws -> BrowserToolResult {
    let page = try await ready(tab)
    // What may be done is decided on the document the page holds, never on where a navigation is
    // heading: until it commits, the page is still the previous site's, with its cookies.
    guard !tab.isLoading, let committed = tab.committedURL else {
      throw BrowserToolFailure(
        "The page is still loading: nothing was done. Wait for it with page_read, then try again.")
    }
    // A blank page a site opened holds that site's origin, and reaches its opener: acting there is
    // acting as the user on that site. The page is asked which origin it has.
    var reported: String?
    if BrowserOrigin(url: committed) == nil {
      reported =
        try await page.callAgent(
          "return location.origin;", arguments: [:]) as? String
    }
    let policyURL = Self.policyURL(committed: committed, reportedOrigin: reported)
    let site = BrowserOrigin(url: policyURL)
    let target = Self.elementTarget(arguments)
    var description = ""
    var value: String?
    switch tool.name {
    case "page_evaluate":
      guard let script = arguments["script"]?.stringValue, !script.isEmpty else {
        throw BrowserToolFailure("page_evaluate needs a script.")
      }
      description = BrowserActionLog.shortened(script, to: BrowserActionLog.scriptLimit)
    default:
      guard !target.isEmpty else {
        throw BrowserToolFailure("Name the element with ref or selector.")
      }
      let inspected = try await page.callAgent(
        "return window.__vibeAgent.inspect(target);", arguments: ["target": target])
      let fields = inspected as? [String: Any]
      description = fields?["description"] as? String ?? "element"
      if tool.name == "page_fill" {
        guard let typed = arguments["value"]?.stringValue else {
          throw BrowserToolFailure("page_fill needs a value.")
        }
        value = BrowserActionLog.recordedValue(
          typed, isSensitive: fields?["sensitive"] as? Bool ?? false)
      }
    }

    let decision: BrowserActionRecord.Decision
    switch BrowserActionPolicy.decide(.act, url: policyURL, grants: permissions.grants) {
    case .allow:
      let isLocal = site?.isLocal ?? true
      decision = isLocal ? .automatic : .always
    case .deny(let reason):
      throw BrowserToolFailure(reason)
    case .ask:
      tab.isAgentActing = true
      let outcome = await ask(
        .act(tool: tool.name, target: description, value: value), tab: tab,
        in: browser.sessionID, grantKey: site?.grantKey, site: site?.description)
      tab.isAgentActing = false
      switch outcome {
      case .allowed(let always):
        decision = always ? .always : .confirmed
      case .denied:
        record(
          tool, in: browser, tab: tab, target: Self.trace(description, value), decision: .denied,
          succeeded: false)
        return .error(
          "The user refused: nothing was done on \(site?.description ?? "the page").")
      case .expired:
        record(
          tool, in: browser, tab: tab, target: Self.trace(description, value), decision: .expired,
          succeeded: false)
        return .error(
          "Nobody answered within two minutes: nothing was done. Ask the user, then try again.")
      }
    }

    // What was allowed was this site. A page that moved meanwhile — while the question was on
    // screen, or since the element was looked up — is not acted on.
    guard !tab.isLoading,
      tab.committedURL.flatMap(BrowserOrigin.init(url:)) == BrowserOrigin(url: committed)
    else {
      record(
        tool, in: browser, tab: tab, target: Self.trace(description, value), decision: decision,
        succeeded: false)
      throw BrowserToolFailure(
        "The page changed before the action could run: nothing was done. Read it again.")
    }
    willAct(on: tab)
    defer { didAct(on: tab) }
    let before = tab.url
    do {
      // Checked once more inside the page, in the same turn as the action: the web process may
      // have committed a navigation the application has not heard of yet.
      let expected: Any = site.flatMap(Self.scriptOrigin) ?? NSNull()
      let check =
        "if (expected !== null && location.origin !== expected) { throw new Error('The page changed before the action could run: nothing was done.'); } "
      let result: BrowserToolResult
      switch tool.name {
      case "page_click":
        let clicked = try await page.callAgent(
          check + "return window.__vibeAgent.click(target);",
          arguments: ["target": target, "expected": expected])
        try? await Task.sleep(for: .milliseconds(300))
        await tab.waitUntilSettled(timeout: .seconds(5))
        let moved =
          tab.url != before ? " The page went to \(shownAddress(of: tab, in: browser))." : ""
        result = .text("Clicked \((clicked as? String) ?? description).\(moved)")
      case "page_fill":
        let filled = try await page.callAgent(
          check + "return window.__vibeAgent.fill(target, value, submit);",
          arguments: [
            "target": target, "value": arguments["value"]?.stringValue ?? "",
            "submit": arguments["submit"]?.boolValue ?? false, "expected": expected,
          ])
        let name = ((filled as? [String: Any])?["description"] as? String) ?? description
        if arguments["submit"]?.boolValue == true {
          await tab.waitUntilSettled(timeout: .seconds(5))
        }
        result = .text("Filled \(name).")
      default:
        let script = arguments["script"]?.stringValue ?? ""
        // The script runs in the page's own world, as it is: checked just before it.
        _ = try await page.callAgent(check + "return true;", arguments: ["expected": expected])
        let value = try await Self.evaluate(script, in: page)
        let text = JSONValue(any: value).jsonText
        result = .text(
          text.count > Self.evaluateLimit
            ? String(text.prefix(Self.evaluateLimit)) + "\n[truncated]" : text)
      }
      record(
        tool, in: browser, tab: tab, target: Self.trace(description, value), decision: decision)
      return result
    } catch {
      record(
        tool, in: browser, tab: tab, target: Self.trace(description, value), decision: decision,
        succeeded: false)
      throw BrowserToolFailure(Self.describe(error))
    }
  }

  #if os(macOS)
    /// For devices_list: why a phone the user may expect is not in the list (#526).
    static func phoneNotes(_ listing: DeviceCatalog.Listing) -> [String] {
      guard listing.hasADB else {
        return [
          "Android phones need adb: install Android Studio, or brew install --cask android-platform-tools."
        ]
      }
      return listing.unavailablePhones.map { phone in
        switch phone.problem {
        case .unauthorized:
          "\(phone.serial) is unauthorized: the user must accept USB debugging on the phone."
        case .offline: "\(phone.serial) is offline: the user must plug its cable in again."
        }
      }
    }
  #endif

  /// The address an action is decided on: the document's own, or — for a page without an origin
  /// of its own, as a blank page a site opened — the web origin the page says it has.
  static func policyURL(committed: URL, reportedOrigin: String?) -> URL {
    guard BrowserOrigin(url: committed) == nil, let reportedOrigin,
      let url = URL(string: reportedOrigin), let origin = BrowserOrigin(url: url),
      scriptOrigin(origin) != nil
    else { return committed }
    return url
  }

  /// `location.origin` as a page reports it for an origin: no default port, IPv6 in brackets. `nil`
  /// for local files, whose origin a page reports as opaque.
  static func scriptOrigin(_ origin: BrowserOrigin) -> String? {
    guard origin.scheme == "http" || origin.scheme == "https" else { return nil }
    let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
    let defaultPort = origin.scheme == "http" ? 80 : 443
    guard let port = origin.port, port != defaultPort else { return "\(origin.scheme)://\(host)" }
    return "\(origin.scheme)://\(host):\(port)"
  }

  /// An expression is evaluated as it is; what does not parse as one — a body with `return` or
  /// `await` — runs as an async function. A syntax error is raised before anything runs, so the
  /// script never runs twice.
  static func evaluate(_ script: String, in page: any BrowserPage) async throws -> Any? {
    do {
      return try await page.evaluate(script, in: .page)
    } catch let failure as BrowserScriptFailure where failure.isSyntaxError {
      return try await page.call(script, arguments: [:], in: .page)
    }
  }

  // MARK: - Opening

  private func openTab(
    _ arguments: JSONValue, browser: SessionBrowser, tool: BrowserToolCatalog.Tool
  ) async throws -> BrowserToolResult {
    let url = try Self.address(arguments["url"]?.stringValue)
    let asked = arguments["activate"]?.boolValue ?? true
    // A page away from this Mac is never opened out of sight (#239): the user sees what the agent
    // loads with their cookies. A preview on this Mac may still wait behind.
    let tab = open(
      url, in: browser.sessionID, openedBy: .agent, activate: asked || Self.isRemote(url))
    tab.driver = BrowserCaller.current
    if BrowserCaller.current == .aside { browser.gatherInAsideGroup(tab.id, name: asideGroupName) }
    tab.ensurePage()
    noteAgentOpenedPage(in: browser.sessionID)
    willAct(on: tab)
    defer { didAct(on: tab) }
    await tab.waitUntilSettled(timeout: Self.loadTimeout)
    record(
      tool, in: browser, tab: tab, target: url.absoluteString, decision: .automatic,
      succeeded: tab.failure == nil)
    return status(
      of: tab, in: browser, given: url, broughtForward: !asked && browser.activeTab?.id == tab.id)
  }

  /// An address an agent typed: `localhost:5173` is taken for `http://localhost:5173`. Only what
  /// the web view shows is accepted.
  static func address(_ text: String?) throws -> URL {
    guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
      throw BrowserToolFailure("Give an address with url.")
    }
    #if os(Windows)
      if let file = try windowsFile(text) { return file }
    #endif
    if text.hasPrefix("/") { text = "file://" + text }
    // `mailto:x` has a scheme; `localhost:5173` has a port.
    let hasScheme =
      text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:(?![0-9])"#, options: .regularExpression) != nil
    if !hasScheme { text = "http://" + text }
    guard let url = URL(string: text), url.scheme != nil else {
      throw BrowserToolFailure("\(text) is not an address.")
    }
    switch BrowserActionPolicy.decideNavigation(to: url) {
    case .allow: return url
    case .deny(let reason): throw BrowserToolFailure(reason)
    case .ask:
      throw BrowserToolFailure(
        "Only http, https and file addresses open in the web view; \(url.scheme ?? "") is not one.")
    }
  }

  #if os(Windows)
    /// `C:\site\index.html` as a file's address. A file of another computer, `\\server\share`,
    /// is refused: opening it would sign in there as the user.
    private static func windowsFile(_ text: String) throws -> URL? {
      let elsewhere = BrowserToolFailure("Only the files of this computer open in the web view.")
      if text.hasPrefix(#"\\"#) || text.hasPrefix("//") { throw elsewhere }
      if text.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil {
        return URL(fileURLWithPath: text)
      }
      guard text.lowercased().hasPrefix("file:") else { return nil }
      guard let url = URL(string: text), !url.isFileElsewhere else { throw elsewhere }
      return nil
    }
  #endif

  // MARK: - Reporting

  private func listTabs(_ browser: SessionBrowser) -> BrowserToolResult {
    let active = browser.activeTab?.id
    let tabs: [JSONValue] = browser.allTabs.map { tab in
      let shown = presented(tab, in: browser)
      return [
        "id": .string(tab.id.description),
        "title": .string(shown.title),
        "url": .string(shown.url),
        "readable": .bool(shown.isReadable),
        "active": .bool(tab.id == active),
        "pinned": .bool(tab.isPinnedTicket),
        "loaded": .bool(tab.isLoaded),
        "loading": .bool(tab.isLoading),
        "openedBy": .string(tab.isPinnedTicket ? "ticket" : tab.openedBy.rawValue),
        // The user's group in the sidebar (#648), in the order the user sees: never the agent's to
        // change.
        "group": browser.group(of: tab.id).map { group in
          .object(["name": .string(group.displayName)])
        } ?? .null,
        "error": tab.failure.map { .string($0.agentDescription) } ?? .null,
      ]
    }
    return .text(JSONValue.array(tabs).jsonText)
  }

  /// A tab as the agent may see it (#239): its title and its whole address only when the site
  /// it holds now — and the one it is heading to — may be read; else no title, and the address cut
  /// to its site, unless it is the very address the agent gave in this call. Decided on where the
  /// tab is, never on how it got there: a redirection, a navigation of the user's, a pop-up.
  func presented(_ tab: BrowserTabModel, in browser: SessionBrowser, given: URL? = nil)
    -> (url: String, title: String, isReadable: Bool)
  {
    // A device's tab, which device_open names, holds nothing of the user's web: the agent finds
    // it again by its address.
    if tab.deviceUDID != nil { return (tab.url.absoluteString, tab.displayTitle, false) }
    let isReadable =
      mayRead(tab.committedURL ?? tab.url, in: browser) && mayRead(tab.url, in: browser)
    guard !isReadable else { return (tab.url.absoluteString, tab.displayTitle, true) }
    let url = tab.url == given ? tab.url.absoluteString : Self.siteAddress(tab.url)
    return (url, "", false)
  }

  func shownAddress(of tab: BrowserTabModel, in browser: SessionBrowser) -> String {
    presented(tab, in: browser).url
  }

  private func status(
    of tab: BrowserTabModel, in browser: SessionBrowser, given: URL? = nil,
    broughtForward: Bool = false
  ) -> BrowserToolResult {
    let shown = presented(tab, in: browser, given: given)
    var fields: [String: JSONValue] = [
      "id": .string(tab.id.description),
      "title": .string(shown.title),
      "url": .string(shown.url),
      "loading": .bool(tab.isLoading),
    ]
    // A device's title is shown, and page_read refuses its tab: nothing is withheld.
    if !shown.isReadable, tab.deviceUDID == nil {
      fields["readable"] = false
      fields["note"] =
        "The title is withheld: page_read asks the user before anything of this site is read."
    }
    if broughtForward {
      fields["inFront"] = true
      fields["note"] = .string(
        "Brought to the front: a page away from \(BrowserToolCatalog.thisComputer) never loads in the background."
          + (shown.isReadable || tab.deviceUDID != nil
            ? "" : " The title is withheld: page_read asks the user first."))
    }
    if let failure = tab.failure {
      fields["error"] = .string(failure.agentDescription)
      fields["loaded"] = false
    } else if tab.hasCrashed {
      fields["error"] = "The page crashed; call tab_reload."
      fields["loaded"] = false
    } else {
      fields["loaded"] = .bool(!tab.isLoading)
    }
    return .text(JSONValue.object(fields).jsonText)
  }

  // MARK: - Reading

  /// A read the user's answer — or the policy — allowed: of which site, and how it was decided.
  struct AllowedRead {
    /// The document's address the decision was made on.
    let address: URL
    let origin: BrowserOrigin?
    let decision: BrowserActionRecord.Decision
  }

  /// Whether the agent may read what the tab holds (#239): free on this Mac, on a site always
  /// allowed, and on a site the user let the session read; asked anywhere else, once per site and
  /// session. Decided on the document the page holds, never on where a navigation is heading.
  /// - Parameter evenWhileLoading: a console is read while the page loads, on this Mac only.
  func mayRead(
    _ tool: BrowserToolCatalog.Tool, _ tab: BrowserTabModel, page: any BrowserPage,
    browser: SessionBrowser, evenWhileLoading: Bool = false
  ) async throws -> AllowedRead {
    let loadingHere =
      evenWhileLoading && mayRead(tab.committedURL ?? tab.url, in: browser)
      && mayRead(tab.url, in: browser)
    guard !tab.isLoading || loadingHere else {
      throw BrowserToolFailure(
        "The page is still loading: nothing was read. Wait a moment, then try again.")
    }
    // A load that failed leaves no document: its address is what its console speaks of.
    let committed = tab.committedURL ?? tab.url
    var reported: String?
    if BrowserOrigin(url: committed) == nil {
      reported =
        try await page.callAgent(
          "return location.origin;", arguments: [:]) as? String
    }
    let policyURL = Self.policyURL(committed: committed, reportedOrigin: reported)
    let site = BrowserOrigin(url: policyURL)
    switch BrowserActionPolicy.decide(
      .read, url: policyURL, grants: permissions.grants, sessionReads: browser.readableSites)
    {
    case .allow:
      guard let site, !site.isLocal else {
        return AllowedRead(address: committed, origin: site, decision: .automatic)
      }
      let always = permissions.grants.contains(site.grantKey)
      return AllowedRead(address: committed, origin: site, decision: always ? .always : .confirmed)
    case .deny(let reason):
      throw BrowserToolFailure(reason)
    case .ask:
      try await askToRead(site, tool: tool, tab: tab, browser: browser)
      let read = AllowedRead(address: committed, origin: site, decision: .confirmed)
      // What was allowed was this site: a page that moved while the question was on screen is
      // not read.
      try stillOn(read, tab)
      return read
    }
  }

  /// Asks the user whether the session's agent may read a site, unless they already refused it in
  /// this session: an agent does not get to ask until the user gives in.
  private func askToRead(
    _ site: BrowserOrigin?, tool: BrowserToolCatalog.Tool, tab: BrowserTabModel,
    browser: SessionBrowser
  ) async throws {
    let name = site?.description ?? "the page"
    if let site, browser.refusedSites.contains(site.grantKey) {
      record(tool, in: browser, tab: tab, target: name, decision: .denied, succeeded: false)
      throw BrowserToolFailure(
        "The user refused to let this session read \(name): nothing was read. Do not ask again; "
          + "tell the user what you needed from it.")
    }
    tab.isAgentActing = true
    let outcome = await ask(
      .read(tool: tool.name), tab: tab, in: browser.sessionID, grantKey: nil,
      site: site?.description)
    tab.isAgentActing = false
    switch outcome {
    case .allowed:
      if let site { browser.allowReading(site.grantKey) }
    case .denied:
      if let site { browser.refuseReading(site.grantKey) }
      record(tool, in: browser, tab: tab, target: name, decision: .denied, succeeded: false)
      throw BrowserToolFailure(
        "The user refused: nothing was read on \(name), and it will not be asked again in this "
          + "session.")
    case .expired:
      record(tool, in: browser, tab: tab, target: name, decision: .expired, succeeded: false)
      throw BrowserToolFailure(
        "Nobody answered within two minutes: nothing was read. Ask the user, then try again.")
    }
  }

  /// The sites of the page's frames that may not be read yet: a capture shows what they hold, so
  /// each is asked like the page's own (#239). Frames within those frames are not seen from here.
  private func mayCaptureFrames(
    of tab: BrowserTabModel, page: any BrowserPage, browser: SessionBrowser,
    tool: BrowserToolCatalog.Tool
  ) async throws {
    let sources =
      try await page.callAgent(
        "return Array.from(document.querySelectorAll('iframe, frame, embed, object')).map(e => e.src || e.data || '').filter(Boolean);",
        arguments: [:]) as? [String] ?? []
    var asked: Set<String> = []
    for source in sources {
      guard let url = URL(string: source), let origin = BrowserOrigin(url: url), !origin.isLocal,
        !mayRead(url, in: browser), asked.insert(origin.grantKey).inserted
      else { continue }
      try await askToRead(origin, tool: tool, tab: tab, browser: browser)
    }
  }

  /// What the page must still report when it is read: its origin, or `file:` for a local file.
  static func expectedInPage(_ origin: BrowserOrigin?) -> String? {
    guard let origin else { return nil }
    if origin.scheme == "file" { return "file:" }
    return scriptOrigin(origin)
  }

  /// The page still holds the document the read was decided on — its site, at least: a local
  /// preview that went to a signed-in site meanwhile is not read without asking.
  func stillOn(_ read: AllowedRead, _ tab: BrowserTabModel) throws {
    let now = tab.committedURL ?? tab.url
    guard !tab.isLoading, BrowserOrigin(url: now) == BrowserOrigin(url: read.address) else {
      throw BrowserToolFailure(
        "The page changed before it could be read: nothing was read. Read it again.")
    }
  }

  /// Whether the agent may read an address without asking, as far as the policy knows it. A blank
  /// page is taken at its word here: this decides only what a list shows, never what is read.
  func mayRead(_ url: URL, in browser: SessionBrowser) -> Bool {
    BrowserActionPolicy.decide(
      .read, url: url, grants: permissions.grants, sessionReads: browser.readableSites) == .allow
  }

  /// An address cut to its site: `https://github.com/`.
  static func siteAddress(_ url: URL) -> String {
    guard let origin = BrowserOrigin(url: url), let script = scriptOrigin(origin) else {
      return url.scheme.map { "\($0):" } ?? ""
    }
    return script + "/"
  }

  private func record(
    _ tool: BrowserToolCatalog.Tool, in browser: SessionBrowser, tab: BrowserTabModel?,
    target: String, decision: BrowserActionRecord.Decision, succeeded: Bool = true
  ) {
    browser.record(
      BrowserActionRecord(
        date: Date(), tool: tool.name, origin: tab?.origin?.description ?? "",
        target: BrowserActionLog.shortened(target, to: 120), decision: decision,
        succeeded: succeeded, caller: BrowserCaller.current),
      isRead: tool.actionClass == .read)
  }

  private static func trace(_ description: String, _ value: String?) -> String {
    guard let value else { return description }
    return "\(description) ← \(value)"
  }

  private static func elementTarget(_ arguments: JSONValue) -> [String: String] {
    var target: [String: String] = [:]
    if let ref = arguments["ref"]?.stringValue, !ref.isEmpty { target["ref"] = ref }
    if let selector = arguments["selector"]?.stringValue, !selector.isEmpty {
      target["selector"] = selector
    }
    return target
  }

  /// The page, loaded and settled, ready to be read or acted on.
  private func ready(_ tab: BrowserTabModel) async throws -> any BrowserPage {
    let page = tab.ensurePage()
    await tab.waitUntilSettled(timeout: Self.loadTimeout)
    if let failure = tab.failure { throw BrowserToolFailure(failure.agentDescription) }
    if tab.hasCrashed { throw BrowserToolFailure("The page crashed; call tab_reload.") }
    return page
  }

  static func describe(_ error: any Error) -> String {
    if let failure = error as? BrowserToolFailure { return failure.message }
    if let failure = error as? BrowserScriptFailure {
      return failure.message.replacingOccurrences(of: "Error: ", with: "")
    }
    return error.localizedDescription
  }
}

extension BrowserPage {
  /// Runs one of the agent's helpers in its own world.
  fileprivate func callAgent(_ body: String, arguments: [String: Any]) async throws -> Any? {
    try await call(body, arguments: arguments, in: .agent)
  }
}
