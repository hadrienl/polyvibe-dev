/// The approval mode an agent was really started with, read off its arguments, for the diagnostics
/// (#915): what the user chose in the settings may have changed since. Its name, nothing else.
public enum AgentLaunchApproval: String, Hashable, Sendable, DiagnosticTokenConvertible {
  /// The CLI reviews its requests itself.
  case automatic
  /// Every request is asked of the user.
  case manual
  /// Nothing was passed: the CLI's own setting applies.
  case cli

  public init(_ arguments: [String]) {
    // Past `--`, words of the user's.
    let options = arguments.prefix { $0 != "--" }
    func follows(_ option: String, _ isExpected: (String) -> Bool) -> Bool {
      zip(options, options.dropFirst()).contains { $0 == option && isExpected($1) }
    }
    if options.contains("--approve-for-me") || follows("--mode", { $0 == "auto" }) {
      self = .automatic
    } else if follows("-a", { $0 == "on-request" })
      && follows("-c", { $0 == #"approvals_reviewer="user""# })
      || follows("--settings", { $0.contains("request-review") })
    {
      self = .manual
    } else {
      self = .cli
    }
  }
}
