import Foundation
import VibeDomain

/// A tab of a session's web view that answers a query (#810).
public struct QuickOpenTab: Hashable, Sendable, Identifiable {
  public let sessionID: SessionID
  public let id: BrowserTabID
  /// The page's title, or its address while it has none.
  public let title: String
  /// The site, as the web view names it: `github.com`, `localhost:5173`.
  public let site: String
  /// A piece of its page around what matched, when only the page's text answers (#811).
  public let excerpt: String?
  /// The words to set in bold.
  public let highlights: [String]

  public init(
    sessionID: SessionID, id: BrowserTabID, title: String, site: String, excerpt: String? = nil,
    highlights: [String]
  ) {
    self.sessionID = sessionID
    self.id = id
    self.title = title
    self.site = site
    self.excerpt = excerpt
    self.highlights = highlights
  }
}

/// A tab as the search reads it, folded once.
struct IndexedTab: Sendable {
  /// An address is only searched so far: one that carries its page, or a token, is no use past it.
  static let addressLimit = 2_000

  let id: BrowserTabID
  let title: String
  let site: String
  let foldedTitle: FoldedText
  /// The title and the address together, for words typed across both.
  let everything: FoldedText

  /// `nil` for a tab that shows no page: a new tab, a simulator.
  init?(_ tab: BrowserTab) {
    guard let scheme = tab.url.scheme?.lowercased(), scheme != "about", scheme != "vibe-device"
    else { return nil }
    let hasAddress = scheme != "data" && scheme != "blob"
    let address =
      hasAddress
      ? String(
        (tab.url.absoluteString.removingPercentEncoding ?? tab.url.absoluteString)
          .prefix(Self.addressLimit)) : ""
    id = tab.id
    site = BrowserOrigin(url: tab.url)?.description ?? scheme
    if !tab.title.isEmpty {
      title = tab.title
    } else {
      title = tab.url.isFileURL ? tab.url.lastPathComponent : (hasAddress ? address : site)
    }
    foldedTitle = FoldedText(folded: Array(Folding.fold(title).utf8))
    everything = FoldedText(
      folded: foldedTitle.bytes + [0x0A] + Array(Folding.fold(address).utf8))
  }
}

/// What is looked for in the tabs: every word typed, in the title or the address.
struct TabMatcher {
  let words: [String]
  private let needles: [[UInt8]]

  /// `nil` when a word is too short to tell one tab from another.
  init?(_ query: QuickOpenQuery) {
    let words = query.text.split(whereSeparator: \.isWhitespace).map(String.init)
    let needles = words.map { Array(Folding.fold(Self.bare($0)).utf8) }
    guard !needles.isEmpty,
      needles.allSatisfy({ $0.count >= SessionSearchIndex.longTextMinimum })
    else { return nil }
    self.words = words
    self.needles = needles
  }

  func isInTitle(of tab: IndexedTab) -> Bool { tab.foldedTitle.containsAll(needles) }
  func matches(_ tab: IndexedTab) -> Bool { tab.everything.containsAll(needles) }

  /// An address pasted, without what two copies of it may differ by: its scheme, `www.`, a slash at
  /// its end.
  private static func bare(_ word: String) -> String {
    guard let scheme = word.range(of: "://") else { return word }
    var address = word[scheme.upperBound...]
    if address.lowercased().hasPrefix("www.") { address = address.dropFirst(4) }
    while address.hasSuffix("/") { address = address.dropLast() }
    return address.isEmpty ? word : String(address)
  }
}
