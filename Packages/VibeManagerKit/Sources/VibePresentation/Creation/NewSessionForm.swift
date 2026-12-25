import Foundation
import VibeApplication
import VibeDomain

/// The new session's draft as the window of Windows and Linux draws it (#497): what the Mac's
/// `NewSessionDraftView` shows, read from the same `NewSessionModel` as one value. The commands
/// are the model's own.
public struct NewSessionForm: Equatable {
  /// A choice of a menu; `id` is `nil` for "none of them".
  public struct Choice: Equatable, Identifiable {
    public let id: String?
    public let title: String
  }

  public struct Folder: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let location: String
    public let isSelected: Bool
    /// "Not Found": deleted, or on a volume unplugged for now.
    public let missing: String?
  }

  public struct Agent: Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Its state and, when it cannot run, its remedy; else what it asks for once launched.
    public let detail: String
    public let isUsable: Bool
    public let isSelected: Bool
    public let installTitle: String?
    public let installationPage: URL?
    public let signInTitle: String?
    public let signInCommand: String?
    /// Offered for a command that cannot run: the user picks its program (#880).
    public let chooseTitle: String?
  }

  public struct TemplateField: Equatable, Identifiable {
    public let id: String
    public let label: String
    public let help: String
    public let value: String
    public let isMultiline: Bool
    public let isMissing: Bool
    public let issues: [String]
  }

  public struct Rendered: Equatable {
    public let caption: String
    public let text: String
  }

  public let id: ObjectIdentifier
  public let name: String
  public let namePlaceholder: String
  public let nameIssues: [String]

  public let templates: [Choice]
  public let selectedTemplate: String?
  public let templateHelp: String
  public let isTemplateStale: Bool
  public let templateFields: [TemplateField]

  public let folder: String
  public let folders: [Folder]
  /// "Show 4 More", or "Show Fewer"; `nil` when every recent folder is shown.
  public let moreFolders: String?
  public let folderHelp: String?
  public let folderIssues: [String]

  public let agents: [Agent]
  /// Said in place of the list while it is empty.
  public let agentsNotice: String?
  public let isLoadingAgents: Bool
  public let agentIssues: [String]

  public let models: [Choice]
  public let selectedModel: String?
  public let modelHelp: String
  public let modelIssues: [String]
  /// Empty: the agent's effort is not set from here, and the field is not shown.
  public let efforts: [Choice]
  public let selectedEffort: String?

  public let ticket: String
  public let themes: [Choice]
  public let selectedTheme: String?

  public let offersCoordination: Bool
  public let isCoordinator: Bool

  public let prompt: String
  /// The template filled in, shown in place of the prompt's field.
  public let rendered: Rendered?
  public let promptIssues: [String]
  public let attachments: [URL]
  static let visibleSuggestions = 6
  /// The commands matching what is typed, six at most, the selected one among them.
  public let suggestions: [AgentCommandMatch]
  public let selectedSuggestion: String?

  /// Where and with what: `app · Claude Code`.
  public let summary: String?
  /// What Send waits for, the problems of the last try, or what an empty prompt means.
  public let status: String?
  public let statusTone: SettingsRow.Tone
  public let canSubmit: Bool
  /// On its way while another session is made: nothing more is changed in it.
  public let isSubmitting: Bool

  @MainActor
  public init(_ model: NewSessionModel, themes library: ConversationThemesModel) {
    let draft = model.draft
    id = model.draftID
    name = draft.name
    namePlaceholder = model.placeholderName
    nameIssues = Self.sentences(model.issues(for: .name) + model.issues(for: .appearance))

    templates =
      [Choice(id: nil, title: CreationWording.noTemplate)]
      + model.templates.map { Choice(id: $0.id.description, title: $0.trimmedName) }
    selectedTemplate = model.selectedTemplateID?.description
    templateHelp =
      model.templates.isEmpty ? CreationWording.noTemplateYet : CreationWording.templateHelp
    isTemplateStale = model.isTemplateStale
    templateFields = (draft.templateFill?.template.fields ?? []).map { field in
      let value = model.value(for: field.name)
      return TemplateField(
        id: field.name, label: field.label, help: field.help ?? "", value: value,
        isMultiline: field.isMultiline,
        isMissing: field.isRequired
          && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        issues: Self.sentences(model.issues(forTemplateField: field.name)))
    }

    folder = draft.workingDirectoryPath ?? ""
    folders = model.shownRecentFolders.map { option in
      Folder(
        id: option.id, name: option.name, location: option.location,
        isSelected: model.isSelected(option),
        missing: option.availability == .missing ? CreationWording.folderNotFound : nil)
    }
    moreFolders =
      model.hiddenRecentFolderCount == 0
      ? nil
      : model.isShowingMoreFolders
        ? CreationWording.showFewer : CreationWording.showMore(model.hiddenRecentFolderCount)
    let notices = [model.preselectionNotice, model.protectedLocationNotice].compactMap { $0 }
    folderHelp =
      !notices.isEmpty
      ? notices.joined(separator: " ")
      : model.folderComesFromTemplate ? CreationWording.folderFromTemplate : nil
    folderIssues = Self.sentences(model.issues(for: .workingDirectory))

    agents = model.agents.map { Self.agent($0, selected: draft.providerID) }
    agentsNotice =
      !model.agents.isEmpty
      ? nil : model.isLoadingAgents ? CreationWording.lookingForAgents : CreationWording.noAgent
    isLoadingAgents = model.isLoadingAgents
    agentIssues = Self.sentences(model.issues(for: .agent))

    models = Self.models(model.models)
    selectedModel = draft.modelID
    modelHelp = CreationWording.modelHelp(isEmpty: model.models.isEmpty)
    modelIssues = Self.sentences(model.issues(for: .model))
    efforts =
      model.effortLevels.isEmpty
      ? []
      : [Choice(id: nil, title: EffortWording.name(of: nil))]
        + model.effortLevels.map { Choice(id: $0, title: EffortWording.name(of: $0)) }
    selectedEffort = draft.effort

    ticket = draft.ticketText
    themes =
      [Choice(id: nil, title: CreationWording.followSettings)]
      + library.offered.map { Choice(id: $0.id, title: SettingsForm.themeName($0).string) }
    selectedTheme = draft.conversationTheme

    offersCoordination = model.canCoordinate || model.isCoordinator
    isCoordinator = model.isCoordinator

    prompt = draft.initialPrompt
    if let fill = draft.templateFill, let text = model.renderedPrompt {
      rendered = Rendered(
        caption: CreationWording.rendered(
          size: PromptSize.label(text.byteCount),
          limit: PromptSize.label(AgentPromptLimits.argumentByteLimit),
          template: fill.template.trimmedName, revision: String(fill.template.revision)),
        text: text.editableText)
    } else {
      rendered = nil
    }
    promptIssues = Self.sentences(model.issues(for: .initialPrompt))
    attachments = draft.attachments
    let commands = model.commands
    let matches = commands.isShowing && rendered == nil ? commands.suggestions ?? [] : []
    // A window around the selection: the list is above the prompt, which stays on screen.
    let first = max(
      0,
      min(
        commands.selectedIndex - Self.visibleSuggestions / 2,
        matches.count - Self.visibleSuggestions))
    suggestions = Array(matches.dropFirst(first).prefix(Self.visibleSuggestions))
    selectedSuggestion =
      matches.indices.contains(commands.selectedIndex) ? matches[commands.selectedIndex].id : nil

    let folderName = draft.resolvedWorkingDirectoryPath.map(LocalPath.name(of:))
    let parts = [folderName, model.selectedAgent?.name].compactMap { $0 }
    summary = parts.isEmpty ? nil : parts.joined(separator: " · ")
    if let missing = model.missingRequirement {
      status = missing
      statusTone = .warning
    } else if model.hasSubmitted, !model.issues.isEmpty {
      status = CreationWording.problems(model.issues.count)
      statusTone = .warning
    } else {
      status = draft.trimmedPrompt.isEmpty ? CreationWording.emptyPrompt : nil
      statusTone = .normal
    }
    canSubmit = model.canSubmit
    isSubmitting = model.isSubmitting
  }

  /// A problem and its remedy, in one sentence: an error without a way out is a dead end.
  static func sentences(_ issues: [SessionDraftIssue]) -> [String] {
    issues.map { "\($0.message) \($0.remedy)" }
  }

  static func models(_ models: [AgentModel]) -> [Choice] {
    [Choice(id: nil, title: CreationWording.defaultModel)]
      + models.map { Choice(id: $0.id, title: $0.displayName) }
  }

  /// An agent of a list the user picks from, here as in the switch of agent.
  static func agent(_ agent: AgentOption, selected: String?) -> Agent {
    let detail =
      !agent.isUsable
      ? unusable(agent)
      : agent.warnsBeforeLaunch ? CreationWording.signsInItself : agent.status
    return Agent(
      id: agent.id.rawValue, name: agent.name, detail: detail, isUsable: agent.isUsable,
      isSelected: agent.id.rawValue == selected,
      installTitle: agent.installationPage.map { _ in
        CreationWording.install(agent.name, updates: agent.installationPageUpdates)
      },
      installationPage: agent.installationPage,
      signInTitle: agent.signInCommand.map(CreationWording.copy),
      signInCommand: agent.signInCommand,
      chooseTitle: agent.isUsable || agent.availability.diagnostic.search == nil
        ? nil : AgentSearchWording.chooseProgram)
  }

  /// What is wrong, why, what to do, and how far the search went (#880). Of several copies that
  /// failed, the first: the page of the settings lists them all.
  private static func unusable(_ agent: AgentOption) -> String {
    let diagnostic = agent.availability.diagnostic
    let folders = diagnostic.search?.folders.count ?? 0
    let looked =
      diagnostic.state == .notFound && folders > 0
      ? AgentSearchWording.folders(folders, agent: agent.name) : ""
    let reasons = Array(diagnostic.explanations.prefix(1))
    return ([agent.status] + reasons + [agent.remedy, looked]).filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}

extension AppModel {
  /// Create & Launch, or Add to To Do (`launching: false`): the draft's own checks first, with the
  /// draft still there to show what they refuse; the rest goes on with the session's placeholder
  /// on screen, as on the Mac.
  public func sendNewSession(launching: Bool) {
    guard let draft = newSessionModel, draft.canSubmit else {
      beep()
      return
    }
    // Before any hop: what is sent is the agent on screen at the click (#534).
    draft.holdAgentForSending()
    Task {
      guard await !draft.refusesBeforeCreating(), newSessionModel === draft else { return }
      submitNewSession(launching: launching)
    }
  }

  /// Escape in the draft, or its Discard button, where there is no `UndoManager` to bring it back
  /// (#492): the draft goes, and the session underneath comes back with the keyboard.
  public func discardNewSessionDraft() {
    guard isPresentingNewSession, let draft = newSessionModel, !draft.isSubmitting else { return }
    cancelNewSession()
    _ = focusSession()
  }
}
