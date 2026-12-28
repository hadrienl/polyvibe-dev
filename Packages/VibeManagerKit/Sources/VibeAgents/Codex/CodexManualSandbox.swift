import Foundation
import VibeApplication

/// The sandbox a launch in Manual holds Codex to, for every conversation of its process.
///
/// `/new` and `/clear` read `config.toml` again: a session started in the workspace went on with
/// full access once that file said so. The options of the command line win over it for as long as
/// the process runs. So Manual names the user's own sandbox, never wider than the workspace: what
/// goes past it is what Codex asks about.
enum CodexManualSandbox: Equatable {
  case workspace
  case readOnly
  /// A permission profile the user wrote, under its name.
  case profile(String)

  static let workspaceOption = #"sandbox_mode="workspace-write""#

  /// The value of `-c`.
  var option: String {
    switch self {
    case .workspace: Self.workspaceOption
    case .readOnly: #"sandbox_mode="read-only""#
    case .profile(let name): #"default_permissions="\#(name)""#
    }
  }

  /// `plan`, a launch in Manual as `CodexArgumentBuilder` shaped it, held to this sandbox.
  func applied(to plan: AgentLaunchPlan) -> AgentLaunchPlan {
    guard self != .workspace,
      let index = plan.arguments.prefix(while: { $0 != "--" }).firstIndex(of: Self.workspaceOption)
    else { return plan }
    var arguments = plan.arguments
    arguments[index] = option
    return plan.replacing(arguments: arguments)
  }

  /// `config.toml` observed in the wild is a few kilobytes.
  private static let maximumByteCount = 1024 * 1024

  /// Read where Codex reads it: the user's file, the system's, and those of the project.
  static func configured(home: URL, workingDirectoryPath: String) -> CodexManualSandbox {
    var user = [home.appendingPathComponent("config.toml")]
    #if !os(Windows)
      user.append(URL(fileURLWithPath: "/etc/codex/config.toml"))
    #endif
    // Working in one's home folder, the user's file is not a project's.
    let own = user[0].standardizedFileURL.path
    let project = projectFiles(of: workingDirectoryPath).filter {
      $0.standardizedFileURL.path != own
    }
    return strictest(user: user.compactMap(text), project: project.compactMap(text))
  }

  /// The strictest of what the files say. A project's may be ignored by Codex, for a folder that
  /// is not trusted: it only ever makes this stricter.
  static func strictest(user: [String], project: [String] = []) -> CodexManualSandbox {
    let own = user.map(sandbox(toml:))
    let others = project.map(sandbox(toml:))
    if (own + others).contains(.readOnly) { return .readOnly }
    // Its profile may not be known to Codex there: named, it would refuse to start.
    if others.contains(where: { if case .profile = $0 { true } else { false } }) {
      return .readOnly
    }
    return own.compactMap { $0 }.first { $0 != .workspace } ?? .workspace
  }

  /// From the folder the agent works in up to the repository's.
  private static func projectFiles(of path: String) -> [URL] {
    var folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    var files: [URL] = []
    for _ in 0..<64 {
      files.append(folder.appendingPathComponent(".codex/config.toml"))
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
        return files
      }
      let parent = folder.deletingLastPathComponent().standardizedFileURL
      if parent.path == folder.path || parent.path.count >= folder.path.count { break }
      folder = parent
    }
    // Outside a repository, Codex reads the folder's own only.
    return Array(files.prefix(1))
  }

  /// `nil` for a file that is not there. One that cannot be read says the strictest.
  private static func text(of url: URL) -> String? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let unread = #"sandbox_mode="read-only""#
    guard
      let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
      size.intValue <= maximumByteCount, let text = try? String(contentsOf: url, encoding: .utf8)
    else { return unread }
    return text
  }

  /// What one file says, `nil` when it says nothing: its first keys, or those of the profile it
  /// selects. A value this does not know is taken for the strictest.
  static func sandbox(toml: String) -> CodexManualSandbox? {
    var selected: String?
    var values: [String: [String: String]] = [:]
    var table = ""
    var openString: String?
    for line in toml.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      // The lines of a long text are not settings.
      if let mark = openString {
        if trimmed.contains(mark) { openString = nil }
        continue
      }
      if trimmed.hasPrefix("#") { continue }
      if let mark = ["\"\"\"", "'''"].first(where: {
        trimmed.components(separatedBy: $0).count.isMultiple(of: 2)
      }) {
        openString = mark
        continue
      }
      if trimmed.hasPrefix("[") {
        table = trimmed.prefix { $0 != "]" }.dropFirst()
          .filter { !"\"' ".contains($0) }
        continue
      }
      guard let equals = trimmed.firstIndex(of: "=") else { continue }
      let key = trimmed[..<equals].filter { !"\"' ".contains($0) }
      let value = string(String(trimmed[trimmed.index(after: equals)...]))
      if table.isEmpty, key == "profile" { selected = value }
      if key == "sandbox_mode" || key == "default_permissions" {
        values[table, default: [:]][key] = value
      }
    }
    let read = [values[""], selected.flatMap { values["profiles." + $0] }].compactMap { $0 }
    let modes = read.compactMap { $0["sandbox_mode"] }
    let profiles = read.compactMap { $0["default_permissions"] }
    guard !modes.isEmpty || !profiles.isEmpty else { return nil }
    let wide = ["workspace-write", "danger-full-access"]
    let widePermissions = [":workspace", ":danger-full-access"]
    guard modes.allSatisfy(wide.contains) else { return .readOnly }
    guard let own = profiles.last(where: { !widePermissions.contains($0) }) else {
      return .workspace
    }
    let isName =
      !own.isEmpty
      && own.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }
    return isName ? .profile(own) : .readOnly
  }

  /// A plain string; empty, which no setting is, for anything fancier.
  private static func string(_ text: String) -> String {
    let value = text.trimmingCharacters(in: .whitespaces)
    guard let quote = value.first, quote == "\"" || quote == "'" else { return "" }
    let body = value.dropFirst()
    guard let end = body.firstIndex(of: quote) else { return "" }
    let rest = body[body.index(after: end)...].trimmingCharacters(in: .whitespaces)
    return rest.isEmpty || rest.hasPrefix("#") ? String(body[..<end]) : ""
  }
}
