import Foundation
import VibeApplication
import VibeDomain

/// The sandbox a launch in Manual holds Codex to, for every conversation of its process.
///
/// `/new` and `/clear` read `config.toml` again: a session started in the workspace went on with
/// full access once that file said so. The options of the command line win over it for as long as
/// the process runs. So Manual names the user's own sandbox, never wider than the workspace: what
/// goes past it is what Codex asks about.
enum CodexManualSandbox: Equatable {
  case workspace
  case readOnly
  /// A permission profile the user wrote, under its name, that writes no further.
  case profile(String)

  static let workspaceOption = optionForWorkspace(isWindows: HostPlatform.isWindows)

  /// Named, the workspace is Codex's own: `sandbox_mode` adds to it the folders and the network of
  /// the user's `[sandbox_workspace_write]`, read again at `/new` (seen on 0.153 and 0.179). Not on
  /// Windows, where Codex takes `sandbox_mode` for read-only when its sandbox is off, and the name
  /// as it is.
  static func optionForWorkspace(isWindows: Bool) -> String {
    isWindows ? #"sandbox_mode="workspace-write""# : #"default_permissions=":workspace""#
  }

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
    _ files: CodexConfigurationFiles, saved: CodexSavedPermissions? = nil,
    isWindows: Bool = HostPlatform.isWindows
  ) -> CodexManualSandbox {
    if saved?.isReadOnly == true { return .readOnly }
    let own = files.user.map { sandbox($0, profiles: files.user.flatMap(\.settings)) }
    // A project's file may complete the user's profiles, and its own may not be known to Codex:
    // named, it would refuse to start.
    let others = files.project.map { file -> CodexManualSandbox? in
      file.settings.contains { $0.path.hasPrefix("permissions") }
        ? .readOnly : sandbox(file, profiles: [])
    }
    if (own + others).contains(.readOnly) { return .readOnly }
    if let profile = own.compactMap({ $0 }).first(where: { $0 != .workspace }) { return profile }
    return isWindows && (files.user + files.project).contains(where: widensWorkspace)
      ? .readOnly : .workspace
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
      own.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }),
      staysInWorkspace(own, known)
    else { return .readOnly }
    return .profile(own)
  }

  /// Whether `[sandbox_workspace_write]` adds a folder or the network to the workspace.
  private static func widensWorkspace(_ file: CodexConfiguration) -> Bool {
    file.settings.contains { setting in
      let value = setting.value.filter { !$0.isWhitespace }
      let table = "sandbox_workspace_write"
      if setting.path == table { return true }
      return (setting.path == table + ".writable_roots" && value != "[]")
        || (setting.path == table + ".network_access" && value != "false")
    }
  }

  /// Whether every setting of a permission profile is known to write no further than the
  /// workspace and the temporary folders. Anything else — another folder, the network, a profile
  /// it stands on, a table on one line — is not looked into: the profile is not handed on.
  private static func staysInWorkspace(
    _ name: String, _ settings: [CodexConfiguration.Setting]
  ) -> Bool {
    let prefix = "permissions.\(name)"
    let own = settings.filter { $0.path == prefix || $0.path.hasPrefix(prefix + ".") }
    return !own.isEmpty
      && own.allSatisfy { setting in
        let path = setting.path.dropFirst(prefix.count + 1)
        let value = CodexConfiguration.string(setting.value)
        if path == "description" { return true }
        if path == "extends" { return [":workspace", ":read-only"].contains(value) }
        guard path.hasPrefix("filesystem.") else { return false }
        if ["read", "none", "deny"].contains(value) { return true }
        // `"."`, in a table of its own, ends the path with two dots.
        let written = [":workspace_roots", ":tmpdir", ":slash_tmp"].flatMap { [$0, $0 + ".."] }
        return value == "write" && written.contains(String(path.dropFirst("filesystem.".count)))
      }
  }
}
