import Foundation
import VibeApplication

/// `codex exec fork` on the session's conversation (#677), kept nowhere. Its sandbox writes in the
/// folder it runs in, the aside's, and nowhere else — `/tmp` and the temporary folder included —,
/// without the network; without the user's configuration, whose tool servers run outside it.
struct CodexAsideCommand: AsideCommand {
  func arguments(for request: AsideRequest) -> [String] {
    var arguments = [
      "exec", "fork", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
      "--ignore-rules", "--json",
      "--disable", "hooks", "--disable", "apps", "--disable", "plugins",
      "-c", "sandbox_mode=\"workspace-write\"",
      "-c", "approval_policy=\"never\"",
      "-c", "sandbox_workspace_write.writable_roots=[]",
      "-c", "sandbox_workspace_write.network_access=false",
      "-c", "sandbox_workspace_write.exclude_slash_tmp=true",
      "-c", "sandbox_workspace_write.exclude_tmpdir_env_var=true",
    ]
    arguments += CodexToolOptions.options(for: request.toolServers)
    for server in request.toolServers {
      // Polyvibe asks for itself before anything is done as the user (ADR 0023), and nobody is
      // there to answer Codex.
      arguments += ["-c", "mcp_servers.\(server.name).default_tools_approval_mode=\"approve\""]
    }
    if let model = request.modelID { arguments += ["-m", model] }
    if let effort = request.effort.flatMap(AgentEffortLevel.argument) {
      arguments += ["-c", "model_reasoning_effort=\(effort)"]
    }
    return arguments + [request.conversationID, "-"]
  }

  func workingDirectoryPath(for request: AsideRequest) -> String {
    request.artifactsDirectory.path
  }

  var additionalEnvironment: [String: String] { [:] }

  func makeReader() -> any AsideOutputReading { CodexAsideReader() }

  var notices: [String] {
    ["Reading prompt from stdin...", "Reading additional input from stdin..."]
  }
}

/// Codex tells its messages whole, one after the other.
struct CodexAsideReader: AsideOutputReading {
  private var said: [String] = []

  mutating func read(_ line: Data) -> AsideOutput? {
    guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
      return nil
    }
    switch record["type"] as? String {
    case "item.completed":
      guard let item = record["item"] as? [String: Any],
        item["type"] as? String == "agent_message", let text = item["text"] as? String,
        !text.isEmpty
      else { return nil }
      said.append(text)
      return .answer(said.joined(separator: "\n\n"))
    case "turn.completed":
      return .finished
    case "error":
      return (record["message"] as? String).map { .problem($0) }
    case "turn.failed":
      return .failed((record["error"] as? [String: Any])?["message"] as? String)
    default:
      return nil
    }
  }
}

extension CodexAgentProvider: AsideProviding {
  public func asideAnswerer() -> any AsideAnswering {
    CommandLineAsideAnswerer(provider: self, command: CodexAsideCommand())
  }

  /// Among the models that can read what the session's reads.
  public func leastExpensiveAsideModelID(
    prices: ModelPriceList?, sessionModelID: String?
  ) async -> String? {
    Self.leastExpensive(
      of: await catalog.asideModels(sessionModelID: sessionModelID), prices: prices,
      providerID: "codex")
  }
}
