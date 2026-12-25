import Foundation

public struct ExecutableSearchPlan: Hashable, Sendable {
  public let binaryName: String
  /// Absolute or tilde prefixed directories probed before the inherited `PATH`.
  public let candidateDirectories: [String]
  /// Path explicitly configured by the user, which always wins.
  public let userDefinedPath: String?
  /// Whether a login shell may be asked for the binary location as a last resort.
  public let allowsLoginShellFallback: Bool
  /// Looked in once the `PATH` has been: copies the user did not put there themselves (#880).
  public let fallbackDirectories: [String]
  /// Other names the binary is installed under, looked for once its own is found nowhere.
  public let alternateBinaryNames: [String]
  /// Files already tried, which did not answer: the search goes on past them.
  public var excludedPaths: Set<String>

  public init(
    binaryName: String,
    candidateDirectories: [String] = [],
    userDefinedPath: String? = nil,
    allowsLoginShellFallback: Bool = true,
    fallbackDirectories: [String] = [],
    alternateBinaryNames: [String] = [],
    excludedPaths: Set<String> = []
  ) {
    self.fallbackDirectories = fallbackDirectories
    self.alternateBinaryNames = alternateBinaryNames
    self.excludedPaths = excludedPaths
    self.binaryName = binaryName
    self.candidateDirectories = candidateDirectories
    self.userDefinedPath = userDefinedPath
    self.allowsLoginShellFallback = allowsLoginShellFallback
  }
}

public enum ExecutableLocation: Hashable, Sendable {
  case found(path: String, source: AgentDetectionSource)
  case notExecutable(path: String, source: AgentDetectionSource)
  /// The search could not be completed: the login shell never answered where the binary is.
  ///
  /// Distinct from `notFound`, which is an answer. A shell still sourcing its configuration has
  /// said nothing about the installation, and reporting it as missing sends the user off to
  /// install a CLI they already have.
  case timedOut
  case notFound
}

/// What a search found, and where it looked: what the user is told when it found nothing (#880).
public struct ExecutableSearch: Hashable, Sendable {
  public let location: ExecutableLocation
  /// The folders looked in, in order, as this computer names them.
  public let folders: [String]
  /// The files that bear the binary's name and were left aside.
  public let skipped: [AgentSearchAttempt]

  public init(
    location: ExecutableLocation, folders: [String] = [], skipped: [AgentSearchAttempt] = []
  ) {
    self.location = location
    self.folders = folders
    self.skipped = skipped
  }
}

public protocol ExecutableLocator: Sendable {
  func locate(_ plan: ExecutableSearchPlan) async -> ExecutableLocation
  func search(_ plan: ExecutableSearchPlan) async -> ExecutableSearch
  /// Whether a file found earlier is still there.
  func isStillThere(_ path: String) -> Bool
}

extension ExecutableLocator {
  public func isStillThere(_ path: String) -> Bool { true }

  public func search(_ plan: ExecutableSearchPlan) async -> ExecutableSearch {
    ExecutableSearch(location: await locate(plan))
  }
}

public struct ProbeResult: Hashable, Sendable {
  public let exitCode: Int32
  public let standardOutput: String
  public let standardError: String
  public let didTimeOut: Bool
  /// The command wrote more than the probe keeps: the end of its output is missing.
  public let outputTruncated: Bool

  public init(
    exitCode: Int32,
    standardOutput: String = "",
    standardError: String = "",
    didTimeOut: Bool = false,
    outputTruncated: Bool = false
  ) {
    self.exitCode = exitCode
    self.standardOutput = standardOutput
    self.standardError = standardError
    self.didTimeOut = didTimeOut
    self.outputTruncated = outputTruncated
  }

  public var combinedOutput: String {
    [standardOutput, standardError]
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
  }
}

public enum ProbeError: Error, Equatable, Sendable {
  case launchFailed
  /// The system refused to start it, and said why: `errno`, or Windows' `GetLastError()`.
  case launchRefused(code: Int32)
  case cancelled
}

