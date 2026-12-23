import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeBrowser

// What an agent's tools decide without a page (#507): the same on the Mac, Windows and Linux. What
// they do to a page is in BrowserToolsTests, over WebKit, and in the interface proof elsewhere.

/// A runner that says which tool it was asked for.
@MainActor
private final class EchoRunner: BrowserToolRunning {
  var calls: [(String, SessionID)] = []

  func run(tool: String, arguments: JSONValue, session: SessionID) async -> BrowserToolResult {
    calls.append((tool, session))
    return .text("ran \(tool)")
  }
}

@Suite("Speaking MCP to an agent")
@MainActor
struct BrowserMCPServerTests {
  private func answer(_ line: String, runner: EchoRunner = EchoRunner()) async -> JSONValue? {
    guard
      let data = await BrowserMCPServer.respond(
        to: Data(line.utf8), session: SessionID(), runner: runner)
    else { return nil }
    #expect(data.last == 0x0A)
    return try? JSONDecoder().decode(JSONValue.self, from: data)
  }

  @Test("initialize answers the version asked for when it is known, the latest otherwise")
  func initialize() async throws {
    let known = try #require(
      await answer(
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#
      ))
    #expect(known["result"]?["protocolVersion"] == "2025-03-26")
    #expect(known["result"]?["serverInfo"]?["name"] == "vibe-browser")
    let unknown = try #require(
      await answer(
        #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999"}}"#))
    #expect(unknown["id"] == "a")
    #expect(
      unknown["result"]?["protocolVersion"]
        == .string(BrowserMCPServer.supportedProtocolVersions[0]))
  }

  @Test("The tools are listed with their schemas")
  func list() async throws {
    let listed = try #require(await answer(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
    guard case .array(let tools) = listed["result"]?["tools"] ?? .null else {
      Issue.record("no tools")
      return
    }
    let names = tools.compactMap { $0["name"]?.stringValue }
    #expect(names.contains("tab_open"))
    #expect(names.contains("page_evaluate"))
    #expect(names.count == BrowserToolCatalog.tools.count)
    #expect(tools.allSatisfy { $0["inputSchema"]?["type"] == "object" })
  }

  @Test("A call reaches the runner for the connection's session; unknown tools do not")
  func call() async throws {
    let runner = EchoRunner()
    let result = try #require(
      await answer(
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"tabs_list","arguments":{}}}"#,
        runner: runner))
    #expect(result["result"]?["isError"] == false)
    #expect(runner.calls.map(\.0) == ["tabs_list"])
    let unknown = try #require(
      await answer(
        #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"rm_rf"}}"#, runner: runner
      ))
    #expect(unknown["error"]?["code"] == -32602)
    #expect(runner.calls.count == 1)
  }

  @Test("Notifications are not answered, garbage is")
  func notifications() async {
    #expect(await answer(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    #expect(await answer("{nope")?["error"]?["code"] == -32700)
    #expect(
      await answer(#"{"jsonrpc":"2.0","id":5,"method":"sampling/create"}"#)?["error"]?["code"]
        == -32601)
  }
}

@Suite("What an agent may do in a session's web view", .serialized)
@MainActor
struct BrowserToolRulesTests {
  @Test("Addresses an agent may not open are refused before any tab exists")
  func refusedAddresses() async {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    for address in ["javascript:alert(1)", "data:text/html,x", "mailto:a@b.c", ""] {
      let result = await workspace.run(
        tool: "tab_open", arguments: ["url": .string(address)], session: session)
      #expect(result.isError, "\(address)")
    }
    #expect(workspace.browser(for: session).tabs.isEmpty)
  }

