import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

@Suite("Open Quickly: what the pages say (#811)")
struct QuickOpenPagesTests {
  private let session = WorkSession(name: "Alpha")

  private func tab(_ title: String) -> BrowserTab {
    BrowserTab(url: URL(string: "https://example.com/\(title)")!, title: title, openedBy: .user)
  }

  private func index(_ pages: [(BrowserTab, String)]) async -> SessionSearchIndex {
    let index = SessionSearchIndex()
    await index.update(sessions: [session])
    await index.update(tabs: [session.id: pages.map(\.0)])
    for (tab, text) in pages {
      await index.update(page: .read(text: text, tab: tab.id, session: session.id))
    }
    return index
  }

  @Test("A page answers with the line it was found in, under the tabs that answer by their title")
  func findsInPages() async {
    let invoice = tab("Invoice")
    let other = tab("Other")
    let index = await index([
      (invoice, "An invoice"),
      (other, "Première ligne\r\n\n  Résumé : l'invoice de décembre est prête\nFin"),
    ])
    let answer = await index.search("INVOICE")
    #expect(answer.tabs.map(\.id) == [invoice.id])
    #expect(answer.pages.map(\.id) == [other.id])
    #expect(answer.pages.first?.excerpt == "Résumé : l'invoice de décembre est prête")

    // Words of different lines, without accents; all of them have to be there.
    #expect(await index.search("resume premiere").pages.map(\.id) == [other.id])
    #expect(await index.search("resume zebra").pages.isEmpty)
    // Two letters are in every page.
    #expect(await index.search("de").pages.isEmpty)
  }

  @Test("A tab closed, a session released and the data cleared take the text with them")
  func forgets() async {
    let first = tab("First")
    let second = tab("Second")
    let index = await index([(first, "zebra one"), (second, "zebra two")])
    #expect(await index.search("zebra").pages.count == 2)

    await index.update(page: .closed(tab: first.id))
    #expect(await index.search("zebra").pages.map(\.id) == [second.id])
    await index.update(page: .released(session: session.id))
    #expect(await index.pageTextCost == 0)

    await index.update(page: .read(text: "zebra", tab: first.id, session: session.id))
    await index.update(page: .cleared)
    #expect(await index.pageTextCost == 0)

    // Gone from the web view without a word.
    await index.update(page: .read(text: "zebra", tab: first.id, session: session.id))
    await index.update(tabs: [session.id: [second]])
    #expect(await index.pageTextCost == 0)
  }

  @Test("The memory is bounded: a page is cut, and the pages read longest ago go first")
  func bounded() {
    var texts = PageTexts(totalLimit: 1_000)
    let ids = (0..<4).map { _ in BrowserTabID() }
    let text = String(repeating: "a", count: 200)
    for id in ids.prefix(2) { texts.apply(.read(text: text, tab: id, session: session.id)) }
    // Read again, the first is no longer the oldest.
    texts.apply(.read(text: text, tab: ids[0], session: session.id))
    texts.apply(.read(text: text, tab: ids[2], session: session.id))
    #expect(Set(texts.pages.keys) == [ids[0], ids[2]])
    #expect(texts.cost == 800)

    var large = PageTexts()
    for (id, page) in [
      (ids[0], String(repeating: "word and word\n", count: 100_000)),
      (ids[1], String(repeating: "é", count: 1_000_000)),
    ] {
      large.apply(.read(text: page, tab: id, session: session.id))
      let kept = large.pages[id]?.text.text.utf8.count ?? 0
      #expect(kept > 50_000 && kept <= PageTexts.pageLimit)
    }
  }

  #if DEBUG
    static let budget = Duration.milliseconds(50)
  #else
    static let budget = Duration.milliseconds(16)
  #endif

  /// Opt-in, `VIBE_PERFORMANCE=1`, like the other budgets.
  @Test(
    "Searching fifty full pages stays under a frame",
    .enabled(if: ProcessInfo.processInfo.environment["VIBE_PERFORMANCE"] != nil))
  func performance() async {
    let clock = ContinuousClock()
    let pages = (0..<60).map { number in
      (
        tab("Page \(number)"),
        (0..<6_000).map { "Line \($0) of page \(number), reviewed" }.joined(separator: "\n")
      )
    }
    var built: SessionSearchIndex?
    let reading = await clock.measure { built = await index(pages) }
    guard let index = built else { return }
    print("Page texts: 60 pages read in \(reading), \(await index.pageTextCost) bytes kept")
    for typed in ["zebra", "reviewed", "line 5000 reviewed", "reviewed zebra"] {
      let elapsed = await clock.measure { _ = await index.search(typed) }
      print("Page texts, \"\(typed)\": \(elapsed)")
      #expect(elapsed < Self.budget, "\(typed): \(elapsed)")
    }
  }
}
