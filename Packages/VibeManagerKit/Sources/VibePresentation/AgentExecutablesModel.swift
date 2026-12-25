import Foundation
import VibeApplication

/// The programs the user chose for the agents (#880), and what the window lends to choose one.
@MainActor
public final class AgentExecutablesModel {
  private let paths: any AgentExecutablePaths
  /// Asks for a file, given the question's title. Set by the window that shows the settings.
  public var chooseFile: (@MainActor (String) async -> URL?)?
  /// Puts a text in the clipboard.
  public var copy: (@MainActor (String) -> Void)?

  public init(paths: any AgentExecutablePaths) {
    self.paths = paths
  }

  public func path(for provider: AgentProviderID) -> String? { paths.path(for: provider) }

  /// A file as this system writes it: a URL's path leans its separators the other way on Windows,
  /// which `cmd.exe` does not take for a script's.
  static func nativePath(of file: URL) -> String {
    #if os(Windows)
      let path = file.path.replacingOccurrences(of: "/", with: "\\")
      let isDrive = path.hasPrefix("\\") && path.dropFirst(2).first == ":"
      return isDrive ? String(path.dropFirst()) : path
    #else
      return file.path
    #endif
  }

  func setPath(_ path: String?, for provider: AgentProviderID) {
    paths.setPath(path, for: provider)
  }
}

/// The words of an agent's search, on its page of the settings and beside it in a new session.
package enum AgentSearchWording {
  package static var chooseProgram: String {
    String(
      localized: "Choose the Program…", bundle: .module,
      comment: "A button: the user picks an agent's program file themselves.")
  }
  static var searchAutomatically: String {
    String(
      localized: "Search Automatically", bundle: .module,
      comment: "A button: forgets the program the user picked for an agent, and looks for it again."
    )
  }
  static var whereItLooked: String {
    String(
      localized: "Where Polyvibe Looked", bundle: .module,
      comment: "Above the list of the folders an agent was looked for in.")
  }
  static var copyReport: String {
    String(
      localized: "Copy Report", bundle: .module,
      comment: "A button: copies what the detection of an agent found, to send to support.")
  }
  static func folders(_ count: Int, agent: String) -> String {
    String(
      localized: "Folders searched: \(count). They are listed in Settings › \(agent).",
      bundle: .module, comment: "A number, then an agent's name, which names its settings page.")
  }
}

extension AppModel {
  /// Lets the user pick the program of an agent, then detects it again. Nothing changes when they
  /// give up.
  public func chooseAgentExecutable(
    for provider: AgentProviderID, choosing: (@MainActor (String) async -> URL?)? = nil
  ) async {
    guard let agentExecutables, let choose = choosing ?? agentExecutables.chooseFile,
      let file = await choose(AgentSearchWording.chooseProgram)
    else { return }
    await setAgentExecutable(AgentExecutablesModel.nativePath(of: file), for: provider)
  }

  /// `nil` goes back to the search.
  package func setAgentExecutable(_ path: String?, for provider: AgentProviderID) async {
    agentExecutables?.setPath(path, for: provider)
    // This agent alone, at once: a detection of all of them may be waiting for another one. The one
    // it supersedes had read the previous choice.
    _ = await agents?.provider(id: provider)?.availability(forceRefresh: true)
    while isRefreshingAgents {
      do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
    }
    await refreshAgents()
  }
}
