import Foundation
import VibeApplication
import VibeDomain

/// What the history of a session's agents says (#575), in words: the menu's lines, and what
/// VoiceOver reads of each. Every agent the session had, newest first: each switch, the failed
/// ones included, then where it started.
@MainActor
package struct AgentHistoryPresentation: Equatable {
  package struct Entry: Equatable, Identifiable {
    package enum ID: Hashable {
      case change(AgentChange.ID)
      case start
    }

    package let id: ID
    /// "Codex · gpt-6.1 → Claude Code · Opus 5.5", "→ Opus 5.5 failed", "Started with …".
    package let title: String
    /// When, and what was handed over, or why it failed.
    package let detail: String
    package let failed: Bool
    package let spoken: String
  }

  package let entries: [Entry]
  /// Whether the session ever switched, or tried to: its start alone is no history.
  package let hasChanges: Bool

  package init(session: WorkSession, names: AgentLabels) {
    var entries = session.agentHistory.reversed().map { Self.entry($0, names: names) }
    // The agent that first ran: the one the first real switch left, or the current one. A switch
    // made before the session ever ran does not count — the agent it left never started.
    let first = session.agentHistory.first(where: \.leftAgentThatRan)?.previous ?? session.agent
    if let first, let start = session.startedAt {
      let label = names.label(first)
      entries.append(
        Entry(
          id: .start,
          title: String(
            localized: "Started with \(label)", bundle: .module,
            comment: "The agent a session first ran: its name, and its model."),
          detail: Self.shown(start),
          failed: false,
          spoken: String(
            localized: "\(Self.spoken(start)), started with \(label)", bundle: .module,
            comment: "What VoiceOver says of a session's start: a date, then its first agent.")))
    }
    self.entries = entries
    hasChanges = !session.agentHistory.isEmpty
  }

  private static func entry(_ change: AgentChange, names: AgentLabels) -> Entry {
    let from = side(change.previous, of: change, names: names)
    let to = side(change.next, of: change, names: names)
    switch change.outcome {
    case .completed:
      let handover = handover(change.handover)
      return Entry(
        id: .change(change.id),
        title: "\(from) → \(to)",
        detail: "\(shown(change.date)) · \(handover)",
        failed: false,
        spoken: String(
          localized:
            "\(spoken(change.date)), switched from \(from) to \(to), \(handover)",
          bundle: .module,
          comment:
            "What VoiceOver says of an agent switch: a date, the agent left, the agent taken, and what was handed over."
        ))
    case .failed(let reason):
      return Entry(
        id: .change(change.id),
        title: String(
          localized: "→ \(to) failed", bundle: .module,
          comment: "A switch to this agent that failed."),
        detail: reason.isEmpty ? shown(change.date) : "\(shown(change.date)) · \(reason)",
        failed: true,
        spoken: String(
          localized: "\(spoken(change.date)), switch to \(to) failed. \(reason)",
          bundle: .module,
          comment: "What VoiceOver says of a failed agent switch: a date, the agent, and why."))
    }
  }

  /// One side of a switch. Between two models of the same agent, a side without a model of its
  /// own is the agent's default model, said so: "Claude Code · Opus 5.5 → Claude Code" would not
  /// say that a model was changed at all.
  private static func side(
    _ agent: SessionAgentConfiguration, of change: AgentChange, names: AgentLabels
  ) -> String {
    guard !change.changesProvider, agent.modelID == nil else { return names.label(agent) }
    let defaultModel = String(localized: "Default model of the agent", bundle: .module)
    return "\(names.name(of: agent.providerID)) · \(defaultModel)"
  }

  /// The state of the session's agent: its process's own when it has one — running, starting,
  /// stopped, failed — and otherwise whether it can be resumed. A running agent is never said to
  /// be ready to resume: the status bar has no other word that it runs.
  package static func state(
    of status: TerminalPaneModel.Status?, resolution: SessionAgentResolution?
  ) -> String {
    status?.label ?? state(of: resolution)
  }

  /// Whether the agent can be resumed, or why not.
  package static func state(of resolution: SessionAgentResolution?) -> String {
    switch resolution {
    case .ready:
      return String(localized: "Ready to resume.", bundle: .module)
    case .unavailable(let diagnostic):
      return diagnostic.summary
    case .unknownProvider(let providerID):
      return String(
        localized: "The provider \(providerID) is not installed in this build.", bundle: .module,
        comment: "An agent's identifier: claude-code, codex.")
    case .unassigned:
      return String(localized: "This session was stored without an agent.", bundle: .module)
    case .none:
      return String(localized: "Detection has not answered yet.", bundle: .module)
    }
  }

  package static func handover(_ handover: AgentChange.Handover) -> String {
    switch handover {
    case .resumedConversation:
      return String(
        localized: "same conversation", bundle: .module,
        comment: "What an agent switch handed over: the conversation was resumed.")
    case .conversationHistory:
      return String(localized: "conversation history", bundle: .module)
    case .summary(let bytes, _, let wasEdited):
      let size = Self.size(bytes)
      return wasEdited
        ? String(
          localized: "edited summary, \(size)", bundle: .module,
          comment: "What an agent switch handed over: a size, “1.2 KiB”.")
        : String(
          localized: "summary, \(size)", bundle: .module,
          comment: "What an agent switch handed over: a size, “1.2 KiB”.")
    case .initialPrompt:
      return String(
        localized: "initial prompt", bundle: .module,
        comment: "What an agent switch handed over.")
    case .nothing:
      return String(
        localized: "nothing handed over", bundle: .module,
        comment: "What an agent switch handed over.")
    }
  }

  private static func shown(_ date: Date) -> String {
    date.interfaceText(date: .abbreviated, time: .shortened)
  }

  private static func spoken(_ date: Date) -> String {
    date.interfaceText(date: .long, time: .shortened)
  }

  /// The size of what was handed over: “1.2 KiB”.
  package static func size(_ bytes: Int) -> String {
    guard bytes >= 1_024 else { return String(localized: "\(bytes) bytes", bundle: .module) }
    let kibibytes = (Double(bytes) / 1_024).formatted(
      .number.precision(.fractionLength(1)).grouping(.never).locale(.interface))
    return String(
      localized: "\(kibibytes) KiB", bundle: .module, comment: "A size in kibibytes: “1.5 KiB”.")
  }
}

