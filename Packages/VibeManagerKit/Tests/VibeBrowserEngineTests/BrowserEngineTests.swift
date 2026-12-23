import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeBrowser

/// An engine that draws nothing: it notes what it is told, and says what the test has it say.
@MainActor
private final class FakeEngine: BrowserEngine {
  var mediaRules = BrowserMediaCapture.Rules.desktop
  private(set) var pages: [FakePage] = []
  private(set) var clearings = 0

  func makePage(in project: BrowserProject) -> any BrowserPage {
    let page = FakePage(project: project)
    pages.append(page)
    return page
  }

  func clearBrowsingData() async { clearings += 1 }
}

@MainActor
private final class FakePage: BrowserPage {
  let project: BrowserProject
  weak var delegate: (any BrowserPageDelegate)?
  var address: URL?
  var isLoadingPage = false
  var isOnScreen = true
  private(set) var calls: [String] = []

  init(project: BrowserProject) { self.project = project }

  func load(_ url: URL) { calls.append("load \(url.absoluteString)") }
  func reload(ignoringCache: Bool) { calls.append(ignoringCache ? "reload!" : "reload") }
  func stopLoading() { calls.append("stop") }
  func goBack() { calls.append("back") }
  func goForward() { calls.append("forward") }
  func acceptCertificate(ofHost host: String) { calls.append("accept \(host)") }
  func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? { nil }
  func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
    -> Any?
  { nil }
  func capture() async throws -> Data { Data() }
  func spendPress() { calls.append("spend") }
  func close() { calls.append("close") }

  func commit(_ address: String) {
    self.address = URL(string: address)
    delegate?.pageStartedNavigation()
    delegate?.pageAddressChanged(self.address)
    delegate?.pageCommitted(self.address)
    delegate?.pageFinishedNavigation()
  }
}

@MainActor
@Suite("The web view over any engine")
struct BrowserEngineTests {
  private let engine = FakeEngine()
  private let session = SessionID()

