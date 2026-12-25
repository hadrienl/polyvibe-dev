import Foundation

/// The paths a message writes as they are — `/tmp/demo.mp4`, `Sources/App.swift:12` — rather than
/// as Markdown links. They become local links, which are only revealed in Finder (ADR 0025).
///
/// Only their form is read, never the disk: a message is parsed on the main thread, and a path may
/// lead to a network volume or a protected folder.
package enum WrittenPaths {
  /// The folders a path from the root starts in: `/help` is a command, `/api/users` a route.
  private static let root =
    "(?:~|/(?:Users|Applications|Library|System|Volumes|private|tmp|var|etc|opt|usr|bin|sbin))/"

  /// A path inside a text, up to a space or a character that closes it or makes it a pattern.
  private static let embedded = expression(
    #"(?<![\p{L}\p{N}_/.:~$}%*-])"# + root + #"[^\s"'`“”«»<>|*?{};,\\…]+"#)

  /// What makes the path before it a part of something else: `/tmp/build-*`, `/tmp/<id>/a.txt`.
  private static let pattern = expression(#"^(?:[*{<\\]|\?\S)"#)

  /// A variable, whose value is not known. `$postId.tsx` is a file name.
  private static let variable = expression(#"\$[A-Z{(]"#)

  /// A command and its arguments, or a path and what is said of it: `/usr/bin/env python3`,
  /// `/tmp/run.sh --all`, `/tmp/a.swift:12: error`. `/tmp/Invoice - May.pdf` is a path.
  private static let sentence = expression(
    #"^\S*/s?bin/\S+\s|\s(?:/|~/|--?[\p{L}\p{N}])|:\s"#)

  /// A whole text that is a path from the root. It may hold spaces.
  private static let absolute = expression(
    "^" + root + #"[^"`<>|*?{};&\\…\p{Cc}]+$"#)

  /// A whole text that is a relative path: a folder at least, then a file with an extension. No dot
  /// inside the first folder's name: `github.com/o/r.git` is an address.
  private static let relative = expression(
    #"^(?:\.{1,2}|\.?[\p{L}\p{N}_@+-]+)(?:/[^/\s"'`<>|*?{};,\\…:]+)*"#
      + #"/[^/\s"'`<>|*?{};,\\…:]+\.[A-Za-z][A-Za-z0-9]{0,11}(?::\d+(?:[:-]\d+)?)?$"#)

  /// `run` cut around the paths it holds, each a link.
  ///
  /// `isCut`: an emphasis follows with no space, which Markdown may have made of the path's own
  /// characters — `/pkg/__init__.py` —: a path that reaches the end is then not whole.
  static func linking(_ run: InlineRun, isCut: Bool = false) -> [InlineRun] {
    guard run.link == nil, run.commandPath == nil, run.text.contains("/") else { return [run] }
    if run.isCode, let url = link(toWhole: run.text) {
      var whole = run
      whole.link = url
      return [whole]
    }
    let text = run.text
    var result: [InlineRun] = []
    var cursor = text.startIndex
    func append(_ range: Range<String.Index>, link: URL?) {
      guard !range.isEmpty else { return }
      var part = run
      part.text = String(text[range])
      part.link = link
      result.append(part)
    }
    for match in embedded.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let found = Range(match.range, in: text),
        !(isCut && found.upperBound == text.endIndex),
        !matches(pattern, String(text[found.upperBound...].prefix(2)))
      else { continue }
      let written = withoutClosingPunctuation(text[found])
      guard let url = url(of: run.isCode ? String(written) : asTyped(written)) else { continue }
      append(cursor..<written.startIndex, link: nil)
      append(written.startIndex..<written.endIndex, link: url)
      cursor = written.endIndex
    }
    append(cursor..<text.endIndex, link: nil)
    return result
  }

  /// The lines of a code block that are a path from the root and nothing else.
  package static func lines(of code: String) -> [(range: NSRange, link: URL)] {
    guard code.contains("/") else { return [] }
    var result: [(range: NSRange, link: URL)] = []
    code.enumerateSubstrings(in: code.startIndex..., options: .byLines) { line, range, _, _ in
      guard let line, line.hasPrefix("/") || line.hasPrefix("~/"), let url = link(toWhole: line),
        // A line of output, more likely than a folder's name.
        !line.contains(where: \.isWhitespace) || !(line as NSString).pathExtension.isEmpty
      else { return }
      result.append((NSRange(range, in: code), url))
    }
    return result
  }

  private static func link(toWhole text: String) -> URL? {
    if matches(absolute, text) {
      return matches(sentence, text) ? nil : url(of: text)
    }
    return matches(relative, text) ? url(of: text) : nil
  }

  /// The parser's typography undone: it made a dash of `--` and a curly apostrophe of `'`.
  private static func asTyped(_ path: Substring) -> String {
    path.replacingOccurrences(of: "—", with: "---")
      .replacingOccurrences(of: "–", with: "--")
      .replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: "‘", with: "'")
  }

  private static func url(of path: String) -> URL? {
    guard !matches(variable, path) else { return nil }
    #if os(Windows)
      // The Mac's folders are none of Windows': `/tmp/a.txt` would be looked for in the session's.
      guard !path.hasPrefix("/") else { return nil }
    #endif
    return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
      .flatMap(MarkdownDocument.localLink)
  }

  /// The sentence's own punctuation is not the path's; a bracket opened in the path is.
  private static func withoutClosingPunctuation(_ path: Substring) -> Substring {
    var path = path
    while let last = path.last {
      switch last {
      case ".", ":", "!", "’": break
      case ")" where path.count(of: ")") > path.count(of: "("): break
      case "]" where path.count(of: "]") > path.count(of: "["): break
      default: return path
      }
      path.removeLast()
    }
    return path
  }

  private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
    expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  private static func expression(_ pattern: String) -> NSRegularExpression {
    do {
      return try NSRegularExpression(pattern: pattern)
    } catch {
      preconditionFailure("The path pattern could not be made: \(error)")
    }
  }
}

extension Substring {
  fileprivate func count(of character: Character) -> Int {
    reduce(0) { $1 == character ? $0 + 1 : $0 }
  }
}
