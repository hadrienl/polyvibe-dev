import Foundation
import VibeApplication
import VibeDomain

/// Every session's web view, as the application model drives it (#492): the platform's web
/// engine stays behind it.
@MainActor
public protocol WebBrowsing: TicketPageReading {
  var preferences: any BrowserPreferences { get }
  /// The name of the tab group an aside's pages gather in (#677), in the user's language.
  var asideGroupName: String { get set }
  /// The session on screen, asked by the web view when an agent opens a page.
  var selectedSessionID: (@MainActor () -> SessionID?)? { get set }
  var agentDidOpenPage: (@MainActor (SessionID) -> Void)? { get set }
  var visibilityDidChange: (@MainActor (SessionID) -> Void)? { get set }

  func sessionBrowser(for id: SessionID) -> any SessionWebBrowsing
  func isVisible(_ id: SessionID) -> Bool
  func setVisible(_ isVisible: Bool, for id: SessionID)
  func sessionDidAppear(_ id: SessionID)
  func updateTicket(
    stored: SessionTicket?, branch: String?, repository: RepositoryWebAddress?, for id: SessionID)
  func release(_ id: SessionID)
  /// Opens a page in a new tab of the session, brought to the front.
  func openTab(_ url: URL, in id: SessionID, openedBy: BrowserTab.Opener)
  /// Opens a blank page in a new tab of the session, brought to the front.
  func openBlankTab(in id: SessionID)
  func openLink(_ url: URL, in id: SessionID)
  func close(_ tabID: BrowserTabID, in id: SessionID)
  /// Whether a page of the session waits for the user to allow something (camera, microphone…).
  func hasPermissionRequests(for id: SessionID) -> Bool
  /// The sites an agent may always act on, as the user allowed them (#239).
  var grants: Set<String> { get }
  func revokeGrant(_ key: String)
  /// Forgets every cookie, cache and storage of the pages.
  func clearBrowsingData() async
}

/// The web view of one session (#492).
@MainActor
public protocol SessionWebBrowsing: AnyObject {
  var activeTabDriving: (any WebTabDriving)? { get }
  var hasUnseenAgentPage: Bool { get }
  func activateNeighbour(offset: Int)
}

/// A tab of a session's web view (#492).
@MainActor
public protocol WebTabDriving: AnyObject {
  var id: BrowserTabID { get }
  var url: URL { get }
  var isBlank: Bool { get }
  var isPinnedTicket: Bool { get }
  func nameDevice(_ name: String)
  /// Makes the tab's page view, if it has none yet, so that a page can be loaded in it.
  func prepareWebView()
  func load(_ url: URL)
  func reload(ignoringCache: Bool)
  func goBack()
  func goForward()
}