  private func url(_ address: String) throws -> URL { try #require(URL(string: address)) }

  private func workspace() -> BrowserWorkspace { BrowserWorkspace(engine: engine) }

  @Test("Each tab has its page, and drives it")
  func tabs() throws {
    let workspace = workspace()
    let first = workspace.open(
      try url("http://localhost:3000/"), in: session, openedBy: .user)
    let second = workspace.open(
      try url("http://localhost:4000/"), in: session, openedBy: .user)
    #expect(workspace.browser(for: session).tabs.count == 2)
    #expect(engine.pages.count == 2)
    #expect(engine.pages[0].calls == ["load http://localhost:3000/"])
    let page = try #require(second.page as? FakePage)
    page.commit("http://localhost:4000/next")
    page.delegate?.pageHistoryChanged(canGoBack: true, canGoForward: false)
    #expect(second.canGoBack && !second.canGoForward)
    #expect(second.url.path == "/next")
    second.goBack()
    second.goForward()
    second.reload()
    #expect(page.calls.suffix(3) == ["back", "forward", "reload"])
    workspace.close(first.id, in: session)
    #expect(engine.pages[0].calls.last == "close")
  }

  @Test("A page is made in its session's project")
  func projects() throws {
    let workspace = workspace()
    let project = BrowserProject(folder: "/work/polyvibe")
    workspace.project = { [session] in $0 == session ? project : .none }
    _ = workspace.open(try url("https://example.com/"), in: session, openedBy: .user)
    _ = workspace.open(try url("https://example.com/"), in: SessionID(), openedBy: .user)
    #expect(engine.pages.map(\.project) == [project, .none])
  }

  @Test("A project is its main repository's folder, under a name fit for a profile")
  func projectNames() {
    let main = BrowserProject(folder: "/work/polyvibe")
    #expect(main == BrowserProject(folder: "/work/polyvibe/"))
    #expect(main != BrowserProject(folder: "/work/other"))
    #expect(main.identifier.count <= 64)
    #expect(
      main.identifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
    #expect(BrowserProject(session: nil) == .none)
  }

  @Test("A sign-in window becomes a tab tied to its opener, and closes itself")
  func popup() throws {
    let workspace = workspace()
    let opener = workspace.open(try url("https://app.example/"), in: session, openedBy: .user)
    let popup = FakePage(project: .none)
    let request = BrowserWindowRequest(url: try url("https://login.example/"), isLink: false)
    let taken = opener.pageOpensWindow(request) { popup }
    #expect(taken)
    let browser = workspace.browser(for: session)
    #expect(browser.tabs.count == 2)
    #expect(browser.activeTab?.page === popup)
    #expect(popup.calls.isEmpty, "The engine loads the window's address itself")
    popup.delegate?.pageClosedItself()
    #expect(browser.tabs.map(\.id) == [opener.id])
  }

  @Test("The microphone and the camera are asked in the session, once for a document")
  func capture() async throws {
    let workspace = workspace()
    let tab = workspace.open(try url("https://meet.example/"), in: session, openedBy: .user)
    let page = try #require(tab.page as? FakePage)
    page.commit("https://meet.example/")

    func ask(_ answer: BrowserPermissionAnswer) async -> BrowserMediaDecision {
      async let decision = tab.decideCapture(
        BrowserMediaRequest.cameraAndMicrophone, site: "https://meet.example", isOnScreen: true)
      while workspace.pendingRequests.isEmpty { await Task.yield() }
      let request = workspace.pendingRequests[0]
      #expect(
        request.kind
          == .effect(
            .capture(.cameraAndMicrophone, site: "https://meet.example", byAgent: false)))
      workspace.answer(request, with: answer)
      return await decision
    }

    #expect(await ask(.deny) == .deny)
    #expect(await ask(.allowOnce) == .grant)
    // The same document asks again: already answered.
    #expect(
      await tab.decideCapture(
        BrowserMediaRequest.cameraAndMicrophone, site: "https://meet.example", isOnScreen: true)
        == .grant)
    // Another document of the site: asked again.
    page.commit("https://meet.example/other")
    #expect(await ask(.deny) == .deny)
    // Out of sight, nobody could answer.
    #expect(await tab.decideCapture(BrowserMediaRequest.camera, isOnScreen: false) == .deny)
  }

  @Test("The Mac keeps WebKit's question, and never gives the camera")
  func macRules() async throws {
    engine.mediaRules = .mac
    let tab = workspace().open(try url("https://meet.example/"), in: session, openedBy: .user)
    #expect(
      await tab.decideCapture(BrowserMediaRequest.microphone, isOnScreen: true) == .prompt)
    #expect(await tab.decideCapture(BrowserMediaRequest.camera, isOnScreen: true) == .deny)
  }

  @Test("Ctrl and the middle button open a link in a new tab, only after a press")
  func newTabGesture() throws {
    let workspace = workspace()
    let tab = workspace.open(try url("https://example.com/"), in: session, openedBy: .user)
    let page = try #require(tab.page as? FakePage)
    page.commit("https://example.com/")
    var link = BrowserNavigation(
      url: try url("https://example.com/a"), isMainFrame: true, isLink: true,
      modifiers: .command, button: .primary, followsPress: false,
      pageURL: try url("https://example.com/"), sourceSite: { "https://example.com" })
    #expect(tab.decideNavigation(link) == .allow)
    link.followsPress = true
    #expect(tab.decideNavigation(link) == .cancel)
    #expect(workspace.browser(for: session).tabs.count == 2)
  }

  @Test("Another application's address needs a press of the user's")
  func applicationAddress() throws {
    let tab = workspace().open(try url("https://example.com/"), in: session, openedBy: .user)
    let address = try url("zoommtg://join")
    var navigation = BrowserNavigation(
      url: address, isMainFrame: true, isLink: true, followsPress: false, pageURL: nil,
      sourceSite: { "https://example.com" })
    #expect(tab.decideNavigation(navigation) == .cancel)
    navigation.followsPress = true
    #expect(
      tab.decideNavigation(navigation)
        == .openApplication(
          address, .pageApplication(address, site: "https://example.com")))
  }

  @Test("A tab an agent drives comes back to the user for a click or typed text alone (#241)")
  func handsTabBack() {
    #expect(BrowserPress.handsTabBack(button: .primary, modifiers: []))
    #expect(!BrowserPress.handsTabBack(button: .primary, modifiers: .command))
    #expect(!BrowserPress.handsTabBack(button: .other, modifiers: []))
    #expect(BrowserPress.handsTabBack(typing: "a", modifiers: .shift))
    #expect(BrowserPress.handsTabBack(typing: "@", modifiers: [.command, .option]))
    #expect(!BrowserPress.handsTabBack(typing: "a", modifiers: .command))
    #expect(!BrowserPress.handsTabBack(typing: " ", modifiers: []))
    #expect(!BrowserPress.handsTabBack(typing: "\u{0}", modifiers: []))
    #expect(!BrowserPress.handsTabBack(typing: nil, modifiers: []))
  }

  @Test("A long press allows what follows its release")
  func longPress() {
    var press = BrowserPress()
    let start = ContinuousClock.now
    press.note(modifiers: [], at: start)
    #expect(!press.allows([], at: start + .seconds(3)))
    press.release(at: start + .seconds(3))
    #expect(press.allows([], at: start + .seconds(3)))
    press.spend()
    press.release(at: start + .seconds(3))
    #expect(!press.allows([], at: start + .seconds(3)))
  }

  @Test("What an engine fails with is said as the Mac says it")
  func failures() throws {
    let workspace = workspace()
    let local = workspace.open(try url("http://localhost:3000/"), in: session, openedBy: .user)
    local.pageFailed(BrowserPageFailure(.cancelled, reason: ""))
    #expect(local.failure == nil)
    local.pageFailed(BrowserPageFailure(.cannotConnect, reason: "refused"))
    #expect(local.failure == .serverNotStarted(origin: "localhost:3000"))
    #expect(local.isRetrying)
    local.stopRetrying()
    let secure = workspace.open(
      try url("https://localhost:3443/"), in: session, openedBy: .user)
    secure.pageFailed(BrowserPageFailure(.insecure, reason: "self-signed"))
    #expect(secure.failure == .insecure(host: "localhost", isLocal: true))
    secure.acceptInsecureCertificate()
    let page = try #require(secure.page as? FakePage)
    #expect(page.calls.contains("accept localhost"))
  }

  @Test("A file is saved under a name every system takes")
  func downloadNames() {
    #expect(BrowserDownloadNames.safeName("../../report.pdf") == "report.pdf")
    #expect(BrowserDownloadNames.safeName("") == "download")
    #expect(BrowserDownloadNames.windowsName("a:b?.txt") == "a_b_.txt")
    #expect(BrowserDownloadNames.windowsName("con.txt") == "_con.txt")
    #expect(BrowserDownloadNames.windowsName("COM1") == "_COM1")
    #expect(BrowserDownloadNames.windowsName("comet.txt") == "comet.txt")
    #expect(BrowserDownloadNames.windowsName("name. .") == "name")
  }

  @Test("Each project keeps its cookies in a folder of its own, and clearing leaves those in use")
  func profileFolders() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("vibe-profiles-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let folders = BrowserProfileFolders(root: root)
    let first = BrowserProject(folder: "/work/a")
    let second = BrowserProject(folder: "/work/b")
    for project in [first, second] {
      BrowserProfileFolders.make(folders.data(of: project))
      BrowserProfileFolders.make(folders.cache(of: project))
    }
    #expect(folders.data(of: first) != folders.data(of: second))
    folders.remove(keeping: [first])
    #expect(FileManager.default.fileExists(atPath: folders.data(of: first).path))
    #expect(!FileManager.default.fileExists(atPath: folders.data(of: second).path))
  }

  @Test("What a script gives is read from its JSON")
  func scriptValues() throws {
    #expect(try BrowserScriptFailure.value(ofJSON: "\"a\"") as? String == "a")
    #expect(try BrowserScriptFailure.value(ofJSON: "[1,2]") as? [Int] == [1, 2])
    #expect(try BrowserScriptFailure.value(ofJSON: "null") == nil)
    #expect(try BrowserScriptFailure.value(ofJSON: nil) == nil)
    let entry = BrowserConsoleEntry(json: #"{"level":"warn","text":"careful"}"#)
    #expect(entry?.level == .warn && entry?.text == "careful")
    #expect(BrowserConsoleEntry(json: #""posted by the page""#) == nil)
  }

  @Test("A press allows what asks with its keys, for a second, until it is spent")
  func presses() {
    var press = BrowserPress()
    let now = ContinuousClock.now
    #expect(!press.allows([], at: now))
    press.note(modifiers: .command, at: now)
    #expect(press.allows(.command, at: now + .milliseconds(500)))
    #expect(!press.allows([], at: now + .milliseconds(500)))
    #expect(!press.allows(.command, at: now + .milliseconds(1_100)))
    press.spend()
    #expect(!press.allows(.command, at: now))
  }
}

