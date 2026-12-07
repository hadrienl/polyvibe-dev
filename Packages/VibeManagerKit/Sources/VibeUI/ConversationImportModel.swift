import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The screen that offers to take up, in Polyvibe, the conversations started in Claude Code and
/// Codex (#693): first thing at a first launch, or from File › Import Conversations….
@MainActor
@Observable
public final class ConversationImportModel: Identifiable {
  public enum Phase: Equatable {
    case scanning
    case ready
    case converting
    case failed(String)
  }

  /// Whether a box ticks all its conversations, none, or some.
  public enum CheckState: Equatable {
    case on
    case off
    case mixed
  }

  public struct Folder: Identifiable, Equatable {
    public let path: String
    public let conversations: [ImportableConversation]
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
  }

  public let id = UUID()
  /// Offered at a first launch, rather than asked for from the menu.
  public let isFirstLaunch: Bool
  public private(set) var phase: Phase
  public private(set) var conversations: [ImportableConversation] = []
  public private(set) var selection: Set<String> = []
  @ObservationIgnored let agentName: (String) -> String

  init(isFirstLaunch: Bool, agentName: @escaping (String) -> String) {
    self.isFirstLaunch = isFirstLaunch
    self.agentName = agentName
    phase = .scanning
  }

  /// What the scan found. Every conversation is ticked, but one still open in a terminal: taken
  /// up here as well, it would go on in two places.
  func found(_ conversations: [ImportableConversation]) {
    self.conversations = conversations
    selection = Set(conversations.filter { !$0.isOpenElsewhere }.map(\.id))
    phase = .ready
  }

  func failed(_ message: String) { phase = .failed(message) }
  func converting() { phase = .converting }

  /// By folder, the one worked in last first; in each, the conversation written to last first.
  public var folders: [Folder] {
    let grouped = Dictionary(grouping: conversations, by: \.folderPath)
    return grouped.map { path, items in
      Folder(path: path, conversations: items.sorted { $0.lastActivity > $1.lastActivity })
    }
    .sorted {
      ($0.conversations.first?.lastActivity ?? .distantPast)
        > ($1.conversations.first?.lastActivity ?? .distantPast)
    }
  }

  public var selected: [ImportableConversation] {
    conversations.filter { selection.contains($0.id) }
  }

  public var selectedCount: Int { selected.count }

  public func isSelected(_ conversation: ImportableConversation) -> Bool {
    selection.contains(conversation.id)
  }

  public func toggle(_ conversation: ImportableConversation) {
    if selection.contains(conversation.id) {
      selection.remove(conversation.id)
    } else {
      selection.insert(conversation.id)
    }
  }

  public func state(of folder: Folder) -> CheckState {
    Self.state(of: folder.conversations.map(\.id), in: selection)
  }

  public func toggle(_ folder: Folder) {
    set(folder.conversations.map(\.id), selected: state(of: folder) != .on)
  }

  public var allState: CheckState {
    Self.state(of: conversations.map(\.id), in: selection)
  }

  public func toggleAll() {
    set(conversations.map(\.id), selected: allState != .on)
  }

  private func set(_ ids: [String], selected: Bool) {
    if selected { selection.formUnion(ids) } else { selection.subtract(ids) }
  }

  static func state(of ids: [String], in selection: Set<String>) -> CheckState {
    let count = ids.filter(selection.contains).count
    if count == 0 { return .off }
    return count == ids.count ? .on : .mixed
  }
}

extension AppModel {
  /// How far back conversations are looked for.
  static let conversationImportWindow: TimeInterval = 14 * 24 * 3600

  /// At a first launch: the conversations are looked for, and the screen shows only if there are
  /// some. The tour waits meanwhile, and starts once the screen is closed.
  func offerConversationImportAtFirstLaunch() {
    guard let scanner = conversationImportScanner else { return }
    isLookingForConversationsToImport = true
    let excluded = knownConversationIdentifiers
    let since = clock.now().addingTimeInterval(-Self.conversationImportWindow)
    Task {
      let found = await Task.detached {
        await scanner.conversations(since: since, excluding: excluded)
      }.value
      isLookingForConversationsToImport = false
      guard !found.isEmpty, conversationImport == nil else { return }
      let model = makeConversationImport(isFirstLaunch: true)
      model.found(found)
      conversationImport = model
    }
  }

  /// File › Import Conversations…: the screen opens at once, and fills once the scan is done.
  public func showConversationImport() {
    guard let scanner = conversationImportScanner, conversationImport == nil else { return }
    let model = makeConversationImport(isFirstLaunch: false)
    conversationImport = model
    let excluded = knownConversationIdentifiers
    let since = clock.now().addingTimeInterval(-Self.conversationImportWindow)
    Task {
      let found = await Task.detached {
        await scanner.conversations(since: since, excluding: excluded)
      }.value
      guard conversationImport === model else { return }
      model.found(found)
    }
  }

  public var canImportConversations: Bool { conversationImportScanner != nil && isLoaded }

  /// Makes a session of each conversation ticked, then closes the screen.
  public func convertConversations() async {
    guard let model = conversationImport, model.phase == .ready else { return }
    let chosen = model.selected
    guard !chosen.isEmpty else { return dismissConversationImport() }
    model.converting()
    do {
      try await ImportConversations(repository: repository)(chosen)
      await reload()
      conversationImport = nil
    } catch {
      model.failed(
        String(
          localized: "The sessions could not be saved: \(error.localizedDescription)",
          bundle: .module,
          comment: "Import of conversations, when storing the new sessions failed: the reason."))
    }
  }

  /// Skip, or Close: nothing is made, and the screen is not offered again by itself.
  public func dismissConversationImport() {
    conversationImport = nil
  }

  /// Every conversation a session holds or came from, archived sessions included.
  var knownConversationIdentifiers: Set<String> {
    let all: [WorkSession]
    if case .loaded(let loaded) = state { all = loaded } else { all = sessions }
    return all.reduce(into: Set<String>()) { $0.formUnion($1.conversationIdentifiers) }
  }

  private func makeConversationImport(isFirstLaunch: Bool) -> ConversationImportModel {
    ConversationImportModel(isFirstLaunch: isFirstLaunch) { [weak self] provider in
      self?.agentDescriptors.first { $0.id.rawValue == provider }?.displayName ?? provider
    }
  }
}
