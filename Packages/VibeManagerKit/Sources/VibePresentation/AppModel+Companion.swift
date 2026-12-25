import Foundation
import VibeApplication
import VibeDomain

#if canImport(OSLog)
  import OSLog
#else
  /// The unified log is the Mac's (#492): elsewhere the companion's notices are not kept.
  private struct Logger {
    init(subsystem: String, category: String) {}
    func notice(_ message: LogMessage) {}
  }

  /// A notice as `OSLog` takes it, privacy included, kept nowhere.
  private struct LogMessage: ExpressibleByStringInterpolation {
    struct StringInterpolation: StringInterpolationProtocol {
      init(literalCapacity: Int, interpolationCount: Int) {}
      mutating func appendLiteral(_ literal: String) {}
      mutating func appendInterpolation<T>(_ value: T, privacy: LogPrivacy = .private) {}
    }

    init(stringLiteral value: String) {}
    init(stringInterpolation: StringInterpolation) {}
  }

  private enum LogPrivacy {
    case `public`
    case `private`
  }
#endif

private let companionLogger = Logger(
  subsystem: "eu.hadrien.VibeManager.companion", category: "remote")

/// What the mobile companion asks of the model beyond what the window reads (#400): the choices
/// of a new session, and its creation.
extension AppModel {
  /// The folders a new session is offered, the most recent first, as the New Session sheet lists
  /// them.
  public var companionRecentFolders: [String] {
    offeredRecentFolders.map(\.path)
  }

  /// The agent a new session proposes for each of these folders (#634), as the New Session sheet
  /// does: the one remembered for the folder, unless it cannot run. A folder with no such agent
  /// is left out.
  public func companionAgents(forFolders paths: [String]) async -> [String: String] {
    guard let agents else { return [:] }
    let availabilities = await agents.availabilities(forceRefresh: false)
    var found: [String: String] = [:]
    for path in paths {
      guard let agent = rememberedAgent(forFolder: path),
        availabilities[AgentProviderID(agent)]?.isUsable == true
      else { continue }
      found[path] = agent
    }
    return found
  }

  /// The agents a new session can be created with, read from the registry: the window's list
  /// stays empty until the launch has adopted the running agents and settled the usage, and a
  /// phone asking in the meantime was offered no agent at all.
  public func companionAgentDescriptors() async -> [AgentDescriptor] {
    await agents?.descriptors() ?? []
  }

  /// The agent a new session proposes in a folder it knows no agent for, as the New Session sheet
  /// does: the first that can run.
  public func companionDefaultAgent() async -> String? {
    guard let agents else { return nil }
    let availabilities = await agents.availabilities(forceRefresh: false)
    return await agents.descriptors().first { availabilities[$0.id]?.isUsable == true }?.id
      .rawValue
  }

  /// Whether the session's agent runs, or is being launched: stored closed until its process
  /// exists, a session the phone just created is not one to start again (#697).
  public func companionAgentRuns(_ id: SessionID) -> Bool {
    launcher?.isRunning(id) == true
  }

  /// A project icon's PNG, as the sessions wear it.
  public func companionIconPNG(_ sha256: String) async -> Data? {
    guard let id = SessionIconID(sha256: sha256) else { return nil }
    return await iconStore.pngData(for: id)
  }

  /// The project icon a folder offers, as the New Session sheet finds it.
  public func companionProjectIcon(inFolder path: String) async -> Data? {
    await projectIcons.icon(inFolder: (path as NSString).expandingTildeInPath)?.pngData
  }

  /// Stops what the session's agent does, as Escape in its terminal.
  public func companionInterrupt(_ id: SessionID) async {
    guard let session = sessions.first(where: { $0.id == id }) else { return }
    let model = conversations.show(session)
    companionLogger.notice(
      "interrupt: pane \(self.pane(for: id) != nil, privacy: .public), status \(String(describing: self.pane(for: id)?.status), privacy: .public), write \(model.write != nil, privacy: .public), key \(model.promptFormat.interruptKey, privacy: .public)"
    )
    await model.interrupt()
  }

  /// The prompt templates, in the user's order.
  public var companionTemplates: [PromptTemplate] {
    templates.library.templates
  }

  /// An agent's models, `[]` for one that offers no choice.
  public func companionModels(of providerID: String) async -> [AgentModel] {
    guard let provider = await agents?.provider(id: AgentProviderID(providerID)) else { return [] }
    return await provider.models()
  }

  /// Creates a session as the New Session sheet does, and starts its agent unless it is to wait
  /// in À faire. A name left empty is taken from the first line of the message, else the folder.
  /// Returns as soon as the session is listed, while its agent may still be starting.
  public func createCompanionSession(
    name: String, folder: String, providerID: String, modelID: String?, prompt: String,
    start: Bool, coordinates: Bool, appearance: SessionAppearance? = nil
  ) async throws -> SessionID {
    guard let agents else { throw CompanionCreationError.noAgent }
    let path = (folder as NSString).expandingTildeInPath
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw CompanionCreationError.folderMissing }
    let given = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let firstLine =
      prompt.split(whereSeparator: \.isNewline).first.map(String.init)?
      .trimmingCharacters(in: .whitespaces) ?? ""
    let draft = SessionDraft(
      name: given.isEmpty
        ? String((firstLine.isEmpty ? (path as NSString).lastPathComponent : firstLine).prefix(60))
        : given,
      initialPrompt: prompt, providerID: providerID, modelID: modelID, appearance: appearance,
      workingDirectoryPath: path, palette: appearancePalette.offered,
      coordination: coordinates ? .coordinator : nil)
    let create = CreateSession(
      repository: repository, agents: agents, ticketContext: readTicketContext,
      icons: iconStore, diagnostics: diagnostics)
    var withIcon = draft
    // As the sheet does: a session given no icon wears its project's.
    if appearance == nil {
      withIcon.projectIcon = await projectIcons.icon(inFolder: path)
    }
    let creation: SessionCreation
    do {
      creation = try await create(withIcon)
    } catch let rejected as SessionCreationRejected {
      throw CompanionCreationError.rejected(
        rejected.issues.map { $0.errorDescription ?? "\($0)" }.joined(separator: " "))
    }
    // Answered once the session is in the list, not once its agent runs (#697): a launch can
    // wait on the user's consent to hooks, a gateway, a terminal, and the phone gives up long
    // before. The launch goes on without the phone, and fails as it does for the Mac's sheet: on
    // the session itself, which the phone shows starting until then.
    let isFollowed = showCreated(creation, launching: start, tracked: false, follows: false)
    Task {
      await launchCreated(creation, launching: start, tracked: false, isFollowed: isFollowed)
    }
    return creation.session.id
  }
}

/// Why the companion's session was not created: the phone says the first two in its language;
/// the Mac's sheet already words a rejected draft, in the Mac's.
public enum CompanionCreationError: Error {
  case noAgent
  case folderMissing
  case rejected(String)
}
