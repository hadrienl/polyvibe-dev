import Foundation
import Markdown
import VibeApplication

/// A piece of text inside a block, with its emphasis.
public struct InlineRun: Hashable, Sendable {
  public var text: String
  public var isBold = false
  public var isItalic = false
  public var isCode = false
  public var isStrikethrough = false
  /// Web and mail links open normally, a `SessionLink` shows its session; local targets are only revealed in Finder (ADR 0025).
  public var link: URL?
  /// A local launcher, rendered as an explicit command action rather than a URL.
  public var commandPath: String?
  /// Identifies a source link within its paragraph, including its styled runs.
  package var commandLinkID: Int?

  public init(text: String) {
    self.text = text
  }
}

public struct MarkdownListItem: Hashable, Sendable {
  /// `true` or `false` for a task list item, `nil` for a plain one.
  public var checkbox: Bool?
  public var blocks: [MarkdownBlock]
}

/// What a message is made of, parsed once and drawn by the views of each platform: SwiftUI's on
/// the Mac, the text views of Windows and Linux (#495).
public indirect enum MarkdownBlock: Hashable, Sendable {
  case heading(level: Int, runs: [InlineRun])
  case paragraph([InlineRun])
  case list(ordered: Bool, start: Int, items: [MarkdownListItem])
  case quote([MarkdownBlock])
  case code(language: String?, code: String)
  case table(header: [[InlineRun]], rows: [[[InlineRun]]])
  case rule
}

/// Parses GitHub-flavoured Markdown (swift-markdown, cmark-gfm) into blocks.
///
/// No HTML is interpreted — it is shown as the text it is — and no image is loaded: an image
/// becomes a link to it, which a tracking pixel cannot use.
public enum MarkdownDocument {
  public static func blocks(from text: String) -> [MarkdownBlock] {
    let document = Document(parsing: text, options: [.parseBlockDirectives])
    return document.children.compactMap(block)
  }

  package static func block(_ markup: any Markup) -> MarkdownBlock? {
    switch markup {
    case let heading as Heading:
      return .heading(level: heading.level, runs: runs(heading.children))
    case let paragraph as Paragraph:
      return .paragraph(runs(paragraph.children))
    case let list as UnorderedList:
      return .list(ordered: false, start: 1, items: items(list.listItems))
    case let list as OrderedList:
      return .list(ordered: true, start: Int(list.startIndex), items: items(list.listItems))
    case let quote as BlockQuote:
      return .quote(quote.children.compactMap(block))
    case let code as CodeBlock:
      var text = code.code
      if text.hasSuffix("\n") { text.removeLast() }
      return .code(language: code.language.flatMap { $0.isEmpty ? nil : $0 }, code: text)
    case let table as Markdown.Table:
      let header: [[InlineRun]] = table.head.cells.map { runs($0.children) }
      let rows: [[[InlineRun]]] = table.body.rows.map { row in
        row.cells.map { cell -> [InlineRun] in runs(cell.children) }
      }
      return .table(header: header, rows: rows)
    case is ThematicBreak:
      return .rule
    case let html as HTMLBlock:
      return .paragraph([InlineRun(text: html.rawHTML.trimmingCharacters(in: .newlines))])
    default:
      let text = markup.format().trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty ? nil : .paragraph([InlineRun(text: text)])
    }
  }

  package static func items(_ items: some Sequence<ListItem>) -> [MarkdownListItem] {
    items.map { item in
      let checkbox: Bool? = item.checkbox.map { $0 == .checked }
      return MarkdownListItem(checkbox: checkbox, blocks: item.children.compactMap(block))
    }
  }

  package static func runs(_ children: some Sequence<any Markup>) -> [InlineRun] {
    var result: [InlineRun] = []
    for child in children { collect(child, style: InlineRun(text: ""), into: &result) }
    return result
  }

  private static func collect(_ markup: any Markup, style: InlineRun, into runs: inout [InlineRun])
  {
    var run = style
    switch markup {
    case let text as Markdown.Text:
      run.text = text.string
      if run.link == nil {
        let next = text.parent?.child(at: text.indexInParent + 1)
        let isCut = next is Emphasis || next is Strong
        let parts = linkingAddresses(in: run)
        for (index, part) in parts.enumerated() {
          runs.append(
            contentsOf: WrittenPaths.linking(part, isCut: isCut && index == parts.count - 1))
        }
      } else {
        runs.append(run)
      }
    case is SoftBreak:
      run.text = " "
      runs.append(run)
    case is LineBreak:
      run.text = "\n"
      runs.append(run)
    case let code as InlineCode:
      run.text = code.code
      run.isCode = true
      runs.append(contentsOf: WrittenPaths.linking(run))
    case let html as InlineHTML:
      run.text = html.rawHTML
      runs.append(run)
    case let image as Markdown.Image:
      run.text = image.plainText.isEmpty ? (image.source ?? "") : image.plainText
      run.link = safeLink(image.source)
      runs.append(run)
    default:
      if markup is Emphasis { run.isItalic = true }
      if markup is Strong { run.isBold = true }
      if markup is Strikethrough { run.isStrikethrough = true }
      if let link = markup as? Markdown.Link {
        run.link =
          safeLink(link.destination)
          ?? (commandPath(link.destination) == nil ? localLink(link.destination) : nil)
        run.commandPath = commandPath(link.destination)
        run.commandLinkID = run.commandPath == nil ? nil : runs.count
      }
      for child in markup.children { collect(child, style: run, into: &runs) }
    }
  }