@Suite("What the engines of Windows and Linux say, in the Mac's words (#507)")
struct BrowserEngineSupportTests {
  @Test("A script that throws says its own words, without Chromium's stack")
  func devTools() {
    let thrown: [String: Any] = [
      "text": "Uncaught",
      "exception": ["description": "Error: e12 is stale.\n    at Object.click (<anonymous>:3:9)"],
    ]
    #expect(BrowserScriptFailure(devTools: thrown).message == "Error: e12 is stale.")
    #expect(
      BrowserScriptFailure(devTools: ["text": "Uncaught", "exception": ["value": "no"]]).message
        == "no")
    let syntax = BrowserScriptFailure(devTools: [
      "exception": ["description": "SyntaxError: Illegal return statement"]
    ])
    #expect(syntax.isSyntaxError)
    #expect(!BrowserScriptFailure(devTools: thrown).isSyntaxError)
  }

  @Test("A script that ran and met text that is no JSON is not run again")
  func syntaxErrorOfAScriptThatRan() {
    let parsed: [String: Any] = [
      "text": "Uncaught",
      "exception": [
        "description": "SyntaxError: Unexpected token\n    at JSON.parse (<anonymous>)"
      ],
    ]
    let answered: [String: Any] = [
      "text": "Uncaught (in promise)",
      "exception": ["description": "SyntaxError: Unexpected token '<' is not valid JSON"],
    ]
    #expect(!BrowserScriptFailure(devTools: parsed).isSyntaxError)
    #expect(!BrowserScriptFailure(devTools: answered).isSyntaxError)
    #expect(
      !BrowserScriptFailure(webKitGTK: "SyntaxError: JSON Parse error: Unexpected EOF")
        .isSyntaxError)
  }

  @Test("A file of another computer is told from one of this computer")
  func filesElsewhere() throws {
    for address in ["file://server/share/a.html", "file:////server/share/a.html"] {
      #expect(try #require(URL(string: address)).isFileElsewhere)
    }
    for address in ["file:///C:/a.html", "file://localhost/a.html", "https://server/a.html"] {
      #expect(try !#require(URL(string: address)).isFileElsewhere)
    }
  }

  @Test("WebKitGTK's place before the words is left out, an address in them is not")
  func webKitGTK() {
    #expect(
      BrowserScriptFailure(webKitGTK: "http://127.0.0.1:8506/one:3:12: Error: stale").message
        == "Error: stale")
    #expect(
      BrowserScriptFailure(webKitGTK: "SyntaxError: Unexpected token ';'").isSyntaxError)
    #expect(
      BrowserScriptFailure(webKitGTK: "Error: see http://a.example:80/").message
        == "Error: see http://a.example:80/")
  }

  @Test("A picture's size is read from its first chunk")
  func picture() {
    let head: [UInt8] = [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
      0, 0, 5, 0, 0, 0, 3, 32,
    ]
    let size = BrowserPicture.size(ofPNG: Data(head))
    #expect(size?.width == 1_280)
    #expect(size?.height == 800)
    #expect(BrowserPicture.size(ofPNG: Data("not a picture at all, really".utf8)) == nil)
  }

  @Test("What Chromium's network says tells a server not started from the rest")
  func netErrors() {
    let refused = BrowserPageFailure(netError: "net::ERR_CONNECTION_REFUSED")
    #expect(refused == BrowserPageFailure(.cannotConnect, reason: "ERR_CONNECTION_REFUSED"))
    #expect(BrowserPageFailure(netError: "net::ERR_ABORTED").kind == .cancelled)
    #expect(BrowserPageFailure(netError: "net::ERR_NAME_NOT_RESOLVED").kind == .unreachable)
    #expect(BrowserPageFailure(netError: "net::ERR_CERT_DATE_INVALID").kind == .insecure)
    #expect(BrowserPageFailure(netError: "net::ERR_UNSAFE_PORT").kind == .other)
  }

  #if !canImport(Darwin)
    @Test("What a script gives keeps its numbers and its booleans apart")
    func values() throws {
      let value = try BrowserScriptFailure.value(ofJSON: #"[1, 0, true, null, "a", {"n": 2.5}]"#)
      let json = JSONValue(any: value)
      #expect(json == [1, 0, true, .null, "a", ["n": .number(2.5)]])
      #expect(JSONValue(any: nil) == .null)
    }
  #endif
}
