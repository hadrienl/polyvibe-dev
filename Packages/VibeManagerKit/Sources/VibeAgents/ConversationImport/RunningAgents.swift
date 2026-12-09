import Foundation
import VibeApplication
import VibeProcess

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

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
///
/// The Mac asks `proc_listallpids` and `proc_pidinfo`, Linux reads `/proc` (#481). Windows keeps
/// another process's command line and folder in that process's own memory: there a process is
/// known by the file it runs alone, and its folder is not known.
public struct SystemRunningAgents: RunningAgentListing {
  public init() {}

  public func runningAgents() -> [RunningAgent] {
    let own = pid_t(ProcessInfo.processInfo.processIdentifier)
    let bundle = Self.comparable(Bundle.main.bundlePath)
    let commandLine = Self.commandLines()
    var result: [RunningAgent] = []
    for pid in Self.allProcessIdentifiers() where pid != own {
      guard let arguments = commandLine(pid),
        let provider = Self.agent(of: arguments), Self.isInteractive(arguments)
      else { continue }
      let ancestors = ProcessAncestry.lineage(of: pid).dropFirst()
      let isOwn = ancestors.contains { ancestor in
        ancestor.processIdentifier == own
          || (commandLine(ancestor.processIdentifier)?.first.map(Self.comparable)?.hasPrefix(bundle)
            ?? false)
      }
      guard !isOwn else { continue }
      // The native CLI a Node wrapper started is the same conversation: counted once.
      let isChildOfAgent = ancestors.contains { ancestor in
        commandLine(ancestor.processIdentifier).flatMap(Self.agent(of:)) == provider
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
      let name = Self.commandName(argument)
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

  /// The file a command line names. On Windows, whose names ignore case, in lower case and without
  /// the `.exe` it gives it.
  static func commandName(_ argument: String) -> String {
    let name = URL(fileURLWithPath: argument).lastPathComponent
    #if os(Windows)
      let lowered = name.lowercased()
      return lowered.hasSuffix(".exe") ? String(lowered.dropLast(4)) : lowered
    #else
      return name
    #endif
  }

  /// A path as it is compared. On Windows, whose paths ignore case and take either slash, in lower
  /// case with backslashes.
  static func comparable(_ path: String) -> String {
    #if os(Windows)
      return path.lowercased().replacingOccurrences(of: "/", with: "\\")
    #else
      return path
    #endif
  }

  #if canImport(Darwin)
    /// A process's arguments, asked of the kernel each time.
    static func commandLines() -> (pid_t) -> [String]? { ProcessArguments.of }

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
  #elseif os(Windows)
    /// The file a process runs: its full path when Windows gives it to this user, the name a
    /// Toolhelp snapshot gives otherwise. Its arguments are not read.
    static func commandLines() -> (pid_t) -> [String]? {
      let probe = SystemProcessLivenessProbe()
      let names = Dictionary(
        processSnapshot().map { ($0.pid, $0.name) }, uniquingKeysWith: { first, _ in first })
      return { pid in (probe.imagePath(of: pid) ?? names[pid]).map { [$0] } }
    }

    /// The processes whose file is Claude Code's or Codex's: only they are asked their path.
    static func allProcessIdentifiers() -> [pid_t] {
      processSnapshot().filter { agent(of: [$0.name]) != nil }.map(\.pid)
    }

    /// Every process and the name of the file it runs, in a Toolhelp snapshot.
    static func processSnapshot() -> [(pid: pid_t, name: String)] {
      let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
      guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return [] }
      defer { _ = CloseHandle(snapshot) }
      var entry = PROCESSENTRY32W()
      entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
      guard Process32FirstW(snapshot, &entry) else { return [] }
      var result: [(pid: pid_t, name: String)] = []
      repeat {
        let pid = pid_t(bitPattern: entry.th32ProcessID)
        let name = withUnsafeBytes(of: entry.szExeFile) { bytes in
          String(decoding: bytes.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
        }
        if pid > 0 { result.append((pid, name)) }
      } while Process32NextW(snapshot, &entry)
      return result
    }

    /// Another process's folder lives in its own memory: not read.
    static func workingDirectory(of pid: pid_t) -> String? { nil }
  #else
    /// A process's arguments, read from `/proc` each time.
    static func commandLines() -> (pid_t) -> [String]? { ProcessArguments.of }

    /// The numbered folders of `/proc`.
    static func allProcessIdentifiers() -> [pid_t] {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
      return names.compactMap { pid_t($0) }.filter { $0 > 0 }
    }

    /// The link `/proc/<pid>/cwd`, which only the process's owner may follow.
    static func workingDirectory(of pid: pid_t) -> String? {
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
      let length = readlink("/proc/\(pid)/cwd", &buffer, buffer.count - 1)
      guard length > 0 else { return nil }
      let path = String(
        decoding: buffer.prefix(length).map { UInt8(bitPattern: $0) }, as: UTF8.self)
      // A folder since removed reads `/path (deleted)`: it is no folder any more.
      return path.hasPrefix("/") && !path.hasSuffix(" (deleted)") ? path : nil
    }
  #endif
}
