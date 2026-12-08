import Darwin
import Foundation
import VibeApplication
import VibeProcess

/// A Claude Code or Codex process running outside Polyvibe (#693).
public struct RunningAgent: Sendable, Equatable {
  /// `claude-code` or `codex`: the CLI, whichever account it runs.
  public var providerID: String
  public var arguments: [String]
  public var workingDirectory: String?

  public init(providerID: String, arguments: [String], workingDirectory: String?) {
    self.providerID = providerID
    self.arguments = arguments
    self.workingDirectory = workingDirectory
  }
}

public protocol RunningAgentListing: Sendable {
  func runningAgents() -> [RunningAgent]
}

/// Reads the processes from the kernel, as `ProcessArguments` does: nothing is started.
///
/// Polyvibe's own agents are left out, those it started and those its terminal host kept: a
/// conversation is open elsewhere only if another tool has it.
public struct DarwinRunningAgents: RunningAgentListing {
  public init() {}

  public func runningAgents() -> [RunningAgent] {
    let own = getpid()
    let bundle = Bundle.main.bundlePath
    var result: [RunningAgent] = []
    for pid in Self.allProcessIdentifiers() where pid != own {
      guard let arguments = ProcessArguments.of(pid),
        let provider = Self.agent(of: arguments), Self.isInteractive(arguments)
      else { continue }
      let ancestors = ProcessAncestry.lineage(of: pid).dropFirst()
      let isOwn = ancestors.contains { ancestor in
        ancestor.processIdentifier == own
          || (ProcessArguments.of(ancestor.processIdentifier)?.first?.hasPrefix(bundle) ?? false)
      }
      guard !isOwn else { continue }
      // The native CLI a Node wrapper started is the same conversation: counted once.
      let isChildOfAgent = ancestors.contains { ancestor in
        ProcessArguments.of(ancestor.processIdentifier).flatMap(Self.agent(of:)) == provider
      }
      guard !isChildOfAgent else { continue }
      result.append(
        RunningAgent(
          providerID: provider, arguments: arguments,
          workingDirectory: Self.workingDirectory(of: pid)))
    }
    return result
  }

  /// The CLI a command line runs: the executable itself, or the script Node was given.
  static func agent(of arguments: [String]) -> String? {
    for argument in arguments.prefix(2) {
      let name = URL(fileURLWithPath: argument).lastPathComponent
      if name == "claude" || argument.contains("/@anthropic-ai/claude-code/") {
        return ClaudeCodeAgentProvider.id.rawValue
      }
      if name == "codex" || argument.contains("/@openai/codex/") {
        return CodexAgentProvider.id.rawValue
      }
    }
    return nil
  }

  /// Whether a command line is a conversation someone types in: not a server an editor runs
  /// (`codex app-server`, `codex mcp-server`, `claude mcp serve`), not a script (`claude -p`,
  /// `codex exec`).
  static func isInteractive(_ arguments: [String]) -> Bool {
    if arguments.contains(where: { $0 == "-p" || $0 == "--print" }) { return false }
    // The subcommand follows the CLI itself: the executable, or the script Node was given.
    guard
      let cli = arguments.prefix(2).lastIndex(where: { agent(of: [$0]) != nil }),
      cli + 1 < arguments.count
    else { return true }
    let headless: Set<String> = ["app-server", "mcp-server", "mcp", "exec", "e", "proto"]
    return !headless.contains(arguments[cli + 1])
  }

  static func allProcessIdentifiers() -> [pid_t] {
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(count) + 64)
    let filled = pids.withUnsafeMutableBytes {
      proc_listallpids($0.baseAddress, Int32($0.count))
    }
    guard filled > 0 else { return [] }
    return Array(pids.prefix(Int(filled))).filter { $0 > 0 }
  }

  static func workingDirectory(of pid: pid_t) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
      String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return path.isEmpty ? nil : path
  }
}
