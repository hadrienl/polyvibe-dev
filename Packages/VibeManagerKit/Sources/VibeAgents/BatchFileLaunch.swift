import Foundation
import VibeApplication
import VibeProcess

/// Starting an agent that is a Windows batch file — npm's `claude.cmd` or `codex.cmd` (#505).
///
/// `cmd.exe` runs it, reads 8191 characters at most and ends a command at its first line break
/// (`BatchFileCommandLine`). What Polyvibe adds to a launch — the hooks, the tools, instructions of
/// several paragraphs — fits neither: it is written to files the agent reads. A first message is
/// typed (`PromptDelivery.typedMessageOnceReady`).
///
/// The files stay after the launch, replaced by the session's next one: an agent may read its
/// settings again while it runs. They hold no secret, only what the command line would have shown.
enum BatchFileLaunch {
  /// The longest text handed over as an argument: the options need the rest of the line.
  static let maximumArgumentLength = 1_024

  /// Whether `cmd.exe` passes `text` on, whole, beside the launch's options.
  static func passes(_ text: String) -> Bool {
    guard let quoted = try? BatchFileCommandLine.quoted(text) else { return false }
    return quoted.utf16.count <= maximumArgumentLength
  }

  /// Whether `cmd.exe` runs the whole plan as it is.
  static func fits(_ plan: AgentLaunchPlan) -> Bool {
    (try? BatchFileCommandLine.make(script: plan.executablePath, arguments: plan.arguments)) != nil
  }

  /// Room left on the line for what the script adds to it: the path of the program behind it.
  static let scriptAllowance = 1_024

  /// The arguments of a one-shot run (`StructuredAnswerCommand.claude`) as `cmd.exe` passes them on
  /// (#900): the system prompt, of several paragraphs, in a file of `directory`; the schema on one
  /// line, and without its descriptions — the system prompt says the same — when it is still too
  /// long. As they are for an agent that is a program.
  static func fittingAnswer(
    _ arguments: [String], to executablePath: String, filesIn directory: URL
  ) throws -> [String] {
    guard BatchFileCommandLine.isBatchFile(executablePath) else { return arguments }
    var fitted = arguments
    if let option = fitted.firstIndex(of: "--system-prompt"), option + 1 < fitted.endIndex {
      let file = try write(fitted[option + 1], named: "system-prompt.md", in: directory)
      fitted.replaceSubrange(option...(option + 1), with: ["--system-prompt-file", file])
    }
    if let option = fitted.firstIndex(of: "--json-schema"), option + 1 < fitted.endIndex,
      let schema = try? JSONSerialization.jsonObject(with: Data(fitted[option + 1].utf8))
    {
      fitted[option + 1] = try singleLine(schema)
      let line = try? BatchFileCommandLine.make(script: executablePath, arguments: fitted)
      if (line?.utf16.count ?? .max) > BatchFileCommandLine.maximumLength - scriptAllowance {
        fitted[option + 1] = try singleLine(withoutDescriptions(schema))
      }
    }
    return fitted
  }

  private static func singleLine(_ schema: Any) throws -> String {
    String(
      decoding: try JSONSerialization.data(
        withJSONObject: schema, options: [.sortedKeys, .withoutEscapingSlashes]),
      as: UTF8.self)
  }

  /// A property may be called "description" too: only the words of a schema are dropped.
  private static func withoutDescriptions(_ schema: Any) -> Any {
    if let list = schema as? [Any] { return list.map(withoutDescriptions) }
    guard let object = schema as? [String: Any] else { return schema }
    return object.filter { !($0.key == "description" && $0.value is String) }
      .mapValues(withoutDescriptions)
  }

  /// Writes one of a launch's files, for the user alone, and gives the path to hand the agent.
  static func write(_ text: String, named name: String, in directory: URL) throws -> String {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let file = directory.appendingPathComponent(name, isDirectory: false)
    try FileReplacement.write(Data(text.utf8), to: file)
    #if os(Windows)
      return file.path.replacingOccurrences(of: "/", with: "\\")
    #else
      return file.path
    #endif
  }
}

extension AgentLaunchPlan {
  func replacing(arguments: [String], losesUserLimits: Bool? = nil) -> AgentLaunchPlan {
    AgentLaunchPlan(
      providerID: providerID, executablePath: executablePath, arguments: arguments,
      environment: environment, workingDirectoryPath: workingDirectoryPath,
      promptDelivery: promptDelivery, version: version,
      losesUserLimits: losesUserLimits ?? self.losesUserLimits)
  }
}

/// Claude Code reads its settings and its instructions from files as well.
extension ClaudeCodeAgentProvider: AgentLaunchFitting {
  public func fittingLaunch(_ plan: AgentLaunchPlan, filesIn directory: URL) throws
    -> AgentLaunchPlan
  {
    guard BatchFileCommandLine.isBatchFile(plan.executablePath) else { return plan }
    var arguments = plan.arguments
    var index = arguments.startIndex
    while index + 1 < arguments.endIndex, arguments[index] != "--" {
      let value = arguments[index + 1]
      switch arguments[index] {
      case "--settings" where value.hasPrefix("{"):
        arguments[index + 1] = try BatchFileLaunch.write(
          value, named: "settings.json", in: directory)
      case "--append-system-prompt":
        arguments[index] = "--append-system-prompt-file"
        arguments[index + 1] = try BatchFileLaunch.write(
          value, named: "instructions.md", in: directory)
      default:
        break
      }
      index += 1
    }
    return plan.replacing(arguments: arguments)
  }
}

/// Codex takes its options on the command line only, where they fit but for long instructions:
/// those are then left in a file it is told to read first. It reads the whole disk in its sandbox.
extension CodexAgentProvider: AgentLaunchFitting {
  public func fittingLaunch(_ plan: AgentLaunchPlan, filesIn directory: URL) throws
    -> AgentLaunchPlan
  {
    guard BatchFileCommandLine.isBatchFile(plan.executablePath), !BatchFileLaunch.fits(plan),
      let index = plan.arguments.firstIndex(where: {
        $0.hasPrefix(CodexToolOptions.instructionsKey)
      })
    else { return plan }
    let value = String(plan.arguments[index].dropFirst(CodexToolOptions.instructionsKey.count))
    guard let text = CodexToolOptions.developerInstructions(in: "developer_instructions=" + value)
    else { return plan }
    let file = try BatchFileLaunch.write(text, named: "instructions.md", in: directory)
    var arguments = plan.arguments
    arguments[index] =
      CodexToolOptions.instructionsKey
      + CodexToolOptions.tomlString(
        "Your instructions for this session are in the file \(file). Read it whole before anything "
          + "else, and follow it as if it were written here.")
    return plan.replacing(arguments: arguments)
  }
}
