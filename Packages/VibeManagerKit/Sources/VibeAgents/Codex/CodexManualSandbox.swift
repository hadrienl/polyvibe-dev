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

  /// The strictest of what the files say, and of the sandbox a conversation resumed ran in. A
  /// project's file may be ignored by Codex, for a folder that is not trusted: it only ever makes
  /// this stricter.
  static func strictest(
    _ files: CodexConfigurationFiles, saved: CodexSavedPermissions? = nil
  ) -> CodexManualSandbox {
    if saved?.isReadOnly == true { return .readOnly }
    let known = files.user.flatMap(\.settings)
    let own = files.user.map { sandbox($0, profiles: known) }
    let others = files.project.map { sandbox($0, profiles: known) }
    if (own + others).contains(.readOnly) { return .readOnly }
    // Its profile may not be known to Codex there: named, it would refuse to start.
    if others.contains(where: { if case .profile = $0 { true } else { false } }) {
      return .readOnly
    }
    return own.compactMap { $0 }.first { $0 != .workspace } ?? .workspace
  }

  /// What one file says, `nil` when it says nothing. A value this does not know is taken for the
  /// strictest.
  private static func sandbox(
    _ file: CodexConfiguration, profiles known: [CodexConfiguration.Setting]
  ) -> CodexManualSandbox? {
    guard file.isRead else { return .readOnly }
    let modes = file.values(of: "sandbox_mode")
    let profiles = file.values(of: "default_permissions")
    guard !modes.isEmpty || !profiles.isEmpty else { return nil }
    guard modes.allSatisfy(["workspace-write", "danger-full-access"].contains) else {
      return .readOnly
    }
    guard let own = profiles.last(where: { ![":workspace", ":danger-full-access"].contains($0) })
    else { return .workspace }
    guard !own.isEmpty,
      own.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) })
    else { return .readOnly }
    return writesEverywhere(own, known, seen: []) ? .workspace : .profile(own)
  }

  /// Whether a permission profile is full access under another name: it may write from the root or
  /// from the home folder, or stands on one that may, or that is not known.
  private static func writesEverywhere(
    _ name: String, _ settings: [CodexConfiguration.Setting], seen: Set<String>
  ) -> Bool {
    let prefix = "permissions.\(name)."
    let own = settings.filter { $0.path.hasPrefix(prefix) }
    guard !own.isEmpty, !seen.contains(name) else { return true }
    for setting in own {
      let path = String(setting.path.dropFirst(prefix.count))
      if path == "extends" {
        let parent = CodexConfiguration.string(setting.value)
        if [":workspace", ":read-only"].contains(parent) { continue }
        if writesEverywhere(parent, settings, seen: seen.union([name])) { return true }
      } else if setting.value.contains("write") {
        let roots = #"(:root|/|~[/\\]*|[A-Za-z]:[/\\]*)"#
        // The whole of it, `"."` in a table of its own: not a folder in it.
        let isRoot = "^filesystem\\." + roots + #"(\.\.)?$"#
        // A table written on one line has its paths in the value.
        let holdsRoot = "[\"']" + roots + "[\"']"
        if path.range(of: isRoot, options: .regularExpression) != nil
          || setting.value.range(of: holdsRoot, options: .regularExpression) != nil
        {
          return true
        }
      }
    }
    return false
  }
}
