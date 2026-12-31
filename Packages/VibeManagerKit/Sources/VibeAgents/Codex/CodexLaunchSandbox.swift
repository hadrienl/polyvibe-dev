import Foundation
import VibeApplication
import VibeDomain

/// The sandbox a launch in Manual or in Auto holds Codex to, for every conversation of its process.
///
/// `/new` and `/clear` read `config.toml` again: a session started in the workspace went on with
/// full access once that file said so. The options of the command line win over it for as long as
/// the process runs. They never take away a limit the user wrote there, and hold what goes past
/// the workspace: that is what Codex asks about. Each form was tried on 0.153 and 0.179, at the
/// start, after `/new`, resumed and forked.
struct CodexLaunchSandbox: Equatable {
  /// The values of `-c`.
  var options: [String]
  /// The user's permission profile could not be kept: what it forbids to read can be read.
  var losesLimits = false

  /// Codex's own, without what `[sandbox_workspace_write]` adds or takes out.
  static let workspace = CodexLaunchSandbox(options: [workspaceOption])
  static let workspaceOption = #"default_permissions=":workspace""#
  /// With what that table says.
  static let configuredWorkspace = CodexLaunchSandbox(
    options: [#"sandbox_mode="workspace-write""#])
  static let readOnly = CodexLaunchSandbox(options: [#"sandbox_mode="read-only""#])
  private static let unknown = CodexLaunchSandbox(options: readOnly.options, losesLimits: true)

  /// `plan`, as `CodexArgumentBuilder` shaped it, held to this sandbox.
  func applied(to plan: AgentLaunchPlan) -> AgentLaunchPlan {
    guard self != .workspace,
      let index = plan.arguments.prefix(while: { $0 != "--" }).firstIndex(of: Self.workspaceOption),
      index > plan.arguments.startIndex
    else { return plan }
    var arguments = plan.arguments
    arguments.replaceSubrange((index - 1)...index, with: options.flatMap { ["-c", $0] })
    return plan.replacing(arguments: arguments, losesUserLimits: losesLimits)
  }

  /// - Parameter saved: what a conversation resumed ran in: left read-only, it stays so in Manual.
  init(
    for mode: AgentApprovalMode, _ files: CodexConfigurationFiles,
    saved: CodexSavedPermissions? = nil
  ) {
    let all = files.user + files.project
    guard all.allSatisfy(\.isRead) else {
      self = .unknown
      return
    }
    let builtIn = [":workspace", ":danger-full-access", ":read-only"]
    // The strongest file that says a sandbox is the one Codex follows.
    let name = files.user.first {
      !($0.values(of: "default_permissions") + $0.values(of: "sandbox_mode")).isEmpty
    }?.values(of: "default_permissions").last.flatMap { builtIn.contains($0) ? nil : $0 }
    // A project's own profile is unknown to Codex when its folder is not trusted: named, Codex
    // would refuse to start.
    let isForeign = files.project.flatMap { $0.values(of: "default_permissions") }
      .contains { !builtIn.contains($0) && $0 != name }
    // Auto is the workspace, whatever sandbox is set beside it.
    let isReadOnly =
      isForeign
      || mode == .manual
        && (saved?.isReadOnly == true
          || all.contains { file in
            file.values(of: "default_permissions").contains(":read-only")
              || !file.values(of: "sandbox_mode").allSatisfy(
                ["workspace-write", "danger-full-access"].contains)
          })
    if let name {
      guard let held = CodexHeldProfile(name: name, files: files, isReadOnly: isReadOnly) else {
        self = .unknown
        return
      }
      self.init(options: held.options)
    } else if isReadOnly {
      self.init(options: Self.readOnly.options, losesLimits: isForeign)
    } else {
      let narrows = all.contains {
        $0.changesWorkspace("exclude_slash_tmp", "exclude_tmpdir_env_var")
      }
      let widens = all.contains { $0.changesWorkspace("writable_roots", "network_access") }
      // Codex takes that table whole, or not at all.
      if !narrows {
        self = .workspace
      } else {
        self = mode == .manual && widens ? .readOnly : .configuredWorkspace
      }
    }
  }

  init(options: [String], losesLimits: Bool = false) {
    self.options = options
    self.losesLimits = losesLimits
  }
}

extension CodexConfiguration {
  /// Whether `[sandbox_workspace_write]` says one of these other than as Codex has it by itself.
  fileprivate func changesWorkspace(_ names: String...) -> Bool {
    settings.contains { setting in
      guard setting.keys.first == "sandbox_workspace_write" else { return false }
      guard setting.keys.count == 2 else { return true }
      let value = setting.value.filter { !$0.isWhitespace }
      return names.contains(setting.keys[1]) && !["false", "[]"].contains(value)
    }
  }
}

/// The user's own permission profile, under its name, what goes past the workspace taken back for
/// the session.
///
/// Its name is kept, and nothing made up: Codex 0.179 refuses to resume a conversation whose
/// profile it does not find, and one resumed outside Polyvibe has no option of ours.
struct CodexHeldProfile {
  private(set) var options: [String]

  /// `nil` for a profile with anything not understood: what it allows is not known.
  init?(name: String, files: CodexConfigurationFiles, isReadOnly: Bool) {
    // The files come the strongest first.
    let user = files.user.reversed().flatMap(\.settings).filter { $0.keys.first == "permissions" }
    let project = files.project.reversed().flatMap(\.settings)
      .filter { $0.keys.first == "permissions" }
    guard name.unicodeScalars.allSatisfy(Self.bareKey.contains), !name.isEmpty,
      let ancestry = Self.ancestry(of: name, in: user)
    else { return nil }

    var said = Entries()
    if ancestry.isWorkspace {
      said.set(["filesystem", ":workspace_roots", "."], "write")
      said.set(["filesystem", ":tmpdir"], "write")
      said.set(["filesystem", ":slash_tmp"], "write")
    }
    var hasNetwork = false
    for ancestor in ancestry.names.reversed() {
      for setting in user where setting.keys.dropFirst().first == ancestor {
        let keys = Array(setting.keys.dropFirst(2))
        switch keys.first {
        case "description", "extends", "credentials": continue
        case "network": hasNetwork = true
        default:
          guard let access = Self.access(keys, setting.value) else { return nil }
          if let access { said.set(keys, access) }
        }
      }
    }
    var held = Entries()
    for (keys, access) in said.values {
      if access == "true" {
        held.set(keys, "false")
        // What is forbidden in every folder of the workspace stays so in the one taken out.
        for (path, access) in said.values where access == "deny" && path[0] == "filesystem" {
          // The former name of the same folders is not followed here.
          if path[1] == ":project_roots" { return nil }
          // One in the home folder is forbidden by itself, wherever the workspace is.
          guard path[1] == ":workspace_roots", path.count < 3 || !Self.isInHome(path[2]) else {
            continue
          }
          guard Self.holdsLimits(keys[1]) else { return nil }
          let here: [String] = ["filesystem", keys[1]] + Array(path.dropFirst(2))
          guard said.values[here] == nil || said.values[here] == "deny", !said.meets(here) else {
            return nil
          }
          held.set(here, "deny")
        }
      }
      if access == "write", isReadOnly || !Self.isInWorkspace(keys) { held.set(keys, "read") }
    }
    // A project may say more of the same profile. Codex heeds it in a trusted folder: the user's
    // word is said again, and a path only the project opens is closed. Closing one of Codex's own
    // names would leave the agent nothing to run.
    for setting in project where ancestry.names.contains(setting.keys.dropFirst().first ?? "") {
      let keys = Array(setting.keys.dropFirst(2))
      if keys.first == "description" { continue }
      if keys.first == "network" {
        hasNetwork = true
        continue
      }
      guard keys.first == "filesystem" || keys.first == "workspace_roots",
        case .some(.some(let access)) = Self.access(keys, setting.value)
      else { return nil }
      guard !held.meets(keys) else { return nil }
      if access == "deny" {
        // What a project forbids holds over what the user reads. Said of every folder of the
        // workspace, it is not carried to one taken out of it.
        let isEverywhere = [":workspace_roots", ":project_roots"].contains(keys[1])
        guard !said.meets(keys), !isEverywhere || !said.values.values.contains("true")
        else { return nil }
        held.set(keys, "deny")
        continue
      }
      if held.values[keys] != nil { continue }
      if let own = said.values[keys] {
        held.set(keys, own)
      } else if said.meets(keys) {
        return nil
      } else if access == "true" {
        held.set(keys, "false")
      } else if access == "read" || access == "write" {
        guard !keys[1].hasPrefix(":") else { return nil }
        held.set(keys, "deny")
      }
    }
    if hasNetwork { held.set(["network", "enabled"], "false") }
    options = [#"default_permissions="\#(name)""#]
    guard !held.values.isEmpty else { return }
    guard let table = Self.table(held.values) else { return nil }
    options.insert("permissions.\(name)=\(table)", at: 0)
  }

  private static let bareKey = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")

  /// The rights of a profile by their keys. A table replaces a word at the same place, and the
  /// other way round, as Codex merges them.
  private struct Entries {
    private(set) var values: [[String]: String] = [:]

    mutating func set(_ keys: [String], _ access: String) {
      values = values.filter { !$0.key.starts(with: keys) && !keys.starts(with: $0.key) }
      values[keys] = access
    }

    /// Whether a right is said above or below these keys.
    func meets(_ keys: [String]) -> Bool {
      values.keys.contains { $0 != keys && ($0.starts(with: keys) || keys.starts(with: $0)) }
    }
  }

  /// The profile and those it stands on, and whether the last is Codex's workspace.
  private static func ancestry(
    of name: String, in settings: [CodexConfiguration.Setting]
  ) -> (names: [String], isWorkspace: Bool)? {
    var names: [String] = []
    var next = name
    while true {
      if next == ":workspace" || next == ":read-only" { return (names, next == ":workspace") }
      let own = settings.filter { $0.keys.dropFirst().first == next }
      guard !own.isEmpty, !names.contains(next) else { return nil }
      names.append(next)
      guard let parent = own.last(where: { $0.keys.dropFirst(2) == ["extends"] }) else {
        return (names, false)
      }
      next = CodexConfiguration.string(parent.value)
    }
  }

  /// `read`, `write`, `deny`, `true` or `false`; `.some(nil)` for a setting that gives no right,
  /// `nil` for one not understood.
  private static func access(_ keys: [String], _ value: String) -> String?? {
    switch (keys.first, keys.count) {
    case ("filesystem", 2) where keys[1] == "glob_scan_max_depth":
      return .some(nil)
    case ("filesystem", 2...3):
      switch CodexConfiguration.string(value) {
      case "read": return "read"
      case "write": return "write"
      case "deny", "none": return "deny"
      default: return nil
      }
    case ("workspace_roots", 2):
      let value = value.trimmingCharacters(in: .whitespaces)
      guard ["true", "false"].contains(value) else { return nil }
      return value
    default:
      return nil
    }
  }

  #if os(Windows)
    static let isOnWindows = true
  #else
    static let isOnWindows = false
  #endif

  /// `~\` is the home folder under Windows only: elsewhere it begins an ordinary name.
  static func isInHome(_ path: String, onWindows: Bool = isOnWindows) -> Bool {
    path == "~" || path.hasPrefix("~/") || onWindows && path.hasPrefix("~\\")
  }

  /// Whether Codex takes this folder as the base of what is forbidden in it: absolute on this
  /// system or in the home folder, as 0.153 reads them already, and with nothing it would read as
  /// a pattern. It refuses to start on another, or forbids something else.
  static func holdsLimits(_ folder: String, onWindows: Bool = isOnWindows) -> Bool {
    guard !folder.contains(where: { "[]*?{}".contains($0) }) else { return false }
    if folder == "~" || folder.hasPrefix("~/") { return onWindows || !folder.contains("\\") }
    guard onWindows else { return folder.hasPrefix("/") && !folder.contains("\\") }
    let drive = folder.prefix(3)
    return folder.hasPrefix("\\\\")
      || drive.first.map { $0.isASCII && $0.isLetter } == true
        && [":/", ":\\"].contains(String(drive.dropFirst()))
  }

  /// Whether a right to write stays in the workspace, without what Codex protects there, and the
  /// temporary folders.
  private static func isInWorkspace(_ keys: [String]) -> Bool {
    let inside = keys.count == 3 ? keys[2] : "."
    switch keys[1] {
    case ":tmpdir", ":slash_tmp": return inside == "."
    case ":workspace_roots":
      let first = inside.split(separator: "/").first { $0 != "." }?.lowercased()
      return !inside.contains("..") && !inside.contains(where: { "~:\\".contains($0) })
        && !inside.hasPrefix("/") && ![".git", ".codex", ".agents", ".aws"].contains(first ?? "")
    default: return false
    }
  }

  /// The rights as a table on one line; `nil` for a path that a command line could not carry whole
  /// on every system.
  private static func table(_ values: [[String]: String]) -> String? {
    var members: [String] = []
    for key in Set(values.keys.compactMap(\.first)).sorted() {
      guard !key.contains(where: { "'\"&|<>^%".contains($0) || $0.isNewline }),
        !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      else { return nil }
      let value: String
      if let access = values[[key]] {
        value = ["true", "false"].contains(access) ? access : #""\#(access)""#
      } else {
        let below = values.filter { $0.key.first == key }
        guard
          let inner = table(
            Dictionary(uniqueKeysWithValues: below.map { (Array($0.key.dropFirst()), $0.value) }))
        else { return nil }
        value = inner
      }
      members.append("'\(key)'=\(value)")
    }
    return "{" + members.joined(separator: ",") + "}"
  }
}
