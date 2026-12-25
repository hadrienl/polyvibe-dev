import AppKit
import Foundation
import VibeConversationUI
import VibeApplication
import VibeDomain
import VibePresentation

extension AppModelPlatform {
  /// The Mac's application (#492): AppKit's.
  @MainActor public static let mac = AppModelPlatform(
    activate: { NSApp?.activate() },
    presentError: { NSApp.presentError($0) },
    didBecomeActive: NSApplication.didBecomeActiveNotification,
    willResignActive: NSApplication.willResignActiveNotification,
    undoTextEditing: { redo in
      let responder = (NSApp.keyWindow ?? NSApp.mainWindow)?.firstResponder
      guard AppModel.isEditingText(responder) else { return false }
      let manager = responder?.undoManager
      if redo { manager?.redo() } else { manager?.undo() }
      return true
    },
    describeSymbol: { SymbolCatalog.systemDescription(of: $0) },
    makeIcons: { SessionIconLibrary(store: $0) },
    keyboardFocus: .appKit,
    quickOpenShowsTabs: true,
    isSymbolDrawable: { SymbolCatalog.isDrawable($0) },
    makeNotes: { store, fileLocation in
      NotesModel(store: store, fileLocation: fileLocation, opener: WorkspaceFileOpener())
    },
    lastAgentMessage: { $0.lastAgentMessage })
}

extension AppModel {
  /// Whether the keyboard is in a text being edited: a field's editor, the notes.
  static func isEditingText(_ responder: NSResponder?) -> Bool {
    responder is NSText
  }

  /// A drop on the session, from its terminal, its conversation or its row of the sidebar, or on
  /// one of its side terminals.
  func deliverDrop(
    _ providers: [NSItemProvider], to id: SessionID, target: SessionDropTarget = .session
  ) async {
    guard !announceRefusal(for: id, target: target) else { return }
    let (items, unreadable) = await DropReader.read(providers)
    await deliver(items, unreadable: unreadable, to: id, target: target)
  }
}

extension SessionInCreation {
  public var icon: NSImage? { iconData.flatMap(NSImage.init(data:)) }
}

extension AppModel {
  /// The library of avatars: the one in use, and those being made (#41, #154).
  public var avatars: AvatarLibraryModel? {
    get { avatarLibrary as? AvatarLibraryModel }
    set { avatarLibrary = newValue }
  }

  /// The project icons the badges draw, as images of AppKit.
  public var icons: SessionIconLibrary {
    iconLibrary as? SessionIconLibrary ?? Self.noIcons
  }

  /// Never read: the Mac's platform makes the library of AppKit's images.
  private static let noIcons = SessionIconLibrary()
}

extension NewSessionModel {
  /// The project icons the draft's badge draws, as images of AppKit.
  var icons: SessionIconLibrary? { iconLibrary as? SessionIconLibrary }
}

