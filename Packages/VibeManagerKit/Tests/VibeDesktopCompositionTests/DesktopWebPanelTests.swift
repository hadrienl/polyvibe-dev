import Foundation
import Testing
import VibeApplication
import VibeBrowser
import VibeDomain
import VibePresentation

@testable import VibeDesktopComposition

/// The web view's panel on Windows and Linux (#506), over the application composed for real and an
/// engine that draws nothing.
@MainActor
@Suite("The web view's panel on Windows and Linux")
struct DesktopWebPanelTests {
  /// The system's component, missing or not, as a person installs it.
  @MainActor private final class Computer {
    var missing: DesktopWebViewMissing?
    var folder: URL?
    var copied: [String] = []
    var opened: [URL] = []
    var launched: [URL] = []

    init(missing: DesktopWebViewMissing? = nil) { self.missing = missing }
  }

  private final class SilentEngine: BrowserEngine {
    let mediaRules = BrowserMediaCapture.Rules.desktop
    func makePage(in project: BrowserProject) -> any BrowserPage { MissingPage() }
    func clearBrowsingData() async { /* Nothing is kept. */  }
  }

  /// Its pages hold what they are asked for at once, and answer the agent's helpers (#507).
  private final class AnsweringEngine: BrowserEngine {
    let mediaRules = BrowserMediaCapture.Rules.desktop
    func makePage(in project: BrowserProject) -> any BrowserPage { AnsweringPage() }
    func clearBrowsingData() async { /* Nothing is kept. */  }
  }

  private final class AnsweringPage: BrowserPage {
    weak var delegate: (any BrowserPageDelegate)?
    private(set) var address: URL?
    let isLoadingPage = false
    let isOnScreen = true
    func load(_ url: URL) {
      address = url
      delegate?.pageStartedNavigation()
      delegate?.pageAddressChanged(url)
      delegate?.pageCommitted(url)
      delegate?.pageFinishedNavigation()
    }
    func reload(ignoringCache: Bool) { /* Nothing changes. */  }
    func stopLoading() { /* Nothing loads. */  }
    func goBack() { /* No history. */  }
    func goForward() { /* No history. */  }
    func acceptCertificate(ofHost host: String) { /* None is refused. */  }
    func spendPress() { /* Nothing is pressed. */  }
    func close() { /* Nothing is open. */  }
    func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? { nil }
    func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
      -> Any?
    {
      if body.contains("inspect") { return ["description": "button “Buy”", "sensitive": false] }
      if body.contains("querySelectorAll") { return [String]() }
      return body.contains("click(") ? "button “Buy”" : "the page"
    }
    func capture() async throws -> Data { Data() }
  }