  /// A bare address in the text — `https://github.com/o/r/issues/3` an agent wrote as is — is a
  /// link too (#186): the parser only makes one of `<…>` and `[…](…)`. Only what starts with its
  /// scheme: `example.com` alone stays text.
  package static func linkingAddresses(in run: InlineRun) -> [InlineRun] {
    let text = run.text
    guard text.contains("://") else { return [run] }
    var result: [InlineRun] = []
    var cursor = text.startIndex
    for range in addressRanges(in: text) {
      guard range.lowerBound >= cursor else { continue }
      let written = String(text[range])
      let lowered = written.lowercased()
      guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://"),
        let url = safeLink(written)
      else { continue }
      if cursor < range.lowerBound {
        var before = run
        before.text = String(text[cursor..<range.lowerBound])
        result.append(before)
      }
      var link = run
      link.text = written
      link.link = url
      result.append(link)
      cursor = range.upperBound
    }
    guard !result.isEmpty else { return [run] }
    if cursor < text.endIndex {
      var after = run
      after.text = String(text[cursor...])
      result.append(after)
    }
    return result
  }

  #if canImport(Darwin)
    /// Where the addresses are in `text`, as the Mac's data detector finds them.
    package static func addressRanges(in text: String) -> [Range<String.Index>] {
      let whole = NSRange(text.startIndex..., in: text)
      return addressDetector.matches(in: text, range: whole).compactMap {
        Range($0.range, in: text)
      }
    }

    private static let addressDetector: NSDataDetector = {
      do {
        return try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
      } catch {
        preconditionFailure("The link detector could not be made: \(error)")
      }
    }()
  #else
    /// Where the addresses are in `text`, on Windows and Linux, whose Foundation has no data
    /// detector (#495): from `http://` or `https://` at the start of a word to the first space or
    /// character an address does not hold, less the punctuation that ends a sentence and a closing
    /// bracket that was not opened in the address — what the Mac's detector leaves out too.
    package static func addressRanges(in text: String) -> [Range<String.Index>] {
      var ranges: [Range<String.Index>] = []
      var index = text.startIndex
      while index < text.endIndex {
        guard let found = nextScheme(in: text, from: index) else { break }
        var end = found
        while end < text.endIndex, isAddressCharacter(text[end]) {
          end = text.index(after: end)
        }
        end = trimmedEnd(of: text, from: found, to: end)
        if let schemeEnd = text.range(of: "://", range: found..<end)?.upperBound, schemeEnd < end {
          ranges.append(found..<end)
        }
        index = max(end, text.index(after: found))
      }
      return ranges
    }

    /// The next `http://` or `https://` at the start of a word.
    private static func nextScheme(in text: String, from start: String.Index) -> String.Index? {
      var index = start
      while let found = text.range(
        of: "http", options: .caseInsensitive, range: index..<text.endIndex)
      {
        let next = text[found.upperBound...].prefix(4).lowercased()
        let isScheme = next.hasPrefix("://") || next.hasPrefix("s://")
        let before =
          found.lowerBound == text.startIndex
          ? nil : text[text.index(before: found.lowerBound)]
        let startsWord = before.map { !$0.isLetter && !$0.isNumber } ?? true
        if isScheme && startsWord { return found.lowerBound }
        index = found.upperBound
      }
      return nil
    }

