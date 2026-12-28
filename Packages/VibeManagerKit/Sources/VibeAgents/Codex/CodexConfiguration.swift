import Foundation

/// The settings of a `config.toml` a launch looks at (#915), read without the rest of TOML: the
/// lines `key = value`, under their table. What is not understood is never taken for permissive.
struct CodexConfiguration: Equatable {
  struct Setting: Equatable {
    /// The table and the key, joined by dots, without quotes.
    let path: String
    /// As written: a table or a list on several lines is whole.
    let value: String
  }

  var settings: [Setting] = []
  /// `false` for a file that is there and could not be read.
  var isRead = true

  init(toml: String) {
    var table = ""
    var openString: String?
    var open: (path: String, value: String)?
    let text = toml.hasPrefix("\u{FEFF}") ? String(toml.dropFirst()) : toml
    for line in text.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      // The lines of a long text are not settings.
      if let mark = openString {
        if trimmed.contains(mark) { openString = nil }
        continue
      }
      if trimmed.hasPrefix("#") { continue }
      if let begun = open {
        let value = begun.value + " " + Self.uncommented(trimmed)
        open = Self.isOpen(value) ? (begun.path, value) : nil
        if open == nil { settings.append(Setting(path: begun.path, value: value)) }
        continue
      }
      if trimmed.hasPrefix("[") {
        table = Self.plain(trimmed.prefix { $0 != "]" }.drop { $0 == "[" })
        continue
      }
      guard let equals = trimmed.firstIndex(of: "=") else { continue }
      let key = Self.plain(trimmed[..<equals])
      let path = table.isEmpty ? key : table + "." + key
      let written = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
      if let mark = ["\"\"\"", "'''"].first(where: { written.hasPrefix($0) }),
        !written.dropFirst(mark.count).contains(mark)
      {
        openString = mark
        // Said, but not read: a value nothing knows.
        settings.append(Setting(path: path, value: ""))
        continue
      }
      let value = Self.uncommented(written)
      if Self.isOpen(value) {
        open = (path, value)
      } else {
        settings.append(Setting(path: path, value: value))
      }
    }
    // Never closed: whatever came after it was not read.
    isRead = open == nil && openString == nil
  }

  private init(isRead: Bool) { self.isRead = isRead }
  static let unread = CodexConfiguration(isRead: false)

  /// What the file says of `key`, first on its own, then in the profile it selects; empty for a
  /// value that is not a plain string.
  func values(of key: String) -> [String] {
    let selected = settings.last { $0.path == "profile" }.map { Self.string($0.value) }
    let paths = [key] + (selected.map { ["profiles.\($0).\(key)"] } ?? [])
    return paths.compactMap { path in
      settings.last { $0.path == path }.map { Self.string($0.value) }
    }
  }

  private static func plain(_ text: Substring) -> String {
    String(text.filter { !"\"' \t".contains($0) })
  }

  /// Each character of a line outside its strings, and where it is.
  private static func unquoted(_ value: String) -> [(index: String.Index, character: Character)] {
    var found: [(index: String.Index, character: Character)] = []
    var quote: Character?
    var isEscaped = false
    for index in value.indices {
      let character = value[index]
      if let mark = quote {
        if isEscaped {
          isEscaped = false
        } else if character == "\\", mark == "\"" {
          isEscaped = true
        } else if character == mark {
          quote = nil
        }
      } else if character == "\"" || character == "'" {
        quote = character
      } else {
        found.append((index, character))
      }
    }
    return found
  }

  private static func uncommented(_ value: String) -> String {
    guard let mark = unquoted(value).first(where: { $0.character == "#" }) else { return value }
    return String(value[..<mark.index])
  }

  /// Whether a list or a table goes on past the end of the value.
  private static func isOpen(_ value: String) -> Bool {
    var depth = 0
    for (_, character) in unquoted(value) {
      if "[{".contains(character) { depth += 1 }
      if "]}".contains(character) { depth -= 1 }
    }
    return depth > 0
  }

  /// A plain string; empty, which no setting is, for anything fancier.
  private static func string(_ text: String) -> String {
    let value = text.trimmingCharacters(in: .whitespaces)
    guard let quote = value.first, quote == "\"" || quote == "'" else { return "" }
    let body = value.dropFirst()
    guard let end = body.firstIndex(of: quote) else { return "" }
    let rest = body[body.index(after: end)...].trimmingCharacters(in: .whitespaces)
    return rest.isEmpty ? String(body[..<end]) : ""
  }
}