/// What the agent's menu shows (#575), in words and symbols: what `AgentMenu` draws, and what a
/// test reads without opening anything.
package struct AgentMenuContent: Equatable {
  /// The agent the session runs: its logo, “Claude Code · Opus 5.5”, and its state.
  package struct Current: Equatable {
    package let title: String
    package let state: String
    package let symbolName: String
  }

  /// One agent of “Switch To”: its logo, its name, and its models.
  package struct Section: Equatable {
    package let name: String
    package let symbolName: String
    package let choices: [Choice]
  }

  package struct Choice: Equatable {
    package let title: String
    package let isCurrent: Bool
    package let target: AgentTarget
  }

  package let current: Current
  /// Newest first; empty when the session never switched.
  package let history: [AgentHistoryPresentation.Entry]
  package let canSwitch: Bool
  package let sections: [Section]

  /// The logo of an agent this build does not know.
  package static let unknownAgentSymbol = "cpu"

  @MainActor
  package init(
    session: WorkSession, names: AgentLabels, choices: AgentSwitchChoices?, state: String,
    canSwitch: Bool
  ) {
    let history = AgentHistoryPresentation(session: session, names: names)
    current = Current(
      title: session.agent.map { names.label($0) }
        ?? String(localized: "No agent recorded", bundle: .module),
      state: Self.withoutFinalStop(state),
      symbolName: session.agent.flatMap { choices?.agent($0.providerID)?.descriptor.symbolName }
        ?? Self.unknownAgentSymbol)
    self.history = history.hasChanges ? history.entries : []
    self.canSwitch = canSwitch
    sections = (choices?.offered ?? []).map { agent in
      Section(
        name: agent.name, symbolName: agent.descriptor.symbolName,
        choices: (choices?.choices(for: agent, current: session.agent) ?? []).map { choice in
          Choice(
            title: choice.modelName
              ?? String(localized: "Default model of the agent", bundle: .module),
            isCurrent: choice.isCurrent, target: choice.target)
        })
    }
  }

  /// “Ready to resume”: a subtitle is no sentence, and ends without a stop. An ellipsis is kept.
  package static func withoutFinalStop(_ text: String) -> String {
    guard text.hasSuffix("."), !text.hasSuffix("..") else { return text }
    return String(text.dropLast())
  }
}
