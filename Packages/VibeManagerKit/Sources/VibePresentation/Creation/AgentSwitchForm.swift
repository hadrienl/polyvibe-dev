import Foundation
import VibeApplication
import VibeDomain

/// The switch of agent as the window of Windows and Linux draws it (#497): the Mac's
/// `AgentSwitchSheet`, read from the same `AgentSwitchModel` as one value.
public struct AgentSwitchForm: Equatable {
  public let sessionID: SessionID
  public let title: String
  public let current: String
  public let agents: [NewSessionForm.Agent]
  public let agentsNotice: String?
  public let isLoadingAgents: Bool
  public let models: [NewSessionForm.Choice]
  public let selectedModel: String?
  public let stopWarning: String?
  public let continuity: String
  /// What the new agent starts from, when there is a choice.
  public let contexts: [NewSessionForm.Choice]
  public let selectedContext: String?
  /// Offered in place of the choice, to an agent that takes no prompt.
  public let retryTitle: String?
  public let retriesResume: Bool
  public let summary: Summary?
  public let confirmTitle: String
  public let canSwitch: Bool
  public let accessibilityLabel: String

  public struct Summary: Equatable {
    public let title: String
    public let text: String
    public let size: String
    public let isTooLong: Bool
    public let isEdited: Bool
    public let notes: [String]
  }

  @MainActor
  public init(_ model: AgentSwitchModel) {
    sessionID = model.sessionID
    title = AgentSwitchWording.title(model.sessionName)
    current =
      model.stopsRunningAgent
      ? AgentSwitchWording.running(model.currentLabel) : model.currentLabel
    agents = model.agents.map { NewSessionForm.agent($0, selected: model.providerID) }
    agentsNotice =
      !model.agents.isEmpty
      ? nil : model.isLoadingAgents ? CreationWording.lookingForAgents : CreationWording.noAgent
    isLoadingAgents = model.isLoadingAgents
    var models = NewSessionForm.models(model.models)
    // The model the session runs stays choosable even when the catalogue no longer lists it.
    if let id = model.modelID, !models.contains(where: { $0.id == id }) {
      models.append(NewSessionForm.Choice(id: id, title: id))
    }
    self.models = models
    selectedModel = model.modelID
    stopWarning = model.stopWarning
    continuity = model.continuityNotice
    contexts =
      model.offersContextChoice
      ? model.contextChoices.map {
        NewSessionForm.Choice(id: Self.id(of: $0), title: AgentSwitchWording.name(of: $0))
      } : []
    selectedContext = Self.id(of: model.contextChoice)
    retryTitle =
      !model.offersContextChoice && model.offersResumeRetry ? AgentSwitchWording.retry : nil
    retriesResume = model.retriesFailedResume
    if model.handover == .summary {
      let overflow = model.summaryOverflow
      var notes: [String] = []
      if overflow > 0 {
        notes.append(AgentSwitchWording.overflow(AgentHistoryPresentation.size(overflow)))
      } else if model.generatedSummary?.isTruncated == true, !model.isSummaryEdited {
        notes.append(AgentSwitchWording.shortened)
      }
      if let leftOut = model.leftOutNotes, !model.isSummaryEdited { notes.append(leftOut) }
      summary = Summary(
        title: AgentSwitchWording.summary(model.targetName), text: model.summaryText,
        size: AgentSwitchWording.size(
          AgentHistoryPresentation.size(model.summaryByteCount),
          of: AgentHistoryPresentation.size(AgentPromptLimits.argumentByteLimit)),
        isTooLong: overflow > 0, isEdited: model.isSummaryEdited, notes: notes)
    } else {
      summary = nil
    }
    confirmTitle = model.confirmTitle
    canSwitch = model.canSwitch
    accessibilityLabel = model.accessibilityDescription
  }

  private static func id(of choice: AgentSwitchModel.ContextChoice) -> String {
    switch choice {
    case .resume: "resume"
    case .history: "history"
    case .summary: "summary"
    }
  }

  /// The choice a menu's identifier stands for.
  public static func context(_ id: String?) -> AgentSwitchModel.ContextChoice? {
    switch id {
    case "resume": .resume
    case "history": .history
    case "summary": .summary
    default: nil
    }
  }
}

/// A switch or an action that did not happen, over the session (#497): what the Mac's toasts say.
public struct FailureNotice: Equatable {
  public enum Kind: Equatable {
    case switchAgent, action
    /// The new agent stopped at once: the way back to the one before.
    case switchBack(SessionID)
  }

  public let kind: Kind
  public let text: String?
  public let retryTitle: String
  public let dismissTitle: String?

  @MainActor
  public init?(_ model: AppModel) {
    if let failure = model.switchFailure {
      kind = .switchAgent
      text = [failure.message, failure.suggestion].compactMap { $0 }.joined(separator: " ")
      retryTitle = SidebarWording.switchAgent
      dismissTitle = AgentSwitchWording.dismiss
    } else if let failure = model.actionFailure {
      kind = .action
      text = failure.message
      retryTitle = AgentSwitchWording.tryAgain
      dismissTitle = AgentSwitchWording.dismiss
    } else if let session = model.selectedSession, let offer = model.switchBackOffers[session.id],
      model.canSwitchAgent(session)
    {
      kind = .switchBack(session.id)
      // The conversation says why the agent stopped, as on the Mac.
      text = nil
      retryTitle = AgentSwitchWording.switchBack(offer.label)
      dismissTitle = nil
    } else {
      return nil
    }
  }
}

extension AppModel {
  public func retry(_ notice: FailureNotice) {
    switch notice.kind {
    case .switchAgent:
      guard let failure = switchFailure, let id = failure.sessionID else { return }
      beginAgentSwitch(id, preselected: failure.switchTarget)
      dismissSwitchFailure()
    case .action: Task { await retryActionFailure() }
    case .switchBack(let id): switchBack(id)
    }
  }

  public func dismiss(_ notice: FailureNotice) {
    switch notice.kind {
    case .switchAgent: dismissSwitchFailure()
    case .action: dismissActionFailure()
    case .switchBack: break
    }
  }
}
