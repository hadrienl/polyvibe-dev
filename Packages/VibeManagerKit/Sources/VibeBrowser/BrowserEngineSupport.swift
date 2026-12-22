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

  public init(message: String) {
    self.message = message
  }

  /// The value a script gave, from its JSON; `nil` for `undefined`, `null` and what is no JSON.
  public static func value(ofJSON json: String?) throws -> Any? {
    guard let json, json != "null" else { return nil }
    let value = try JSONSerialization.jsonObject(
      with: Data(json.utf8), options: [.fragmentsAllowed])
    return value is NSNull ? nil : value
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
