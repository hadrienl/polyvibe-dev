import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

@Suite("Open Quickly: the web view's tabs (#810)")
struct QuickOpenTabsTests {
  private func tab(_ url: String, _ title: String = "") -> BrowserTab {
    BrowserTab(url: URL(string: url)!, title: title, openedBy: .user)
  }

  private func session(_ name: String, at time: Double, archived: Bool = false) -> WorkSession {
    let date = Date(timeIntervalSince1970: time)
    return WorkSession(
      name: name, status: archived ? .archived : .closed, createdAt: date, updatedAt: date,
      archivedAt: archived ? date : nil)
  }

  @Test("Every word is found in the title or the address, without case or accents")
  func findsWords() async {
    let alpha = session("Alpha", at: 1)
    let index = SessionSearchIndex()
    await index.update(sessions: [alpha])
    await index.update(tabs: [
      alpha.id: [
        tab("https://github.com/o/r/pull/62", "Résumé des paiements"),
        tab("http://localhost:5173/"),
      ]
    ])

    for typed in ["resume", "PAIEMENTS github", "o/r/pull", "https://www.github.com/o/r/pull/62/"] {
      #expect(await index.search(typed).tabs.map(\.site) == ["github.com"], "\(typed)")
    }
    // Without a title, a tab is named by its address.
    #expect(await index.search("5173").tabs.map(\.title) == ["http://localhost:5173/"])
    #expect(await index.search("resume zebra").tabs.isEmpty)
    // One letter would match nearly every address, and nothing typed lists the sessions alone.
    #expect(await index.search("r").tabs.isEmpty)
    #expect(await index.search("").tabs.isEmpty)
  }

  @Test("Titles come first, then the session last worked in; the tabs are few")
  func ordersAndLimits() async {
    let older = session("Older", at: 1)
    let newer = session("Newer", at: 2)
    let index = SessionSearchIndex()
    await index.update(sessions: [older, newer])
    let inAddress = tab("https://example.com/invoice", "Home")
    let inTitle = tab("https://example.com/1", "Invoice")
    let recent = tab("https://example.com/2", "Invoice")
    await index.update(tabs: [older.id: [inAddress, inTitle], newer.id: [recent]])
    #expect(await index.search("invoice").tabs.map(\.id) == [recent.id, inTitle.id, inAddress.id])

    await index.update(tabs: [
      newer.id: (0..<30).map { tab("https://example.com/\($0)", "Invoice \($0)") }
    ])
    let tabs = await index.search("invoice").tabs
    #expect(tabs.map(\.title) == (0..<SessionSearchIndex.tabLimit).map { "Invoice \($0)" })
  }

  @Test("An archived session's tabs, a new tab and a simulator are left out; a closed tab goes")
  func leavesOut() async {
    let current = session("Current", at: 1)
    let archived = session("Old", at: 2, archived: true)
    let index = SessionSearchIndex()
    await index.update(sessions: [current, archived])
    await index.update(tabs: [
      current.id: [
        tab("about:blank", "Report"), tab("vibe-device://ABC", "Report phone"),
        tab("data:text/html,secretreport", "Page"),
      ],
      archived.id: [tab("https://example.com", "Report")],
    ])
    #expect(await index.search("report").tabs.isEmpty)
    #expect(await index.search("page").tabs.count == 1)

    await index.update(tabs: [current.id: []])
    #expect(await index.search("page").tabs.isEmpty)
  }
}
