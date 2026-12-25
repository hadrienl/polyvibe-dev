import Foundation
import Observation
import VibeApplication
import VibeBrowser
import VibeDomain
import VibePersistence
import VibePresentation

// The web view of Windows and Linux behind the ports of `VibePresentation` (#506), as VibeUI's
// `WebBrowsingPresentation` puts the Mac's.

extension BrowserWorkspace: WebBrowsing {
  public func sessionBrowser(for id: SessionID) -> any SessionWebBrowsing {
    browser(for: id)
  }

  public func restoredSessionBrowser(for id: SessionID) async -> any SessionWebBrowsing {
    await restoredBrowser(for: id)
  }

  public func openTab(_ url: URL, in id: SessionID, openedBy: BrowserTab.Opener) {
    _ = open(url, in: id, openedBy: openedBy)
  }

  public func openBlankTab(in id: SessionID) {
    _ = open(BrowserTabModel.blankPage, in: id, openedBy: .user)
  }

  public func hasPermissionRequests(for id: SessionID) -> Bool {
    !requests(for: id).isEmpty
  }
}

extension SessionBrowser: SessionWebBrowsing {
  public var activeTabDriving: (any WebTabDriving)? { activeTab }

  public func bringForward(_ tabID: BrowserTabID) -> Bool {
    guard tab(tabID) != nil else { return false }
    activate(tabID)
    return true
  }
}

extension BrowserTabModel: WebTabDriving {
  public func prepareWebView() {
    _ = ensurePage()
  }
}

/// Why this computer has no web view: the system's component is not there (#506). Polyvibe says it
/// where the page would be, with what to do.
public struct DesktopWebViewMissing: Error, Equatable, Sendable {
  public enum Component: Equatable, Sendable {
    /// Microsoft Edge WebView2, installed from its page.
    case webView2(download: URL)
    /// WebKitGTK 6.0, installed with the distribution's command.
    case webKitGTK(command: String)
  }

  public let component: Component

  public init(_ component: Component) {
    self.component = component
  }

  /// Microsoft's address of the runtime's small installer, for the browser.
  public static let webView2 = DesktopWebViewMissing(
    .webView2(download: URL(string: "https://go.microsoft.com/fwlink/p/?LinkId=2124703")!))

  /// The command of the distribution `/etc/os-release` names, Debian's by default: Ubuntu is what
  /// Polyvibe supports, the others are told what theirs calls the same library.
  public static func webKitGTK(osRelease: String) -> DesktopWebViewMissing {
    var names: Set<String> = []
    for line in osRelease.split(whereSeparator: \.isNewline) {
      let parts = line.split(separator: "=", maxSplits: 1)
      guard parts.count == 2, parts[0] == "ID" || parts[0] == "ID_LIKE" else { continue }
      let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      names.formUnion(value.split(separator: " ").map(String.init))
    }
    let command: String
    if !names.isDisjoint(with: ["debian", "ubuntu"]) {
      command = "sudo apt install libwebkitgtk-6.0-4"
    } else if !names.isDisjoint(with: ["fedora", "rhel"]) {
      command = "sudo dnf install webkitgtk6.0"
    } else if !names.isDisjoint(with: ["arch"]) {
      command = "sudo pacman -S webkitgtk-6.0"
    } else if !names.isDisjoint(with: ["suse", "opensuse"]) {
      command = "sudo zypper install libwebkitgtk-6_0-4"
    } else {
      command = "sudo apt install libwebkitgtk-6.0-4"
    }
    return DesktopWebViewMissing(.webKitGTK(command: command))
  }
}

/// The engine the application's pages are made with, looked for when the first one is wanted: the
/// system's component may be missing, and be installed while Polyvibe runs. Until it is there, a
/// tab keeps its address and shows nothing; the panel says why.
@MainActor
@Observable
public final class DesktopBrowserEngine: BrowserEngine {
  public let mediaRules = BrowserMediaCapture.Rules.desktop
  /// Set when the component was looked for and is not there.
  public private(set) var missing: DesktopWebViewMissing?
  @ObservationIgnored private let make: @MainActor () throws -> any BrowserEngine
  @ObservationIgnored public private(set) var engine: (any BrowserEngine)?
  /// The component was missing, and is there now.
  @ObservationIgnored var found: @MainActor () -> Void = { /* Set by the panel. */  }