/// The files Codex reads its settings from: the user's and the system's, then the project's.
struct CodexConfigurationFiles {
  var user: [CodexConfiguration]
  var project: [CodexConfiguration] = []

  /// `config.toml` observed in the wild is a few kilobytes.
  private static let maximumByteCount = 1024 * 1024

  init(user: [CodexConfiguration], project: [CodexConfiguration] = []) {
    self.user = user
    self.project = project
  }

  init(home: URL, workingDirectoryPath: String, environment: [String: String]) {
    let own = home.appendingPathComponent("config.toml")
    #if os(Windows)
      let shared = environment.first { $0.key.lowercased() == "programdata" }?.value
      let system = URL(fileURLWithPath: shared ?? "C:\\ProgramData", isDirectory: true)
        .appendingPathComponent("OpenAI/Codex/config.toml")
    #else
      let system = URL(fileURLWithPath: "/etc/codex/config.toml")
    #endif
    user = [own, system].compactMap(Self.read)
    // Working in one's home folder, the user's file is not a project's.
    project = Self.projectFiles(of: workingDirectoryPath)
      .filter { $0.standardizedFileURL.path != own.standardizedFileURL.path }
      .compactMap(Self.read)
  }

  /// Whether the user's own setting has Codex review its requests itself.
  var reviewsItself: Bool {
    let said = user.compactMap { $0.values(of: "approvals_reviewer").last }.first
    return said.map { ["auto_review", "guardian_subagent"].contains($0) } ?? false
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
      if parent.path.count >= folder.path.count { break }
      folder = parent
    }
    // Outside a repository, Codex reads the folder's own only.
    return Array(files.prefix(1))
  }

  /// `nil` for a file that is not there.
  private static func read(_ url: URL) -> CodexConfiguration? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    guard
      let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
      size.intValue <= maximumByteCount, let text = try? String(contentsOf: url, encoding: .utf8)
    else { return .unread }
    return CodexConfiguration(toml: text)
  }
}

/// What the last turn of a conversation ran with: Codex gives it back to one resumed without
/// saying otherwise.
struct CodexSavedPermissions: Equatable {
  var isReadOnly = false
  var reviewsItself = false
}

extension CodexEffortReader {
  /// `nil` when the conversation, or its last turn, is not found.
  func savedPermissions(of identifier: String) -> CodexSavedPermissions? {
    guard let created = Self.creationDate(of: identifier) else { return nil }
    for rollout in rollouts(of: identifier, since: created).reversed() {
      if let saved = Self.lastTurn(of: rollout, Self.savedPermissions(in:)) { return saved }
    }
    return nil
  }

  /// Codex names a conversation by a UUID of version 7, which opens with its instant: only the
  /// days since are looked at.
  static func creationDate(of identifier: String) -> Date? {
    let digits = identifier.filter { $0 != "-" }
    guard digits.count == 32, digits.dropFirst(12).first == "7",
      let milliseconds = UInt64(digits.prefix(12), radix: 16)
    else { return nil }
    return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  static func savedPermissions(in data: Data) -> CodexSavedPermissions? {
    for line in turnContextLines(in: data) {
      guard let turn = try? JSONDecoder().decode(PermissionsLine.self, from: line),
        turn.type == "turn_context", let payload = turn.payload
      else { continue }
      return CodexSavedPermissions(
        isReadOnly: payload.sandbox?.type == "read-only",
        reviewsItself: payload.reviewer.map { $0 != "user" } ?? false)
    }
    return nil
  }

  private struct PermissionsLine: Decodable {
    let type: String?
    let payload: Payload?

    struct Payload: Decodable {
      let reviewer: String?
      let sandbox: Policy?

      enum CodingKeys: String, CodingKey {
        case reviewer = "approvals_reviewer"
        case sandbox = "sandbox_policy"
      }
    }

    struct Policy: Decodable {
      let type: String?
    }
  }
}
