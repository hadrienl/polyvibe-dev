import Foundation
import VibeBrowser
import VibeDomain
import VibePresentation

// The Mac's web view behind the ports of `VibePresentation` (#492): WebKit, through VibeBrowser.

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
    _ = ensureWebView()
  }
}

extension AppModel {
  /// Every session's web view (#69), as the Mac draws it. Absent in a workspace assembled
  /// without it: no web view is offered, and a link clicked in a terminal opens in the default
  /// browser.
  public var browser: BrowserWorkspace? {
    webBrowsing as? BrowserWorkspace
  }

  /// The selected session's web view, when there is one — and when it is on screen: under a new
  /// session's draft, the Web menu has no page to act on (#177).
  public var selectedBrowser: SessionBrowser? {
    selectedSessionBrowser as? SessionBrowser
  }

  /// The tab in front of the selected session.
  public var activeWebTab: BrowserTabModel? {
    activeTabDriving as? BrowserTabModel
  }
}