extension AppModel {
  /// The Mac's application model (#492): its platform, `.mac`, and, by default, the
  /// conversations as `VibeConversationUI` draws them. The parameters are those of the
  /// initialiser of `VibePresentation`, which takes the platform.
  public convenience init(
    repository: any SessionRepository,
    recovery: (any SessionStoreRecovery)? = nil,
    agents: (any AgentProviderResolving)? = nil,
    launcher: SessionLauncher? = nil,
    recentFolderStore: any RecentFolderStore = InMemoryRecentFolderStore(),
    layout: WorkspaceLayoutController = WorkspaceLayoutController(),
    permissions: PermissionsModel? = nil,
    runtimeRecorder: SessionRuntimeRecorder? = nil,
    terminalHost: (any TerminalHosting)? = nil,
    processes: any ProcessLivenessProbe = SystemProcessLivenessProbe(),
    clock: any SessionClock = SystemSessionClock(),
    gitReader: ReadSessionGit? = nil,
    closePreferences: any SessionClosePreferences = InMemorySessionClosePreferences(),
    notesStore: any SessionNotesStore = NoSessionNotes(),
    notesFileLocation: (@Sendable (SessionID) -> URL)? = nil,
    quitPreferences: any QuitPreferences = InMemoryQuitPreferences(),
    templateRepository: any PromptTemplateRepository = InMemoryPromptTemplateRepository(),
    templateExchange: (any PromptTemplateExchangeFormat)? = nil,
    usage: UsageModel? = nil,
    activityTracker: TrackAgentActivity? = nil,
    hookConsents: any AgentHookConsentStore = InMemoryAgentHookConsentStore(),
    answerRequest: AnswerAgentRequest? = nil,
    requestPreferences: any RequestPreferences = InMemoryRequestPreferences(),
    agentUpdatePreferences: any AgentUpdatePreferences = InMemoryAgentUpdatePreferences(),
    approvalPreferences: any AgentApprovalPreferences = InMemoryAgentApprovalPreferences(),
    browser: (any WebBrowsing)? = nil,
    terminals: SessionTerminals? = nil,
    ticketContext: ReadTicketContext? = nil,
    ticketResolvers: any TicketResolverRepository = InMemoryTicketResolverRepository(),
    ticketTitlePreferences: any TicketTitlePreferences = InMemoryTicketTitlePreferences(),
    diagnostics: Diagnostics = .disabled,
    collectDiagnostics: (@MainActor (AppModel) async -> DiagnosticSnapshot)? = nil,
    conversations: ConversationWorkspace = ConversationWorkspace(),
    archiveDiagnostics: @escaping @Sendable ([DiagnosticFile], Date) -> Data = { _, _ in Data() },
    journal: SessionJournalModel? = nil,
    folderLabels: any FolderLabelStore = InMemoryFolderLabelStore(),
    projectIcons: any ProjectIconFinding = NoProjectIcons(),
    iconStore: any SessionIconStore = InMemorySessionIconStore(),
    dropStore: (any SessionDropStore)? = nil,
    appearancePalette: any SessionAppearancePaletteStore = InMemorySessionAppearancePaletteStore(),
    coordination: CoordinationModel = CoordinationModel(),
    worktrees: WorktreesModel = WorktreesModel(),
    conversationHandover: (any ConversationHandoverExporting)? = nil,
    askAside: AskAside? = nil,
    asidePreferences: any AsidePreferences = InMemoryAsidePreferences(),
    beep: @escaping @MainActor () -> Void = {}
  ) {
    self.init(
      repository: repository, recovery: recovery, agents: agents, launcher: launcher,
      recentFolderStore: recentFolderStore, layout: layout, permissions: permissions,
      runtimeRecorder: runtimeRecorder, terminalHost: terminalHost, processes: processes,
      clock: clock, gitReader: gitReader, closePreferences: closePreferences,
      notesStore: notesStore, notesFileLocation: notesFileLocation,
      quitPreferences: quitPreferences, templateRepository: templateRepository,
      templateExchange: templateExchange, usage: usage, activityTracker: activityTracker,
      hookConsents: hookConsents, answerRequest: answerRequest,
      requestPreferences: requestPreferences, agentUpdatePreferences: agentUpdatePreferences,
      approvalPreferences: approvalPreferences, browser: browser, terminals: terminals,
      ticketContext: ticketContext, ticketResolvers: ticketResolvers,
      ticketTitlePreferences: ticketTitlePreferences, diagnostics: diagnostics,
      collectDiagnostics: collectDiagnostics, conversations: conversations,
      archiveDiagnostics: archiveDiagnostics, journal: journal, folderLabels: folderLabels,
      projectIcons: projectIcons, iconStore: iconStore, dropStore: dropStore,
      appearancePalette: appearancePalette, coordination: coordination, worktrees: worktrees,
      conversationHandover: conversationHandover, askAside: askAside,
      asidePreferences: asidePreferences, beep: beep, platform: .mac)
  }
}
