import Foundation
import VibeApplication
import VibeDomain

/// Turns a launch request into the `argv` of the interactive Codex terminal interface.
///
/// Pure and total: the same request always yields the same array, so the generated commands
/// are covered by golden tests without ever running `codex`.
public struct CodexArgumentBuilder: CommandLineAgentArgumentBuilder {
  public init() {}

  public func arguments(
    for request: AgentLaunchRequest,
    promptDelivery: PromptDelivery,
    descriptor: AgentDescriptor
  ) throws -> [String] {
    var arguments: [String] = []
    // Everything that is not an option goes after `--`, so a prompt or a session name
    // starting with `-` cannot be read as a flag by the CLI's parser.
    var positionals: [String] = []

    switch request.resume {
    case .identifier(let identifier):
      // The subcommand comes first: its options are parsed after it, not before.
      arguments.append("resume")
      positionals.append(try Self.validatedResumeIdentifier(identifier))
    case .copy(let identifier):
      // A new rollout, holding the conversation's history, and the original left as it was
      // (#693). Its identifier is captured as a new conversation's is.
      arguments.append("fork")
      positionals.append(try Self.validatedResumeIdentifier(identifier))
    case .none:
      break
    }

    switch request.approvalMode {
    // The mode is said twice: Codex keeps its own options for the conversation it starts on, and
    // reads `config.toml` again at `/new` and `/clear`. The `-c` options win over that file for as
    // long as the process runs (tried on 0.153 and 0.179): each conversation keeps the mode of the
    // launch, and none is given the full access that file may ask for. The provider keeps the limits
    // that file sets in place of the workspace: `CodexLaunchSandbox`.
    case .autoReview:
      arguments += [
        "--approve-for-me", "-c", #"approvals_reviewer="auto_review""#,
        "-c", #"approval_policy="on-request""#, "-c", CodexLaunchSandbox.workspaceOption,
      ]
    case .manual:
      arguments += [
        "-a", "on-request", "-c", #"approvals_reviewer="user""#,
        "-c", CodexLaunchSandbox.workspaceOption,
      ]
    case nil:
      break
    }

    if let modelID = request.modelID {
      arguments.append(contentsOf: ["-m", try Self.validatedModelID(modelID)])
    }

    if let effort = request.effort.flatMap(AgentEffortLevel.argument) {
      // The setting of `config.toml`, for this process only: Codex has no option of its own.
      arguments.append(contentsOf: ["-c", "model_reasoning_effort=\(effort)"])
    }

    // Passed explicitly even though the terminal already starts the process there: `codex`
    // derives its workspace root and filters resumable sessions from this directory.
    arguments.append(contentsOf: ["-C", request.workingDirectoryPath])
    // `readableDirectoryPaths` is left out on purpose: Codex reads the whole disk in its sandbox
    // already, and its `--add-dir` would make the folder writable (verified on 0.171, #583).

    switch promptDelivery {
    case .none, .typedOnceReady, .typedMessageOnceReady:
      break
    case .argument:
      positionals.append(request.initialPrompt ?? "")
    case .standardInput(let prompt):
      // In a pseudo terminal the standard input *is* the keyboard: writing a prompt there
      // types it into the composer, and its first newline submits a half written message.
      throw AgentLaunchError.promptTooLarge(
        byteCount: prompt.utf8.count,
        limit: AgentPromptLimits.argumentByteLimit
      )
    }

    if !positionals.isEmpty {
      arguments.append("--")
      arguments.append(contentsOf: positionals)
    }
    return arguments
  }

  /// The conversation a plan resumes, `nil` for one that begins a new conversation. Read from
  /// the arguments this builder shaped: the subcommand first, the identifier after `--`.
  public static func resumedIdentifier(in arguments: [String]) -> String? {
    guard arguments.first == "resume", let separator = arguments.firstIndex(of: "--"),
      arguments.index(after: separator) < arguments.endIndex
    else { return nil }
    return arguments[arguments.index(after: separator)]
  }

  /// Only the shape of a slug is checked. Membership of a catalog is not: see
  /// `CodexAgentProvider.models()`.
  static func validatedModelID(_ modelID: String) throws -> String {
    guard isWellFormed(modelID), !modelID.contains("/") else {
      throw AgentLaunchError.unsupportedModel(modelID)
    }
    return modelID
  }

  /// A rollout identifier or a session name, never a path fragment and never a flag.
  static func validatedResumeIdentifier(_ identifier: String) throws -> String {
    guard isWellFormed(identifier), !identifier.contains("/") else {
      throw AgentLaunchError.missingResumeIdentifier
    }
    return identifier
  }

  private static func isWellFormed(_ value: String) -> Bool {
    AgentArgumentToken.isWellFormed(value)
  }
}
