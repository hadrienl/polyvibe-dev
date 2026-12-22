import Foundation
import VibeDomain

/// What happened to the text of the web view's pages, for Open Quickly to follow (#811).
public enum BrowserPageTextChange: Sendable {
  case read(text: String, tab: BrowserTabID, session: SessionID)
  case closed(tab: BrowserTabID)
  /// The session was archived or deleted.
  case released(session: SessionID)
  /// The browsing data was cleared.
  case cleared
}

/// The text of the pages, as the search reads it: in memory only, and bounded. These pages may be
/// private — a mailbox, a ticket: nothing of them is written to the disk.
struct PageTexts {
  struct Page: Sendable {
    let sessionID: SessionID
    let text: FoldedText
    let cost: Int
    /// The larger, the later it was read.
    let order: Int
  }

  /// The bytes kept of one page's text.
  static let pageLimit = 200_000
  private let totalLimit: Int

  private(set) var pages: [BrowserTabID: Page] = [:]
  /// What the pages take, in bytes: their text, and the same folded.
  private(set) var cost = 0
  private var reads = 0

  /// - Parameter totalLimit: the bytes all pages may take together; the ones read longest ago go
  ///   first.
  init(totalLimit: Int = 20_000_000) {
    self.totalLimit = totalLimit
  }

  mutating func apply(_ change: BrowserPageTextChange) {
    switch change {
    case .read(let text, let tab, let session):
      put(text, tab: tab, session: session)
    case .closed(let tab):
      remove(tab)
    case .released(let session):
      for (tab, page) in pages where page.sessionID == session { remove(tab) }
    case .cleared:
      pages = [:]
      cost = 0
    }
  }

  mutating func remove(_ tab: BrowserTabID) {
    if let page = pages.removeValue(forKey: tab) { cost -= page.cost }
  }

  private mutating func put(_ text: String, tab: BrowserTabID, session: SessionID) {
    remove(tab)
    let text = FoldedText(Self.clipped(text))
    guard !text.bytes.isEmpty else { return }
    reads += 1
    let page = Page(
      sessionID: session, text: text, cost: text.text.utf8.count + text.bytes.count, order: reads)
    pages[tab] = page
    cost += page.cost
    while cost > totalLimit, let oldest = pages.min(by: { $0.value.order < $1.value.order }) {
      remove(oldest.key)
    }
  }

  /// Lines ended the same way everywhere, no blank one, and no more than a page may keep.
  private static func clipped(_ text: String) -> String {
    var kept = ""
    var size = 0
    for line in text.split(whereSeparator: \.isNewline) {
      let line = line.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      let count = line.utf8.count + 1
      guard size + count <= pageLimit else {
        // A page of one endless line is cut in it.
        if size == 0 { kept = String(line.prefix(pageLimit / 4)) }
        break
      }
      if size > 0 { kept.append("\n") }
      kept.append(line)
      size += count
    }
    return kept
  }
}

/// What is looked for in the pages: every word typed, somewhere in the same page.
struct PageMatcher {
  /// Bytes, not letters: two of a script that writes a word in one or two are enough.
  static let minimum = 3

  let words: [String]
  private let needles: [[UInt8]]

  init?(_ query: QuickOpenQuery) {
    let words = query.text.split(whereSeparator: \.isWhitespace).map(String.init)
    let needles = words.map { Array(Folding.fold($0).utf8) }
    guard !needles.isEmpty, needles.allSatisfy({ $0.count >= Self.minimum }) else { return nil }
    self.words = words
    self.needles = needles
  }

  func matches(_ page: PageTexts.Page) -> Bool { page.text.containsAll(needles) }

  /// The line of the first word, cut around it.
  func excerpt(of page: PageTexts.Page) -> String {
    let folded = page.text.bytes
    let offset = folded.withUnsafeBytes { haystack -> Int in
      needles[0].withUnsafeBytes { needle in
        guard
          let found = memmem(haystack.baseAddress, haystack.count, needle.baseAddress, needle.count)
        else { return 0 }
        return haystack.baseAddress.map { UnsafeRawPointer(found) - $0 } ?? 0
      }
    }
    // Folding changes the length of a line, never the number of lines.
    let line = folded[..<offset].count { $0 == 0x0A }
    let lines = page.text.text.split(
      separator: "\n", maxSplits: line + 1, omittingEmptySubsequences: false)
    return Excerpt.around(words, in: lines.indices.contains(line) ? String(lines[line]) : "")
  }
}