extension Duration {
  /// Full precision conversion: truncating to whole seconds would silently disable any
  /// sub-second timeout or cache lifetime.
  public var seconds: Double {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}

/// Runs a short lived, non interactive command. Never used for the agent itself.
public protocol ProcessProbe: Sendable {
  func run(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    workingDirectoryPath: String?,
    timeout: Duration
  ) async throws -> ProbeResult
}

extension ProcessProbe {
  public func run(
    executablePath: String,
    arguments: [String],
    environment: [String: String] = [:],
    timeout: Duration = .seconds(5)
  ) async throws -> ProbeResult {
    try await run(
      executablePath: executablePath,
      arguments: arguments,
      environment: environment,
      workingDirectoryPath: nil,
      timeout: timeout
    )
  }
}

/// Builds the environment handed to an agent from an allow list.
///
/// Inheriting the full environment of the application would forward anything a launcher
/// injected, including secrets unrelated to the agent.
public enum AgentEnvironmentPolicy {
  public static let defaultAllowedKeys: Set<String> = Set<String>([
    // `NVM_DIR` because nvm is often loaded lazily, by shell functions that source it from there:
    // without it, `npm` and `node` are missing from the shells the agent opens.
    "HOME", "LANG", "LC_ALL", "LC_CTYPE", "LOGNAME", "NVM_DIR", "PATH", "SHELL", "SSH_AUTH_SOCK",
    "TERM", "TERM_PROGRAM", "TMPDIR", "USER", "XDG_CACHE_HOME", "XDG_CONFIG_HOME",
    "XDG_DATA_HOME",
  ]).union(platformAllowedKeys)

  /// What a program needs on Windows and Linux on top of the Mac's (#487). On Windows, node does
  /// not start without `SystemRoot`, npm finds its global folder through `APPDATA`, and a batch
  /// file needs `ComSpec` and `PATHEXT`; without `PSModulePath`, each PowerShell an agent opens can
  /// search every module of the machine, 12 s on GitHub's (#497). On Linux, an agent pasting an
  /// image or asking for a secret reaches the session's display and bus.
  static var platformAllowedKeys: Set<String> {
    #if os(Windows)
      [
        "APPDATA", "COMPUTERNAME", "ComSpec", "HOMEDRIVE", "HOMEPATH", "LOCALAPPDATA",
        "NUMBER_OF_PROCESSORS", "NVM_HOME", "NVM_SYMLINK", "OS", "PATHEXT",
        "PROCESSOR_ARCHITECTURE", "ProgramData", "ProgramFiles", "ProgramFiles(x86)",
        "ProgramW6432", "CommonProgramFiles", "PSModulePath", "SystemDrive", "SystemRoot", "TEMP",
        "TMP",
        "USERDOMAIN", "USERNAME", "USERPROFILE", "windir",
      ]
    #elseif os(Linux)
      ["DBUS_SESSION_BUS_ADDRESS", "DISPLAY", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR"]
    #else
      []
    #endif
  }

  public static func environment(
    base: [String: String],
    allowedKeys: Set<String> = defaultAllowedKeys,
    additionalKeys: Set<String> = [],
    overrides: [String: String] = [:]
  ) -> [String: String] {
    let allowed = allowedKeys.union(additionalKeys)
    #if os(Windows)
      // Windows ignores the case of a variable's name: its `PATH` is written `Path`.
      let folded = Set(allowed.map { $0.uppercased() })
      var environment = base.filter { folded.contains($0.key.uppercased()) }
      for (key, value) in overrides {
        for existing in environment.keys
        where existing != key && existing.caseInsensitiveCompare(key) == .orderedSame {
          environment[existing] = nil
        }
        environment[key] = value
      }
      return environment
    #else
      var environment = base.filter { allowed.contains($0.key) }
      for (key, value) in overrides {
        environment[key] = value
      }
      return environment
    #endif
  }
}
