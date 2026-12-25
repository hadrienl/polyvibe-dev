import Foundation

/// The environment an agent is looked for and started with, as it is now (#880).
///
/// Windows hands a program its environment once, when it starts. An installer writes the user's
/// `PATH` to the registry; an application already open, or opened by one that was — the installer
/// that offers to start it, an Explorer that missed the change — keeps the old one, and finds
/// neither the agent nor the node that runs it. The registry is what a new terminal reads.
public enum AgentSearchEnvironment {
  /// The two places Windows keeps variables in, as written there: a value may name others.
  struct Registry: Equatable, Sendable {
    var machine: [String: String] = [:]
    var user: [String: String] = [:]
  }

  /// Taken from the registry when the application was started without them: where the installers
  /// say they put commands.
  static let installerVariables = [
    "BUN_INSTALL", "CODEX_INSTALL_DIR", "FNM_DIR", "NVM_HOME", "NVM_SYMLINK", "PNPM_HOME", "SCOOP",
    "VOLTA_HOME",
  ]

  public static func refreshed(_ inherited: [String: String]) -> [String: String] {
    #if os(Windows)
      merged(inherited, with: WindowsRegistry.environment())
    #else
      inherited
    #endif
  }

  /// The inherited environment, its `PATH` followed by the folders of the registry's it misses —
  /// the machine's, then the user's, as Windows joins them.
  static func merged(_ inherited: [String: String], with registry: Registry) -> [String: String] {
    // What a `%VARIABLE%` stands for. The inherited value first: `Path` itself is never one.
    let known = registry.machine.merging(registry.user) { $1 }
    func resolve(_ text: String) -> String? {
      var resolved = text
      // A variable may name another, as `PNPM_HOME` in `%PNPM_HOME%\bin` may; never without end.
      for _ in 0..<4 where resolved.contains("%") {
        let next = expanded(resolved) {
          value(of: $0, in: inherited) ?? value(of: $0, in: known)
        }
        guard let next else { return nil }
        resolved = next
      }
      return resolved
    }

    var environment = inherited
    for name in installerVariables where value(of: name, in: inherited)?.isEmpty ?? true {
      if let written = value(of: name, in: known), let resolved = resolve(written),
        !resolved.isEmpty
      {
        environment[name] = resolved
      }
    }

    var folders: [String] = []
    var seen: Set<String> = []
    let paths = [inherited, registry.machine, registry.user]
    for path in paths.compactMap({ value(of: "PATH", in: $0) }) {
      for entry in path.split(separator: ";") {
        // Quotes are allowed around a folder there, and mean nothing.
        let folder = entry.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        guard !folder.isEmpty else { continue }
        // Left as written when it names a variable nothing defines, as Windows leaves it.
        let resolved = resolve(folder) ?? folder
        var identity = resolved.lowercased().replacingOccurrences(of: "/", with: "\\")
        while identity.hasSuffix("\\") { identity.removeLast() }
        if seen.insert(identity).inserted { folders.append(resolved) }
      }
    }
    let key =
      inherited.keys.first { $0.caseInsensitiveCompare("PATH") == .orderedSame } ?? "Path"
    if !folders.isEmpty { environment[key] = folders.joined(separator: ";") }
    return environment
  }

  /// A variable, its name read without regard to case, as Windows reads it.
  static func value(of name: String, in environment: [String: String]) -> String? {
    environment[name]
      ?? environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
  }

  /// `text` with each `%VARIABLE%` replaced; `nil` when one of them is unknown or empty.
  static func expanded(_ text: String, in environment: [String: String]) -> String? {
    expanded(text) { value(of: $0, in: environment) }
  }

  private static func expanded(_ text: String, _ lookup: (String) -> String?) -> String? {
    var expanded = ""
    var rest = Substring(text)
    while let start = rest.firstIndex(of: "%") {
      expanded += rest[..<start]
      let afterStart = rest.index(after: start)
      guard let end = rest[afterStart...].firstIndex(of: "%"),
        let value = lookup(String(rest[afterStart..<end])), !value.isEmpty
      else { return nil }
      expanded += value
      rest = rest[rest.index(after: end)...]
    }
    return expanded + rest
  }
}
