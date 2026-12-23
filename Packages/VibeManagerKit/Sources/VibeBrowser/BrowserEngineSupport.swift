import Foundation
import VibeApplication
import VibeDomain

// What the engines of Windows and Linux share (#506): where the pages of each project keep their
// cookies, and how what their scripts give is read. Plain Foundation, so that it is tested without
// an engine.

/// Where the pages of each project keep their cookies, their storage and their caches.
///
/// A folder a project under the application's data, owner only as the rest of it: an isolated copy
/// of the application has its own.
public struct BrowserProfileFolders: Sendable {
  public let root: URL

  public init(root: URL) {
    self.root = root
  }

  public func data(of project: BrowserProject) -> URL {
    folder(of: project).appendingPathComponent("Data", isDirectory: true)
  }

  public func cache(of project: BrowserProject) -> URL {
    folder(of: project).appendingPathComponent("Cache", isDirectory: true)
  }

  private func folder(of project: BrowserProject) -> URL {
    root.appendingPathComponent(project.identifier, isDirectory: true)
  }

  /// Makes a folder that only its owner reads: cookies are as good as passwords.
  public static func make(_ folder: URL) {
    try? FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }

  /// Removes what every other project keeps.
  public func remove(keeping projects: Set<BrowserProject>) {
    let kept = Set(projects.map(\.identifier))
    let folders =
      (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))
      ?? []
    for folder in folders where !kept.contains(folder.lastPathComponent) {
      try? FileManager.default.removeItem(at: folder)
    }
  }
}

/// A script a page could not run, in the engine's words.
public struct BrowserScriptFailure: Error, Equatable, Sendable {
  public let message: String
  /// It does not parse as the kind of script it was run as: nothing of it ran.
  public let isSyntaxError: Bool

  public init(message: String) {
    self.message = message
    isSyntaxError = message.hasPrefix("SyntaxError")
  }

  /// What a script threw, as Chromium's DevTools protocol says it in `exceptionDetails`: the
  /// error's own words, without the stack it writes after them.
  public init(devTools details: [String: Any]) {
    let exception = details["exception"] as? [String: Any]
    let text =
      exception?["description"] as? String ?? exception?["value"] as? String
      ?? details["text"] as? String ?? "The script failed."
    let stack = text.range(of: "\n    at ")
    message = stack.map { String(text[..<$0.lowerBound]) } ?? text
    // A script that ran may throw a `SyntaxError` too, `JSON.parse`'s: it has a stack, or comes from
    // a promise. Taken for one that does not parse, it would run twice.
    let isPromise = (details["text"] as? String)?.contains("in promise") ?? false
    isSyntaxError = message.hasPrefix("SyntaxError") && stack == nil && !isPromise
  }

  /// What a script threw, as WebKitGTK says it: after the address, the line and the column where
  /// it happened, when it knows them.
  public init(webKitGTK text: String) {
    let place = text.range(of: #"^\S*:\d+(:\d+)?: "#, options: .regularExpression)
    message = place.map { String(text[$0.upperBound...]) } ?? text
    // `JSON.parse`'s comes from a script that ran.
    isSyntaxError =
      message.hasPrefix("SyntaxError") && !message.hasPrefix("SyntaxError: JSON Parse error")
  }

  /// The value a script gave, from its JSON; `nil` for `undefined`, `null` and what is no JSON.
  public static func value(ofJSON json: String?) throws -> Any? {
    guard let json, json != "null" else { return nil }
    let value = try JSONSerialization.jsonObject(
      with: Data(json.utf8), options: [.fragmentsAllowed])
    return value is NSNull ? nil : value
  }
}

extension URL {
  /// A file of another computer, as Windows reaches it: `file://server/share`, or a path that starts
  /// with two slashes. Opening it signs in there as the user (#507).
  var isFileElsewhere: Bool {
    guard scheme?.lowercased() == "file" else { return false }
    return !["", "localhost"].contains(host?.lowercased() ?? "")
      || path.replacingOccurrences(of: "\\", with: "/").hasPrefix("//")
  }
}

/// What a picture of a page is limited to (#507).
public enum BrowserPicture {
  /// Pixels on its longer side, as `page_screenshot` says it.
  public static let maximumSide = 1_568

  /// The width and the height a PNG gives in its first chunk.
  public static func size(ofPNG data: Data) -> (width: Int, height: Int)? {
    let head = [UInt8](data.prefix(24))
    guard head.count == 24, head.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
    let number = { (start: Int) in head[start..<start + 4].reduce(0) { $0 << 8 | Int($1) } }
    return (number(16), number(20))
  }
}

extension BrowserProject {
  /// The site of an address, as the questions asked to the user name it.
  public static func site(of url: URL) -> String {
    BrowserOrigin(url: url)?.description ?? url.absoluteString
  }
}

extension BrowserConsoleEntry {
  /// A line as `PageScripts.console` posts it: `{"level":…,"text":…}`. `nil` for anything else,
  /// which the page may post too.
  public init?(json: String) {
    guard
      let body = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
      let text = body["text"] as? String
    else { return nil }
    self.init(
      level: (body["level"] as? String).flatMap(Level.init) ?? .log,
      text: String(text.prefix(2_000)))
  }
}
