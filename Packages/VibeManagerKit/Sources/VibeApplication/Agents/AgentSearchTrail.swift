import Foundation

/// A file that bears an agent's name and was not used, and why (#880).
public struct AgentSearchAttempt: Hashable, Sendable {
  public enum Reason: Hashable, Sendable {
    /// The path the user chose names nothing any more.
    case missing
    /// An execution alias of the Microsoft Store, which may open a window instead of answering.
    case storeAlias
    case notExecutable
    case timedOut
    /// The system refused to start it: `errno`, or Windows' `GetLastError()`. `nil` when it did not
    /// say.
    case refused(code: Int32?)
    /// It ran, and failed: the first line it wrote, shown on this computer and never exported.
    case exited(code: Int32, message: String?)
  }

  public let path: String
  public let reason: Reason

  public init(path: String, reason: Reason) {
    self.path = path
    self.reason = reason
  }

  public var sentence: String {
    switch reason {
    case .missing:
      return String(
        localized: "\(path) is no longer there.", bundle: .module, comment: "A program's path.")
    case .storeAlias:
      return String(
        localized: "\(path) is a Microsoft Store shortcut, which Polyvibe does not run.",
        bundle: .module, comment: "A program's path.")
    case .notExecutable:
      return String(
        localized: "\(path) is not a program Polyvibe can run.", bundle: .module,
        comment: "A program's path.")
    case .timedOut:
      return String(
        localized: "\(path) did not answer in time.", bundle: .module,
        comment: "A program's path.")
    case .refused(let code?):
      return String(
        localized: "The system refused to start \(path) (error \(Int(code))).", bundle: .module,
        comment: "A program's path, then an error number.")
    case .refused(nil):
      return String(
        localized: "The system refused to start \(path).", bundle: .module,
        comment: "A program's path.")
    case .exited(let code, let message?):
      return String(
        localized: "\(path) failed with code \(Int(code)): \(message)", bundle: .module,
        comment: "A program's path, its exit code, then the first line it wrote.")
    case .exited(let code, nil):
      return String(
        localized: "\(path) failed with code \(Int(code)).", bundle: .module,
        comment: "A program's path, then its exit code.")
    }
  }
}

/// What explains that an agent the user did install is not found.
public enum AgentSearchHint: String, Hashable, Sendable {
  /// A Linux distribution is installed in WSL, where the agent may be.
  case wsl
  /// The agent's desktop application is there, without a command.
  case desktopApplication

  public func sentence(agent: String) -> String {
    switch self {
    case .wsl:
      return String(
        localized:
          "Polyvibe does not use an agent installed in WSL: install \(agent) in Windows itself.",
        bundle: .module, comment: "An agent's name. WSL is the Windows Subsystem for Linux.")
    case .desktopApplication:
      return String(
        localized:
          "The \(agent) app is installed, but not its command-line tool, which Polyvibe needs.",
        bundle: .module, comment: "An agent's name.")
    }
  }
}

/// Where an agent was looked for, and what was found on the way.
public struct AgentSearchTrail: Hashable, Sendable {
  public var folders: [String]
  public var attempts: [AgentSearchAttempt]
  public var hints: [AgentSearchHint]

  public init(
    folders: [String] = [], attempts: [AgentSearchAttempt] = [], hints: [AgentSearchHint] = []
  ) {
    self.folders = folders
    self.attempts = attempts
    self.hints = hints
  }

  /// The trail in a report to share: every path redacted, no word a program wrote.
  var reportLines: [String] {
    attempts.map { "Not used: \(RedactedPath($0.path).rawValue) (\($0.reason.reportLabel))" }
      + hints.map { "Hint: \($0.rawValue)" }
      + folders.map { "Searched: \(RedactedPath($0).rawValue)" }
  }
}

extension AgentSearchAttempt.Reason {
  var reportLabel: String {
    switch self {
    case .refused(let code?): "\(diagnosticToken.rawValue) \(code)"
    case .exited(let code, _): "\(diagnosticToken.rawValue) \(code)"
    case .missing, .storeAlias, .notExecutable, .timedOut, .refused(nil): diagnosticToken.rawValue
    }
  }
}

extension AgentDiagnostic {
  /// Why an agent that cannot run was not found, or did not answer, in sentences for this computer's
  /// screen: they name paths. An agent that did answer, too old or signed out, has its own remedy:
  /// the copies passed over on the way to it are not what the user has to mend.
  public var explanations: [String] {
    switch state {
    case .notFound, .notExecutable, .probeFailed: break
    case .available, .outdated, .unauthenticated: return []
    }
    guard let search else { return [] }
    return search.attempts.map(\.sentence)
      + search.hints.map { $0.sentence(agent: providerName) }
  }
}
