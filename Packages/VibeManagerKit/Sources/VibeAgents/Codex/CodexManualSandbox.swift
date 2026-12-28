import Foundation
import VibeApplication
import VibeDomain

/// The sandbox a launch in Manual holds Codex to, for every conversation of its process.
///
/// `/new` and `/clear` read `config.toml` again: a session started in the workspace went on with
/// full access once that file said so. The options of the command line win over it for as long as
/// the process runs. So Manual names the workspace, or read-only when the user's own setting is, or
/// may be, narrower: what goes past it is what Codex asks about. A permission profile of the user's
/// is not named: its content is read again at `/new`, and may have grown.
/// What it forbids to read is lost: Codex's read-only sandbox reads the whole disk.
enum CodexManualSandbox: Equatable {
  case workspace
  case readOnly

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
    let files = files.user + files.project
    return files.allSatisfy { fitsWorkspace($0, isWindows: isWindows) } ? .workspace : .readOnly
  }

  /// Whether the workspace is no wider than what this file says. A value this does not know is
  /// taken for a narrower one.
  private static func fitsWorkspace(_ file: CodexConfiguration, isWindows: Bool) -> Bool {
    file.isRead
      && file.values(of: "sandbox_mode").allSatisfy(
        ["workspace-write", "danger-full-access"].contains)
      && file.values(of: "default_permissions").allSatisfy(
        [":workspace", ":danger-full-access"].contains)
      && !file.settings.contains { changesWorkspace($0, isWindows: isWindows) }
  }

  /// Whether a setting of `[sandbox_workspace_write]` makes the option of a launch wider than it
  /// says: a temporary folder taken out, which `:workspace` puts back; on Windows, where the table
  /// stays in force, a folder or the network added.
  private static func changesWorkspace(
    _ setting: CodexConfiguration.Setting, isWindows: Bool
  ) -> Bool {
    let table = "sandbox_workspace_write"
    let value = setting.value.filter { !$0.isWhitespace }
    switch setting.path {
    case table: return true
    case table + ".writable_roots": return isWindows && value != "[]"
    case table + ".network_access": return isWindows && value != "false"
    case table + ".exclude_slash_tmp", table + ".exclude_tmpdir_env_var":
      return !isWindows && value != "false"
    default: return false
    }
  }
}