    private static func isAddressCharacter(_ character: Character) -> Bool {
      !character.isWhitespace && !"<>\"`{}|\\^".contains(character)
        && !character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// The end of the address, without the punctuation that follows it in a sentence.
    private static func trimmedEnd(
      of text: String, from start: String.Index, to end: String.Index
    ) -> String.Index {
      var end = end
      while end > start {
        let last = text[text.index(before: end)]
        let address = text[start..<text.index(before: end)]
        let unbalanced: Bool
        switch last {
        case ")": unbalanced = count("(", in: address) <= count(")", in: address)
        case "]": unbalanced = count("[", in: address) <= count("]", in: address)
        default: unbalanced = false
        }
        guard ".,;:!?'*".contains(last) || unbalanced else { break }
        end = text.index(before: end)
      }
      return end
    }

    private static func count(_ character: Character, in text: Substring) -> Int {
      text.reduce(0) { $0 + ($1 == character ? 1 : 0) }
    }
  #endif

  /// Coalesce emphasis/code fragments of one link, while keeping separate source links apart.
  package static func commandRuns(in runs: [InlineRun]) -> [InlineRun] {
    runs.reduce(into: [InlineRun]()) { result, run in
      guard run.commandPath != nil else { return }
      if let last = result.last, let id = run.commandLinkID, last.commandLinkID == id {
        result[result.count - 1].text += run.text
      } else {
        result.append(run)
      }
    }
  }

  package static func commandPath(_ destination: String?) -> String? {
    guard let destination, let url = URL(string: destination),
      url.scheme == nil || url.isFileURL,
      url.host == nil || url.host == "" || url.host == "localhost",
      url.query == nil, url.fragment == nil
    else { return nil }
    let path = url.path
    guard path.hasSuffix(".command"), PathInsertion.isWritablePath(path),
      !path.contains(where: \.isNewline)
    else { return nil }
    return path
  }

  /// Local Markdown targets are revealed in Finder, never launched by the URL handler.
  package static func localLink(_ destination: String?) -> URL? {
    guard var destination, !destination.isEmpty else { return nil }
    #if os(Windows)
      // `C:\…` or `C:/…` (#495): Foundation would read the drive as a URL's scheme.
      if destination.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil {
        guard PathInsertion.isWritablePath(destination),
          !destination.contains(where: \.isNewline)
        else { return nil }
        return URL(fileURLWithPath: destination)
      }
    #endif
    // A root-relative filename with a line reference looks like a URL scheme to Foundation.
    // Restrict this disambiguation to filenames with an extension and numeric line/column suffixes.
    if destination.range(
      of: #"^[^/:?#]+\.[^/:?#]+:[0-9]+(?::[0-9]+)?$"#,
      options: .regularExpression) != nil
    {
      destination = "./" + destination
    }
    guard let url = URL(string: destination),
      url.scheme == nil || url.isFileURL,
      url.host == nil || url.host == "" || url.host == "localhost",
      url.query == nil, !url.path.isEmpty,
      PathInsertion.isWritablePath(url.path), !url.path.contains(where: \.isNewline)
    else { return nil }
    return url
  }

  package static func safeLink(_ destination: String?) -> URL? {
    guard let destination, let url = URL(string: destination),
      let scheme = url.scheme?.lowercased(),
      ["http", "https", "mailto"].contains(scheme) || SessionLink.session(at: url) != nil
    else { return nil }
    return url
  }

  /// The runs as plain text, for copying and for VoiceOver.
  package static func plainText(_ runs: [InlineRun]) -> String {
    runs.map(\.text).joined()
  }

  /// A whole message as plain text, one block a line, for VoiceOver to read aloud (#227).
  package static func plainText(from text: String) -> String {
    plainText(blocks(from: text))
  }

  package static func plainText(_ blocks: [MarkdownBlock]) -> String {
    blocks.compactMap { block -> String? in
      switch block {
      case .heading(_, let runs), .paragraph(let runs):
        return plainText(runs)
      case .list(let ordered, let start, let items):
        // The numbers and the boxes say something: step 2, a task done.
        return items.enumerated().map { index, item in
          let mark: String
          switch item.checkbox {
          case .some(true): mark = "☑ "
          case .some(false): mark = "☐ "
          case .none: mark = ordered ? "\(start + index). " : ""
          }
          return mark + plainText(item.blocks)
        }
        .joined(separator: "\n")
      case .quote(let blocks):
        return plainText(blocks)
      case .code(_, let code):
        return code
      case .table(let header, let rows):
        return ([header] + rows).map { $0.map(plainText).joined(separator: ", ") }
          .joined(separator: "\n")
      case .rule:
        return nil
      }
    }
    .joined(separator: "\n")
  }
}

/// Parsed messages, kept so that scrolling back up does not parse them again.
@MainActor
public final class MarkdownCache {
  public static let shared = MarkdownCache()
  private var blocks: [String: [MarkdownBlock]] = [:]
  private var order: [String] = []
  private let capacity = 2_000

  /// Forgets every parsed message: what was said lives only as long as a view shows it.
  public func removeAll() {
    blocks.removeAll()
    order.removeAll()
  }

  package func blocks(for text: String) -> [MarkdownBlock] {
    if let cached = blocks[text] { return cached }
    let parsed = MarkdownDocument.blocks(from: text)
    blocks[text] = parsed
    order.append(text)
    if order.count > capacity {
      blocks[order.removeFirst()] = nil
    }
    return parsed
  }
}
