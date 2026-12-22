import Foundation
import VibeApplication
import VibeDomain
import WebKit

/// The text of the pages, read for Open Quickly (#811): once a page has loaded, when it leaves the
/// screen, and before it is let go. It is handed over, never kept here.
extension BrowserWorkspace {
  /// A page draws what it fetched a moment after it says it has loaded.
  static let pageTextDelay: Duration = .seconds(1)
  /// The most asked of a page, in characters; the index keeps less of it if it must.
  static let pageTextLimit = 200_000

  /// Reads a page in a moment. Asked again meanwhile — an address or a title that keeps changing —
  /// it is read once.
  func schedulePageText(of tab: BrowserTabModel, in id: SessionID) {
    guard pageTextDidChange != nil, pageTextTasks[tab.id] == nil else { return }
    pageTextTasks[tab.id] = Task { [weak self, weak tab] in
      try? await Task.sleep(for: Self.pageTextDelay)
      guard let self, let tab else { return }
      self.pageTextTasks[tab.id] = nil
      await self.readPageText(of: tab, in: id)
    }
  }

  func readPageText(of tab: BrowserTabModel, in id: SessionID) async {
    guard pageTextDidChange != nil else { return }
    let clearings = pageTextClearings
    guard let text = await tab.readText(limit: Self.pageTextLimit),
      // Cleared, archived or closed while the page answered: its text is not wanted any more.
      clearings == pageTextClearings, existingBrowser(for: id)?.tab(tab.id) === tab
    else { return }
    pageTextDidChange?(.read(text: text, tab: tab.id, session: id))
  }

  /// Reads again the page in front of a session: what it says now, not when it loaded.
  public func refreshPageText(of id: SessionID) async {
    guard let tab = existingBrowser(for: id)?.activeTab, tab.isLoaded else { return }
    await readPageText(of: tab, in: id)
  }

  func forgetPageText(of tab: BrowserTabID) {
    pageTextTasks.removeValue(forKey: tab)?.cancel()
    pageTextDidChange?(.closed(tab: tab))
  }

  /// Forgets every cookie, cache and storage of the pages, and what Open Quickly knew of them:
  /// Settings › Web View › Clear.
  public func clearBrowsingData() async {
    pageTextClearings += 1
    pageTextDidChange?(.cleared)
    await configuration.clearBrowsingData()
  }
}