  @Test("An agent that acts away from this Mac waits for the user, who can allow it for good")
  func asking() async throws {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let tab = workspace.open(
      URL(string: "https://github.com/o/r/pull/1")!, in: session, openedBy: .agent, activate: false)
    let waiting = Task { @MainActor in
      await workspace.ask(
        .act(tool: "page_click", target: "button “Merge”", value: nil), tab: tab, in: session,
        grantKey: tab.origin?.grantKey)
    }
    while workspace.pendingRequests.isEmpty { await Task.yield() }
    let request = try #require(workspace.requests(for: session).first)
    #expect(request.site == "github.com")
    workspace.answer(request, with: .alwaysAllow)
    let outcome = await waiting.value
    #expect(outcome.isAllowed)
    #expect(workspace.grants == ["https://github.com"])
    #expect(workspace.pendingRequests.isEmpty)
    #expect(
      BrowserActionPolicy.decide(.act, url: tab.url, grants: workspace.permissions.grants) == .allow
    )
  }

  @Test("A tab the agent did not open shows only its site, until the site may be read")
  func userTabsAreCutToTheirSite() {
    #expect(
      BrowserWorkspace.siteAddress(URL(string: "https://github.com/acme/secret/issues/1?q=x")!)
        == "https://github.com/")
    #expect(
      BrowserWorkspace.siteAddress(URL(string: "http://[::1]:3000/a")!) == "http://[::1]:3000/")
    #expect(BrowserWorkspace.siteAddress(URL(string: "about:blank")!) == "about:")
  }

  @Test("A refusal after an allowance leaves the site refused only (#288)")
  func latestAnswerWins() {
    let browser = BrowserWorkspace().browser(for: SessionID())
    browser.allowReading("example.com")
    browser.refuseReading("example.com")
    #expect(browser.readableSites.isEmpty)
    #expect(browser.refusedSites == ["example.com"])
  }

  @Test("The sites always allowed are listed once the store has read them, after launch (#239)")
  func grantsListedOnceLoaded() async {
    let store = SlowPermissionStore()
    let workspace = BrowserWorkspace(permissions: store)
    #expect(workspace.grants.isEmpty)
    store.finishLoading(with: ["https://github.com"])
    await workspace.permissionsLoaded()
    #expect(workspace.grants == ["https://github.com"])
  }

  @Test("The ticket's tab follows the ticket, and cannot be closed")
  func ticketTab() async throws {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let repository = RepositoryWebAddress(forge: .github, host: "github.com", path: "o/r")
    workspace.updateTicket(stored: nil, branch: "feat/12-x", repository: repository, for: session)
    let browser = await workspace.restoredBrowser(for: session)
    let pinned = try #require(browser.ticketTab)
    #expect(pinned.url.absoluteString == "https://github.com/o/r/issues/12")
    #expect(browser.activeTab?.id == pinned.id)
    workspace.close(pinned.id, in: session)
    #expect(browser.ticketTab != nil)
    let closed = await workspace.run(
      tool: "tab_close", arguments: ["tab": .string(pinned.id.description)], session: session)
    #expect(closed.isError)
    workspace.updateTicket(
      stored: .removed, branch: "feat/12-x", repository: repository, for: session)
    #expect(browser.ticketTab == nil)
  }

  @Test("Tabs are kept, and come back in the same order with the same one in front")
  func persistence() async throws {
    let store = InMemoryBrowserStateStore()
    let session = SessionID()
    let first = BrowserWorkspace(stateStore: store, saveDelay: .zero)
    _ = await first.restoredBrowser(for: session)
    let a = first.open(URL(string: "http://localhost:1/a")!, in: session, openedBy: .user)
    first.open(URL(string: "http://localhost:1/b")!, in: session, openedBy: .agent, activate: false)
    first.browser(for: session).activate(a.id)
    await first.flush()

    let second = BrowserWorkspace(stateStore: store)
    let restored = await second.restoredBrowser(for: session)
    #expect(restored.tabs.map(\.url.path) == ["/a", "/b"])
    #expect(restored.activeTab?.url.path == "/a")
    #expect(restored.tabs.map(\.openedBy) == [.user, .agent])
    #expect(restored.isVisible)
    // A restored tab creates no page until it is wanted.
    #expect(restored.tabs.allSatisfy { !$0.isLoaded })
  }

  @Test("A blank page a site opened is decided on that site")
  func blankPageOrigin() {
    let blank = URL(string: "about:blank")!
    let policy = { BrowserWorkspace.policyURL(committed: blank, reportedOrigin: $0) }
    #expect(policy("https://github.com").absoluteString == "https://github.com")
    #expect(
      BrowserActionPolicy.decide(.act, url: policy("https://github.com"), grants: []) == .ask)
    #expect(policy("null") == blank)
    #expect(policy(nil) == blank)
    #expect(BrowserActionPolicy.decide(.act, url: policy("null"), grants: []) == .allow)
    let page = URL(string: "http://localhost:5173/")!
    #expect(
      BrowserWorkspace.policyURL(committed: page, reportedOrigin: "https://github.com") == page)
  }

  @Test("The origin a page reports is the one the check compares with")
  func scriptOrigins() {
    let origin = { BrowserWorkspace.scriptOrigin(BrowserOrigin(url: URL(string: $0)!)!) }
    #expect(origin("https://github.com/o/r") == "https://github.com")
    #expect(origin("http://localhost:5173/x") == "http://localhost:5173")
    #expect(origin("https://example.com:443/") == "https://example.com")
    #expect(origin("http://[::1]:3000/") == "http://[::1]:3000")
    #expect(
      BrowserWorkspace.scriptOrigin(BrowserOrigin(url: URL(fileURLWithPath: "/tmp/a.html"))!) == nil
    )
  }

  @Test("A window that closes itself, as a sign-in pop-up does, closes its tab")
  func popupCloses() async throws {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let tab = workspace.open(URL(string: "about:blank")!, in: session, openedBy: .user)
    #expect(workspace.browser(for: session).tabs.count == 1)
    tab.didCloseWindow?()
    #expect(workspace.browser(for: session).tabs.isEmpty)
  }
}

/// A store that reads its sites in the background, as the keychain's does.
@MainActor
private final class SlowPermissionStore: BrowserPermissionStore {
  private(set) var grants: Set<String> = []
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var isLoaded = false

  func grant(_ key: String) { grants.insert(key) }
  func revoke(_ key: String) { grants.remove(key) }

  func loaded() async {
    guard !isLoaded else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func finishLoading(with sites: Set<String>) {
    grants = sites
    isLoaded = true
    for continuation in waiting { continuation.resume() }
    waiting = []
  }
}
