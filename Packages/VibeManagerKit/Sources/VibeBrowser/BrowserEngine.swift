import Foundation
import VibeApplication
import VibeDomain

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

/// What draws the pages of the web view (#506): WebKit on the Mac, WebView2 on Windows, WebKitGTK
/// on Linux. The tabs, what an agent may do in them, the questions asked and what is kept are the
/// same everywhere, above it.
@MainActor
public protocol BrowserEngine: AnyObject {
  /// How a page that asks for the microphone or the camera is answered with this engine.
  var mediaRules: BrowserMediaCapture.Rules { get }
  /// A page with nothing loaded yet. `project` chooses its cookies, where the engine keeps those of
  /// each project apart.
  func makePage(in project: BrowserProject) -> any BrowserPage
  /// Forgets every cookie, cache and storage of the pages.
  func clearBrowsingData() async
}

/// Where a script runs: in the page's own world, or in one the page does not see.
public enum BrowserScriptWorld: Sendable {
  /// The page's own, where its variables are.
  case page
  /// The agent's helpers (`PageScripts.agent`).
  case agent
  /// The application's, for what it reads itself: a title.
  case application
}

/// One page of an engine. It belongs to its tab (`BrowserTabModel`), which it tells what happens
/// through `delegate`.
@MainActor
public protocol BrowserPage: AnyObject {
  /// Held weakly: the tab holds the page.
  var delegate: (any BrowserPageDelegate)? { get set }
  /// The address of the page as the engine has it; `nil` when it never loaded one.
  var address: URL? { get }
  var isLoadingPage: Bool { get }
  /// The page is shown in a window, rather than waiting out of sight.
  var isOnScreen: Bool { get }

  func load(_ url: URL)
  func reload(ignoringCache: Bool)
  func stopLoading()
  func goBack()
  func goForward()
  /// Lets this page load from a host whose certificate is not trusted, for the page's life.
  func acceptCertificate(ofHost host: String)
  /// What an expression gives, as `JSONSerialization` would: `String`, `NSNumber`, `[Any]`, …
  func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any?
  /// Runs the body of an asynchronous function whose parameters are `arguments`.
  func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
    -> Any?
  /// A picture of the page as it shows, in PNG.
  func capture() async throws -> Data
  /// The user's last press in the page allows nothing more (#289).
  func spendPress()
  /// The page is let go: it stops, and says nothing any more.
  func close()
}

/// What a page tells its tab, and asks it.
@MainActor
public protocol BrowserPageDelegate: AnyObject {
  func pageTitleChanged(_ title: String?)
  func pageAddressChanged(_ url: URL?)
  func pageLoadingChanged(_ isLoading: Bool)
  func pageProgressChanged(_ progress: Double)
  func pageHistoryChanged(canGoBack: Bool, canGoForward: Bool)
  func pageStartedNavigation()
  /// The page now holds the document of `url`.
  func pageCommitted(_ url: URL?)
  func pageFinishedNavigation()
  func pageFailed(_ failure: BrowserPageFailure)
  /// The process that draws the page stopped.
  func pageCrashed()
  /// The HTTP status of the page's own document, `nil` for what is not HTTP.
  func pageAnswered(status: Int?)
  func pageLogged(_ entry: BrowserConsoleEntry)
  /// The user clicked in the page or typed into it.
  func userDidInteract()
  /// Whether the page may go where it asks. Answered at once; `.openApplication` is then handed to
  /// `openApplication(_:_:)`, which asks the user.
  func decideNavigation(_ navigation: BrowserNavigation) -> BrowserNavigationDecision
  // Opens outside: once the user said yes to the question it asks.
  func openApplication(_ url: URL, _ effect: BrowserAgentEffect) async
  /// A page opens a window: `make` gives the engine's page for it, tied to its opener, which
  /// becomes a tab. `false`: no page was taken — the address was opened in a tab of its own, or
  /// nothing was.
  func pageOpensWindow(_ window: BrowserWindowRequest, make: () -> any BrowserPage) -> Bool
  /// The page closed its own window.
  func pageClosedItself()
  /// `site`: who asks, a frame's rather than the tab's.
  func decideCapture(_ request: BrowserMediaRequest, site: String?, isOnScreen: Bool) async
    -> BrowserMediaDecision
  /// Whether what the page saves or opens is asked first: read when a download starts, not when its
  /// answer arrives.
  var asksBeforeEffects: Bool { get }
  /// Where a download goes, once the user agreed when it must be asked; `nil` refuses it.
  func downloadDestination(suggested name: String, asks: Bool) async -> URL?
}