  @Test("What an agent asks is said over the page, its answer kept, and its actions listed (#507)")
  func agentsTools() async throws {
    try await withPanel(Computer(), engine: AnsweringEngine()) { panel, session in
      let workspace = panel.workspace
      let opened = await workspace.run(
        tool: "tab_open", arguments: ["url": "https://shop.example.com/cart"], session: session)
      #expect(!opened.isError)
      if !panel.content.showsTabs { panel.perform(.toggleTabs) }
      let row = try #require(panel.content.rows.first { $0.id.hasPrefix("tab-") })
      #expect(row.description.contains(row.title))

      let reading = Task {
        await workspace.run(tool: "page_read", arguments: [:], session: session)
      }
      let read = try await question(on: panel)
      #expect(read.text.contains("shop.example.com"))
      #expect(read.always == nil)
      panel.answer(read.id, with: .allowOnce)
      #expect(await !reading.value.isError)

      let refusing = Task {
        await workspace.run(
          tool: "page_click", arguments: ["selector": "#buy"], session: session)
      }
      let refused = try await question(on: panel)
      #expect(refused.text.contains("button “Buy”"))
      panel.answer(refused.id, with: .deny)
      #expect(await refusing.value.isError)

      let clicking = Task {
        await workspace.run(
          tool: "page_click", arguments: ["selector": "#buy"], session: session)
      }
      let asked = try await question(on: panel)
      #expect(asked.always?.contains("shop.example.com") == true)
      panel.answer(asked.id, with: .alwaysAllow)
      #expect(await !clicking.value.isError)
      let again = await workspace.run(
        tool: "page_click", arguments: ["selector": "#buy"], session: session)
      #expect(!again.isError)
      #expect(panel.content.question == nil)

      // The trace, the latest first; opening it leaves nothing new.
      #expect(panel.content.unseenActions > 0)
      #expect(panel.content.trace == nil)
      panel.perform(.toggleTrace)
      #expect(panel.content.unseenActions == 0)
      let trace = try #require(panel.content.trace)
      #expect(
        trace.lines.map(\.tool) == [
          "page_click", "page_click", "page_click", "page_read", "tab_open",
        ]
      )
      #expect(trace.lines.map(\.tone) == [.good, .good, .refused, .allowed, .good])
      let site = try #require(trace.sites.first)
      panel.perform(.forgetReading(site.id))
      #expect(panel.content.trace?.sites.isEmpty == true)
      panel.perform(.clearTrace)
      #expect(panel.content.trace?.lines.isEmpty == true)

      // The site always allowed is in Settings, where it is taken back.
      let rows = { SettingsForm.sections(of: .webView, model: panel.model).flatMap(\.rows) }
      let grant = try #require(workspace.grants.first)
      let remove = try #require(rows().first { $0.id == "site-\(grant)" }?.buttons.first)
      remove.perform()
      #expect(workspace.grants.isEmpty)
      #expect(rows().contains { $0.id == "no-site" })
      #expect(rows().contains { $0.id == "gives-agents" })
    }
  }

  private func question(on panel: DesktopWebPanel) async throws -> WebPanelContent.Question {
    for _ in 0..<500 where panel.content.question == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    return try #require(panel.content.question)
  }

  @Test("Each distribution is given its command")
  func commands() {
    func command(_ release: String) -> DesktopWebViewMissing.Component {
      DesktopWebViewMissing.webKitGTK(osRelease: release).component
    }
    #expect(
      command("NAME=\"Ubuntu\"\nID=ubuntu\nID_LIKE=debian")
        == .webKitGTK(command: "sudo apt install libwebkitgtk-6.0-4"))
    #expect(
      command("ID=nobara\nID_LIKE=\"rhel centos fedora\"")
        == .webKitGTK(command: "sudo dnf install webkitgtk6.0"))
    #expect(command("ID=arch") == .webKitGTK(command: "sudo pacman -S webkitgtk-6.0"))
    #expect(
      command("ID=\"opensuse-leap\"\nID_LIKE=\"suse opensuse\"")
        == .webKitGTK(command: "sudo zypper install libwebkitgtk-6_0-4"))
    #expect(command("") == .webKitGTK(command: "sudo apt install libwebkitgtk-6.0-4"))
  }

  @Test("A link of the agent's terminal and of a side terminal opens in the web view (#504)")
  func terminalLinks() async throws {
    let computer = Computer()
    try await withPanel(computer) { panel, session in
      let model = panel.model
      let links = [
        try #require(URL(string: "https://example.com/agent")),
        try #require(URL(string: "https://example.com/side")),
      ]
      // Named first: the compiler stops on a call of what `#require` returns.
      let openFromAgent = try #require(model.launcher?.openLink)
      openFromAgent(session, links[0], .click(alternate: false))
      let openFromSide = try #require(model.terminals?.openLink)
      openFromSide(session, links[1], .click(alternate: false))
      let shown = panel.workspace.browser(for: session).tabs.map(\.url)
      #expect(Set(shown).isSuperset(of: links))
      #expect(computer.opened.isEmpty)
    }
  }

  @Test("A missing component is said, its command copied, and looked for again")
  func missingComponent() async throws {
    let computer = Computer(missing: .webKitGTK(osRelease: "ID=ubuntu"))
    try await withPanel(computer) { panel, session in
      panel.workspace.open(
        try #require(URL(string: "https://example.com/")), in: session, openedBy: .user)
      _ = panel.pageOnScreen()
      let notice = try #require(panel.content.notice)
      let command = "sudo apt install libwebkitgtk-6.0-4"
      #expect(notice.command == command)
      for item in notice.actions { if let action = item.action { panel.perform(action) } }
      #expect(computer.copied == [command])
      #expect(panel.content.notice?.command == command)

      computer.missing = nil
      panel.perform(.look)
      #expect(panel.engine.missing == nil)
      #expect(panel.content.notice?.command == nil)
      #expect(computer.folder?.lastPathComponent == "BrowserProfiles")
    }
  }

  @Test("WebView2 missing: its page of Microsoft's is offered")
  func missingWebView2() async throws {
    let computer = Computer(missing: .webView2)
    try await withPanel(computer) { panel, session in
      panel.workspace.open(
        try #require(URL(string: "https://example.com/")), in: session, openedBy: .user)
      let action = try #require(panel.content.notice?.actions.first?.action)
      panel.perform(action)
      #expect(computer.opened.map(\.host) == ["go.microsoft.com"])
    }
  }

  @Test("Windows App Runtime missing: Microsoft's page of it may be opened outside")
  func missingWindowsAppRuntime() {
    let page = WindowsAppRuntimeMissing.page
    #expect(ExternalOpening.plan(for: page) == .inBrowser(page))
    #expect(page.host == "learn.microsoft.com")
  }

  @Test("The microphone and the camera are asked over the page, and the answer reaches it")
  func media() async throws {
    try await withPanel(Computer()) { panel, session in
      let tab = panel.workspace.open(
        try #require(URL(string: "https://meet.example.com/")), in: session, openedBy: .user)
      let decision = Task { await tab.decideCapture(.cameraAndMicrophone, isOnScreen: true) }
      for _ in 0..<200 where panel.content.question == nil {
        try await Task.sleep(for: .milliseconds(10))
      }
      let question = try #require(panel.content.question)
      #expect(question.text.contains("meet.example.com"))
      panel.answer(question.id, with: .allowOnce)
      #expect(await decision.value == .grant)
      #expect(panel.content.question == nil)
    }
  }

  @Test("Another application's address leaves once allowed, by a way the web's links do not take")
  func applicationAddress() async throws {
    let computer = Computer()
    try await withPanel(computer) { panel, session in
      let tab = panel.workspace.open(
        try #require(URL(string: "https://example.com/")), in: session, openedBy: .user)
      let address = try #require(URL(string: "slack://channel"))
      let opening = Task { await tab.openApplication(address, .externalApplication(address)) }
      for _ in 0..<200 where panel.content.question == nil {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(computer.launched.isEmpty)
      panel.answer(try #require(panel.content.question).id, with: .allowOnce)
      await opening.value
      #expect(computer.launched == [address])
      #expect(computer.opened.isEmpty)
    }
  }

  @Test("In a narrow room the session and the web view take turns, side by side once widened")
  func narrowRoom() async throws {
    try await withPanel(Computer()) { panel, session in
      panel.workspace.open(
        try #require(URL(string: "https://example.com/")), in: session, openedBy: .user)
      #expect(panel.arrangement == .hidden)
      panel.roomChanged(to: 700)
      #expect(panel.arrangement == .inTurn(showsWeb: true))
      #expect(panel.content.isShown)
      panel.show(web: false)
      #expect(panel.arrangement == .inTurn(showsWeb: false))
      #expect(!panel.content.isShown)
      #expect(panel.model.layout.columns.isSidebarVisible)
      panel.roomChanged(to: 1_100)
      #expect(panel.arrangement == .beside)
      #expect(panel.content.isShown)
    }
  }

  @Test("The window's button of the web view follows whoever changes it, as the Mac's does (#918)")
  func windowButton() async throws {
    try await withPanel(Computer()) { panel, session in
      let model = panel.model
      var button: WebViewButtonState { WebViewButtonState(model) }
      let command = {
        DesktopMenus(
          model: model, surfaces: .webView, openURL: { _ in /* This command opens no address. */ }
        ).resolve()
          .flatMap(\.children).first { $0.id == "toggle-web-view" }
      }
      #expect(button.isEnabled)
      #expect(!button.isOpen)
      #expect(button.title == "Show Web View")
      #expect(button.tooltip == "Show Web View (Alt+Shift+B)")
      #expect(button.spokenState == "Hidden")

      // An agent opens a page.
      panel.workspace.open(
        try #require(URL(string: "https://example.com/")), in: session, openedBy: .agent)
      #expect(button.title == "Hide Web View")
      #expect(button.spokenState == "Shown")
      #expect(try #require(command()).title == button.title)

      // Too narrow for both, a press swaps them and closes nothing.
      panel.roomChanged(to: 700)
      model.toggleWebView()
      #expect(panel.arrangement == .inTurn(showsWeb: false))
      #expect(button.isOpen)
      model.toggleWebView()
      #expect(panel.arrangement == .inTurn(showsWeb: true))

      panel.roomChanged(to: 1_100)
      model.toggleWebView()
      #expect(panel.arrangement == .hidden)
      #expect(!button.isOpen)

      // Without a session, there is no web view to show.
      model.select(nil)
      #expect(!button.isEnabled)
      #expect(try #require(command()).isEnabled == false)
    }
  }

  @Test("Beside the session, the web view has the user's width as far as the session keeps its own")
  func widthBesideTheSession() async throws {
    try await withPanel(Computer()) { panel, _ in
      panel.model.layout.browserWidthChanged(to: 520)
      panel.roomChanged(to: 1_127)
      #expect(panel.panelWidth == 520)
      panel.roomChanged(to: 1_000.5)
      #expect(panel.panelWidth == 434)
      panel.roomChanged(to: 920)
      #expect(panel.panelWidth == 380)
    }
  }

  @Test("The panel lists the tabs, and its commands act on them")
  func tabs() async throws {
    try await withPanel(Computer()) { panel, session in
      for address in ["https://one.example.com/", "https://two.example.com/"] {
        panel.workspace.open(try #require(URL(string: address)), in: session, openedBy: .user)
      }
      if !panel.content.showsTabs { panel.perform(.toggleTabs) }
      #expect(panel.content.isShown)
      #expect(panel.content.tabCount == 2)
      #expect(panel.content.address == "https://two.example.com/")
      let rows = panel.content.rows.filter { if case .tab = $0.kind { true } else { false } }
      let first = try #require(rows.first?.action)
      panel.perform(first)
      #expect(panel.content.address == "https://one.example.com/")
      let active = try #require(panel.content.tab)
      panel.perform(.close(active))
      #expect(panel.content.tabCount == 1)
    }
  }

  @Test("Each shortcut a page leaves is a command of the menus")
  func shortcuts() async throws {
    try await withPanel(Computer()) { panel, _ in
      let menus = DesktopMenus(model: panel.model, surfaces: .all, openURL: { _ in })
      let ids = Set(DesktopMenusTests.flatten(menus.resolve()).map(\.id))
      // « New Tab » takes the place of « New Terminal » once a page has the keyboard.
      let named = Set(DesktopMenus.webShortcuts.values).subtracting(["new-tab"])
      #expect(ids.isSuperset(of: named))
    }
  }

  @Test("A group renamed after another session is selected is still the one it was typed for")
  func editingKeepsItsSession() async throws {
    try await withPanel(Computer()) { panel, session in
      let tab = panel.workspace.open(
        try #require(URL(string: "https://example.com/")), in: session, openedBy: .user)
      panel.perform(.newGroup(tab.id))
      let browser = panel.workspace.browser(for: session)
      let group = try #require(browser.groups.first?.id)
      var editing: DesktopWebPanel.Editing?
      panel.edit = { editing = $0 }
      panel.perform(.editGroup(group))
      panel.model.select(nil)
      panel.finish(try #require(editing), with: "Docs")
      #expect(browser.groups.first?.name == "Docs")
    }
  }

  @Test("Settings has the web view's page, and none without a form")
  func settings() async throws {
    try await withPanel(Computer()) { panel, _ in
      let pages = panel.model.settingsGroups(hasPermissions: false, scope: .desktop)
        .flatMap(\.pages)
      #expect(pages.contains(.webView))
      #expect(!pages.contains(.tickets))
      #expect(!SettingsForm.sections(of: .webView, model: panel.model).isEmpty)
    }
  }

  // MARK: -

  private func withPanel(
    _ computer: Computer, engine: (any BrowserEngine)? = nil,
    _ body: (DesktopWebPanel, SessionID) async throws -> Void
  ) async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeWebPanel-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: data) }
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("VibePersistenceTests/Fixtures/mac-sessions.json")
    try FileManager.default.copyItem(at: fixture, to: data.appendingPathComponent("sessions.json"))
    let suite = "polyvibe-web-panel-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    var hooks = DesktopHooks()
    hooks.copy = { computer.copied.append($0) }
    hooks.openURL = { computer.opened.append($0) }
    hooks.launchAddress = { computer.launched.append($0) }
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
        hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite),
      hooks: hooks,
      makeWebEngine: { folder in
        if let missing = computer.missing { throw missing }
        computer.folder = folder
        return engine ?? SilentEngine()
      })
    await environment.appModel.load()
    let session = try #require(
      environment.appModel.sessions.first { $0.status != .archived }?.id)
    environment.appModel.select(session)
    try await body(try #require(environment.webPanel), session)
    await environment.shutdown(keepingAgentsRunning: false)
  }
}