  public init(make: @escaping @MainActor () throws -> any BrowserEngine) {
    self.make = make
  }

  /// Looks for the component, again if it was missing.
  @discardableResult
  public func start() -> (any BrowserEngine)? {
    if let engine { return engine }
    do {
      let engine = try make()
      self.engine = engine
      if missing != nil {
        missing = nil
        // Once the page that found it is made.
        Task { found() }
      }
      return engine
    } catch let reason as DesktopWebViewMissing {
      if missing != reason { missing = reason }
    } catch {
      // `make` gives no other reason.
    }
    return nil
  }

  public func makePage(in project: BrowserProject) -> any BrowserPage {
    start()?.makePage(in: project) ?? MissingPage()
  }

  public func clearBrowsingData() async {
    await start()?.clearBrowsingData()
  }
}

/// The page of a tab opened while the system's component is missing: it loads nothing.
@MainActor
final class MissingPage: BrowserPage {
  /// Read by an agent.
  static let reason =
    "this computer has no web view yet. Polyvibe's web view tells the user what to install."
  weak var delegate: (any BrowserPageDelegate)?
  let address: URL? = nil
  let isLoadingPage = false
  let isOnScreen = false

  // The panel says what is missing. An agent is told by the load that fails (#507).
  func load(_ url: URL) {
    delegate?.pageFailed(BrowserPageFailure(.other, reason: Self.reason))
  }
  func reload(ignoringCache: Bool) { /* No engine. */  }
  func stopLoading() { /* No engine. */  }
  func goBack() { /* No engine. */  }
  func goForward() { /* No engine. */  }
  func acceptCertificate(ofHost host: String) { /* No engine. */  }
  func spendPress() { /* No engine. */  }
  func close() { /* No engine. */  }

  func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? {
    throw BrowserScriptFailure(message: Self.reason)
  }

  func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
    -> Any?
  {
    throw BrowserScriptFailure(message: Self.reason)
  }

  func capture() async throws -> Data {
    throw BrowserScriptFailure(message: Self.reason)
  }
}

/// The web view's preferences, seen to change: the settings window reads its pages under
/// Observation (#499), and the user defaults are not observed.
@MainActor
@Observable
final class DesktopBrowserPreferences: BrowserPreferences {
  @ObservationIgnored private let stored: any BrowserPreferences

  init(_ stored: any BrowserPreferences) {
    self.stored = stored
    givesAgentsWebView = stored.givesAgentsWebView
    showsWebViewWhenAgentOpensPage = stored.showsWebViewWhenAgentOpensPage
    links = stored.links
  }

  var givesAgentsWebView: Bool { didSet { stored.givesAgentsWebView = givesAgentsWebView } }
  var showsWebViewWhenAgentOpensPage: Bool {
    didSet { stored.showsWebViewWhenAgentOpensPage = showsWebViewWhenAgentOpensPage }
  }
  var links: LinkDestination { didSet { stored.links = links } }
}

/// Hands a page or a mail address to the system, through the window's hook. A page file is not
/// handed: neither system lets it be opened by the browser by name, and its own program may run it.
struct HookOpener: ExternalOpener {
  let openURL: @MainActor (URL) -> Void

  @MainActor func open(_ opening: ExternalOpening) -> Bool {
    switch opening {
    case .inBrowser(let url):
      guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
      // Opens outside: a page, which `ExternalOpening.plan(for:)` allowed.
      openURL(url)
      return true
    case .withMailApplication(let url):
      // Opens outside: a mail address, which `ExternalOpening.plan(for:)` allowed.
      openURL(url)
      return true
    }
  }
}

/// A vault made when it is first read, away from the window: finding out whether a Secret Service
/// answers may start one.
final class DeferredBrowserGrantVault: BrowserGrantVault, @unchecked Sendable {
  private let lock = NSLock()
  private let make: @Sendable () -> any BrowserGrantVault
  private var made: (any BrowserGrantVault)?

  init(_ make: @escaping @Sendable () -> any BrowserGrantVault) { self.make = make }

  private var vault: any BrowserGrantVault {
    lock.withLock {
      if let made { return made }
      let vault = make()
      made = vault
      return vault
    }
  }

  func open() throws -> BrowserGrantVaultContent { try vault.open() }
  func save(_ data: Data) throws { try vault.save(data) }
}