/// A navigation a page asks for.
@MainActor
public struct BrowserNavigation {
  public var url: URL
  /// The page's own document, rather than a frame's.
  public var isMainFrame: Bool
  /// It opens in this page: `false` for a link meant for a new window, decided when the window is
  /// asked for.
  public var hasTarget: Bool
  /// A link was followed.
  public var isLink: Bool
  public var modifiers: BrowserLinkGesture.Modifiers
  public var button: BrowserLinkGesture.Button
  /// It follows a press of the user's, with the same keys: never a click the page's script made.
  public var followsPress: Bool
  public var isDownload: Bool
  /// The page that asks.
  public var pageURL: URL?
  /// The site of the frame that asks, as a person reads it.
  public var sourceSite: () -> String

  public init(
    url: URL, isMainFrame: Bool, hasTarget: Bool = true, isLink: Bool,
    modifiers: BrowserLinkGesture.Modifiers = [], button: BrowserLinkGesture.Button = .other,
    followsPress: Bool, isDownload: Bool = false, pageURL: URL?,
    sourceSite: @escaping () -> String
  ) {
    self.url = url
    self.isMainFrame = isMainFrame
    self.hasTarget = hasTarget
    self.isLink = isLink
    self.modifiers = modifiers
    self.button = button
    self.followsPress = followsPress
    self.isDownload = isDownload
    self.pageURL = pageURL
    self.sourceSite = sourceSite
  }
}

public enum BrowserNavigationDecision: Equatable, Sendable {
  case allow
  case download
  case cancel
  /// Cancelled in the page; the address is another application's, and the user is asked.
  // Opens outside: names the decision alone; `openApplication(_:_:)` asks before it opens.
  case openApplication(URL, BrowserAgentEffect)
}

/// A window a page opens.
public struct BrowserWindowRequest: Sendable {
  public var url: URL
  public var isLink: Bool
  public var modifiers: BrowserLinkGesture.Modifiers
  public var button: BrowserLinkGesture.Button

  public init(
    url: URL, isLink: Bool, modifiers: BrowserLinkGesture.Modifiers = [],
    button: BrowserLinkGesture.Button = .other
  ) {
    self.url = url
    self.isLink = isLink
    self.modifiers = modifiers
    self.button = button
  }
}

/// Why an engine could not load a page.
public struct BrowserPageFailure: Error, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Replaced by another navigation, or turned into a download: no failure.
    case cancelled
    /// The host refused the connection.
    case cannotConnect
    case offline
    /// The certificate is not trusted.
    case insecure
    case unreachable
    case other
  }

  public var kind: Kind
  /// The host that failed, when the engine says it.
  public var host: String?
  /// What the engine says of it.
  public var reason: String

  public init(_ kind: Kind, host: String? = nil, reason: String) {
    self.kind = kind
    self.host = host
    self.reason = reason
  }

  /// From what Chromium's network says: `net::ERR_CONNECTION_REFUSED`.
  public init(netError: String) {
    let name = netError.replacingOccurrences(of: "net::", with: "")
    let kind: Kind =
      switch name {
      case "ERR_ABORTED": .cancelled
      case "ERR_CONNECTION_REFUSED": .cannotConnect
      case "ERR_INTERNET_DISCONNECTED": .offline
      case "ERR_NAME_NOT_RESOLVED", "ERR_ADDRESS_UNREACHABLE", "ERR_TIMED_OUT",
        "ERR_CONNECTION_TIMED_OUT", "ERR_CONNECTION_RESET", "ERR_CONNECTION_CLOSED":
        .unreachable
      default: name.hasPrefix("ERR_CERT_") ? .insecure : .other
      }
    self.init(kind, reason: kind == .cancelled ? "" : name)
  }
}

/// The project a page is read for (#506): where an engine keeps the cookies of each project apart,
/// what tells them apart.
///
/// The repository of the session — the main one for a session in a worktree, so that every session
/// of a project is signed in alike.
public struct BrowserProject: Hashable, Sendable {
  /// A name fit for a folder and for a WebView2 profile: letters, digits and dashes.
  public let identifier: String

  /// The pages of no project: a session without a folder, the test of a ticket's address.
  public static let none = BrowserProject(identifier: "default")

  private init(identifier: String) {
    self.identifier = identifier
  }

  public init(folder: String) {
    var path = folder
    #if os(Windows)
      // One folder, whichever way its path was typed.
      path = path.replacingOccurrences(of: "/", with: "\\").lowercased()
    #endif
    while path.count > 1, let last = path.last, last == "/" || last == "\\" { path.removeLast() }
    identifier =
      "project-"
      + SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  public init(session: WorkSession?) {
    guard let repository = session?.repositories.first else {
      self = .none
      return
    }
    self.init(folder: repository.mainRepositoryPath ?? repository.path)
  }
}
