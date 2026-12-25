import VibeDomain
import VibePresentation

// The search in the page is WebKit's (#806): the Mac's alone, beside its find bar.
extension AppModel {
  // MARK: - Find in the page

  /// Whether the tab in front shows a page to search: not a simulator, nor a new tab.
  public var canFindInPage: Bool {
    guard isWebViewAvailable, let tab = activeWebTab else { return false }
    return tab.deviceUDID == nil && !tab.isBlank
  }

  /// ⌘F: the search opens over the page and takes the keyboard, the view shown first if it was not.
  public func findInPage() {
    guard canFindInPage, let tab = activeWebTab else {
      beep()
      return
    }
    showWebView()
    tab.find.show()
    isFindFocusPending = true
  }

  /// ⌘G and ⇧⌘G: the next or the previous match, the bar closed or not. With nothing to look for,
  /// the search opens.
  public func findAgainInPage(backwards: Bool = false) {
    guard canFindInPage, let tab = activeWebTab, !tab.find.text.isEmpty else {
      findInPage()
      return
    }
    showWebView()
    Task { if backwards { await tab.find.previous() } else { await tab.find.next() } }
  }

  public func closeFindInPage() {
    activeWebTab?.find.close()
  }

  /// The find bar left the screen. If it held the keyboard — closed, or another tab brought
  /// forward — the page has it next, or the address bar of an empty tab: ⌘W still closes a tab.
  /// Never when the session changed, whose own element takes it.
  func findBarDidDisappear(from id: SessionID) {
    guard isFindFieldFocused else { return }
    isFindFieldFocused = false
    guard id == selectedSessionID, let tab = activeWebTab, !isAddressBarFocused else { return }
    if tab.isBlank { addressBarFocusRequest += 1 } else { webViewFocusRequest += 1 }
  }
}
