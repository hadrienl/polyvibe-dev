import Foundation
import Observation
import VibeApplication
import VibeDomain

/// What the Mac shows under a session and in the popovers of its status bar, for Windows and Linux
/// (#498): the agent with its state and its history (#575), the reasoning effort (#411), the
/// session's usage with its context, its quota and its child sessions (#574, #599, #606), and a
/// folder's usage (#673).
///
/// It reads `AppModel` and `UsageModel` and keeps no copy of them: values the views draw, and the
/// commands they run. What the right column of the Mac no longer shows — the list of Git changes,
/// the activity, the reorderable sections, the coordination pane (#572, #574, #578) — is not here
/// either.
@MainActor
@Observable
public final class SessionInspector {
  public let model: AppModel
  /// The sections unfolded in the popover on screen.
  private var expanded: Set<String> = []
  /// The session whose transcripts are read, while it is on screen.
  @ObservationIgnored private var watched: SessionID?
  @ObservationIgnored private var quotaWatch: UUID?
  @ObservationIgnored private var effortKey: EffortKey?
  @ObservationIgnored private var choicesKey: ChoicesKey?
  @ObservationIgnored private var folderSessions: [WorkSession] = []
  @ObservationIgnored private var isFollowing = false
  private let now: @MainActor () -> Date

  private struct EffortKey: Equatable {
    let id: SessionID
    let agent: SessionAgentConfiguration?
    let isRunning: Bool
  }

  /// When the agents to switch to are read again. As the menu opens too, as on the
  /// Mac, but for the next time: an agent writes its list of models once it runs, or during a turn.
  private struct ChoicesKey: Equatable {
    let effort: EffortKey
    let isWorking: Bool
  }

  public init(model: AppModel, now: @escaping @MainActor () -> Date = { Date() }) {
    self.model = model
    self.now = now
  }

  /// The session on screen; none under a new session's draft.
  private var session: WorkSession? {
    model.isPresentingNewSession ? nil : model.selectedSession
  }

  // MARK: - Following the selection

  /// Reads the transcripts of the session on screen and its agent's effort, from now on, as the
  /// Mac's status bar does while it is shown.
  public func follow() {
    guard !isFollowing else { return }
    isFollowing = true
    track()
  }

  private func track() {
    let (choices, folder, sessions) = withObservationTracking {
      (
        session.map { session in
          ChoicesKey(
            effort: EffortKey(
              id: session.id, agent: session.agent,
              isRunning: model.launcher?.isRunning(session.id) ?? false),
            isWorking: isWorking(session.id))
        },
        model.usage?.presentedFolder, model.usage?.presentedFolder == nil ? [] : model.sessions
      )
    } onChange: { [weak self] in
      // Called as the change begins: read again once it is made.
      Task { @MainActor in self?.track() }
    }
    let shown = choices?.effort
    if shown?.id != watched {
      if let watched { model.usage?.stopWatching(watched) }
      watched = shown?.id
      if let watched { model.usage?.startWatching(watched) }
    }
    if shown != effortKey {
      effortKey = shown
      if let shown { Task { [model] in await model.refreshEffort(of: shown.id) } }
    }
    if choices != choicesKey {
      choicesKey = choices
      if choices != nil { Task { [model] in await model.refreshAgentChoices() } }
    }
    // A folder's usage follows its sessions while its popover is open.
    if folder != nil, !folderSessions.isEmpty, folderSessions != sessions {
      model.usage?.folderSessionsChanged()
    }
    folderSessions = sessions
  }

  // MARK: - The status bar

  public var statusBar: InspectorStatusBar? {
    guard let session else { return nil }
    return InspectorStatusBar(
      sessionID: session.id, agent: agentMenu(of: session), effort: effortMenu(of: session),
      usage: usageButton(of: session), state: state(of: session), process: process(of: session))
  }

  private func state(of session: WorkSession) -> String? {
    guard let status = model.pane(for: session.id)?.status, status != .running else { return nil }
    return status.label
  }

  private func process(of session: WorkSession) -> InspectorStatusBar.Process {
    if model.canClose(session) {
      return InspectorStatusBar.Process(
        command: .close,
        title: String(
          localized: "Close Session…", bundle: .module,
          comment: "Stops a session's agent, asking first when it is at work."), isEnabled: true)
    }
    return InspectorStatusBar.Process(
      command: .restart,
      title: String(
        localized: "Restart", bundle: .module, comment: "Starts the terminal's process again."),
      isEnabled: model.canRestart(session))
  }

  public func run(_ command: InspectorStatusBar.Process.Command, for id: SessionID) {
    let model = model
    switch command {
    case .close: Task { await model.requestClose(id) }
    case .restart: Task { await model.restart(id) }
    }
  }

  /// The agent, its state, every agent the session had, then the agents and models to switch to
  /// (#901), as the Mac's `AgentMenu`: one of them opens the switch set on it, which says what it
  /// will do — stop the agent that runs, go on with its conversation — before it is done.
  private func agentMenu(of session: WorkSession) -> InspectorStatusBar.Menu {
    let names = model.agentLabels
    guard let agent = session.agent else {
      let none = String(localized: "No agent recorded", bundle: .module)
      return InspectorStatusBar.Menu(
        title: none, shortTitle: none,
        help: String(localized: "This session was stored without an agent.", bundle: .module),
        items: [], isEnabled: false)
    }
    let label = names.label(agent)
    let state = AgentHistoryPresentation.state(
      of: model.pane(for: session.id)?.status, resolution: model.resolution(forID: session.id))
    var items = [
      InspectorMenuItem(label, .text),
      InspectorMenuItem(AgentMenuContent.withoutFinalStop(state), .text),
    ]
    let history = AgentHistoryPresentation(session: session, names: names)
    if history.hasChanges {
      items.append(.separator)
      items += history.entries.map { entry in
        InspectorMenuItem(
          (entry.failed ? "⚠︎ " : "") + entry.title + " — " + entry.detail, .text)
      }
    }
    items.append(.separator)
    items += switchItems(of: session, state: state)
    return InspectorStatusBar.Menu(
      title: label, shortTitle: names.model(of: agent) ?? names.name(of: agent.providerID),
      help: String(
        localized: "Agent: \(label)", bundle: .module,
        comment: "Help of the status bar's menu of the agent: its name and model."),
      items: items, isEnabled: true)
  }

  /// “Switch To”, or why nothing can be switched to now.
  private func switchItems(of session: WorkSession, state: String) -> [InspectorMenuItem] {
    guard model.canSwitchAgent(session) else {
      let reason =
        session.status == .archived
        ? String(
          localized: "An archived session's agent cannot be switched.", bundle: .module,
          comment:
            "A line of the status bar's menu of the agent, in place of the agents to switch to.")
        : String(
          localized:
            "It can be switched once the session is done restarting, closing or being restored.",
          bundle: .module,
          comment:
            "A line of the status bar's menu of the agent, in place of the agents to switch to: it is the agent."
        )
      return [InspectorMenuItem(reason, .text)]
    }
    let content = AgentMenuContent(
      session: session, names: model.agentLabels, choices: model.agentChoices, state: state,
      canSwitch: true)
    var items: [InspectorMenuItem] = []
    for section in content.sections {
      if !items.isEmpty { items.append(.separator) }
      items.append(InspectorMenuItem(section.name, .text))
      items += section.choices.map { choice in
        // The one it runs is no switch.
        choice.isCurrent
          ? InspectorMenuItem("✓ " + choice.title, .text)
          : InspectorMenuItem(choice.title, .switchAgent(choice.target))
      }
    }
    // Its default model alone is on offer: said, rather than left to be guessed.
    if let agent = session.agent.flatMap({ model.agentChoices?.agent($0.providerID) }),
      agent.availability.isUsable, agent.models.isEmpty
    {
      items.append(.separator)
      items.append(
        InspectorMenuItem(
          String(
            localized: "\(agent.name) has not listed its models yet.", bundle: .module,
            comment:
              "A line of the status bar's menu of the agent: the agent's name. Its list of models could not be read."
          ), .text))
    }
    if !items.isEmpty { items.append(.separator) }
    items.append(
      InspectorMenuItem(
        String(
          localized: "Other Settings…", bundle: .module,
          comment: "Opens the Switch Agent sheet with nothing chosen yet."), .switchAgent(nil)))
    return [
      InspectorMenuItem(
        String(
          localized: "Switch To", bundle: .module,
          comment: "Opens the agents and models to switch to."), .submenu(items))
    ]
  }

  /// An entry of the bar's menus was chosen. An agent and model open the switch set on them, to be
  /// confirmed.
  public func choose(_ entry: InspectorMenuItem.Kind, for id: SessionID) {
    switch entry {
    case .switchAgent(let target): model.beginAgentSwitch(id, preselected: target)
    case .effort(let level, _): setEffort(level, for: id)
    case .text, .separator, .submenu: break
    }
  }

  private func isWorking(_ id: SessionID) -> Bool {
    switch model.activity(for: id)?.promptActivity {
    case .working, .awaitingUser: true
    case .idle, nil: false
    }
  }

  /// Its levels; while none can be chosen, why, over the levels to read (#901): a menu greyed out
  /// would not open to say it, and Windows shows no tooltip on it.
  private func effortMenu(of session: WorkSession) -> InspectorStatusBar.Menu? {
    guard let menu = model.effortMenu(for: session.id) else { return nil }
    let isWorking = isWorking(session.id)
    let reason: String? =
      model.launcher?.isRunning(session.id) != true
      ? EffortWording.stoppedHelp : isWorking ? EffortWording.workingHelp : nil
    var levels: [String?] = menu.offersDefault ? [nil] : []
    levels += menu.levels.map(Optional.some)
    var items: [InspectorMenuItem] = []
    if let reason { items += [InspectorMenuItem(reason, .text), .separator] }
    items += levels.map { level in
      let name = EffortWording.name(of: level)
      let isOn = menu.current == level
      return reason == nil
        ? InspectorMenuItem(name, .effort(level, isOn: isOn))
        : InspectorMenuItem((isOn ? "✓ " : "") + name, .text)
    }
    return InspectorStatusBar.Menu(
      title: EffortWording.title(of: menu.current),
      shortTitle: EffortWording.name(of: menu.current),
      help: reason ?? EffortWording.help, items: items,
      // A level being given: the menu waits for it.
      isEnabled: !menu.isApplying)
  }

  /// The level chosen in the menu, `nil` for the agent's own.
  public func setEffort(_ level: String?, for id: SessionID) {
    model.setEffort(level, for: id)
  }

  private func usageButton(of session: WorkSession) -> InspectorStatusBar.Usage? {
    guard let usage = model.usage else { return nil }
    let summary = SessionUsageSummary(
      figures: usage.sessionUsage[session.id],
      percent: usage.contextWindows[session.id]?.percentUsed,
      family: usage.familyUsage[session.id])
    let locale = Locale.interface
    return InspectorStatusBar.Usage(
      title: summary.label(locale: locale),
      titleWithoutCost: summary.labelWithoutCost(locale: locale),
      gauge: summary.gauge(locale: locale),
      help: summary.help(locale: locale),
      spoken: UsageWording.usage + ", " + summary.spoken(locale: locale))
  }

  // MARK: - The session's usage

  /// The usage popover opened: its sections folded, the account's quota asked.
  public func usageOpened() {
    expanded = []
    if quotaWatch == nil, let id = session?.agent?.providerID {
      quotaWatch = model.usage?.quotas.startWatching([id])
    }
  }

  public func usageClosed() {
    if let quotaWatch { model.usage?.quotas.stopWatching(quotaWatch) }
    quotaWatch = nil
  }

  /// Every figure of the session's usage, in the Mac's order: the context, the cost, the rest, its
  /// child sessions, the quota of its account, then where the prices come from.
  public var usageLines: [InspectorLine] {
    guard let session, let usage = model.usage else { return [] }
    let builder = UsageLines(agentNames: model.agentNames, now: now())
    let figures = usage.sessionUsage[session.id]
    let unavailability = usage.tokenUnavailability(for: session)
    var lines = builder.context(
      usage.contextWindows[session.id],
      unavailability: usage.contextUnavailability(for: session),
      agentName: session.agent.flatMap { model.agentNames[$0.transcriptProviderID] })
    lines.append(InspectorLine(.separator))
    lines += builder.cost(figures, unavailability: unavailability)
    lines.append(InspectorLine(.separator))
    if !usage.isTrackingEnabled {
      lines.append(
        InspectorLine(
          .value(label: UsageWording.usage, value: UsagePresentation.unavailable(.trackingOff))))
    }
    lines += builder.runs(
      figures,
      recordedSince: usage.runsRecordedSince.flatMap { $0 > session.createdAt ? $0 : nil })
    lines += builder.tokens(figures, unavailability: unavailability)
    if let family = usage.family(of: session.id) {
      lines.append(InspectorLine(.separator))
      lines += builder.family(family, expanded: expanded)
    }
    if let account = session.agent?.providerID, usage.isTrackingEnabled,
      usage.quotas.isAccount(account)
    {
      lines.append(InspectorLine(.separator))
      lines += builder.quota(
        of: account, entry: usage.quotas.entry(for: account),
        isAsking: usage.quotas.asking.contains(account), display: usage.quotas.display)
    }
    lines.append(InspectorLine(.separator))
    lines += builder.sources(pricesFetchedAt: usage.pricesFetchedAt)
    return lines
  }

  // MARK: - A folder's usage

  /// Whether a group's menu offers its usage.
  public static func offersFolderUsage(in model: AppModel) -> Bool { model.usage != nil }

  /// The folder whose usage was asked from the sidebar, until its popover closes.
  public var presentedFolder: SessionFolderKey? { model.usage?.presentedFolder }

  public func folderClosed(_ folder: SessionFolderKey) {
    // Another folder's popover may have taken its place already.
    if model.usage?.presentedFolder == folder { model.usage?.presentedFolder = nil }
    expanded = []
  }

  public var folderLines: [InspectorLine] {
    guard let usage = model.usage, let folder = usage.presentedFolder else { return [] }
    let title =
      model.groups.first { $0.foldKey == folder }?.title
      ?? folder.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
      ?? folder.path
    var lines = [InspectorLine(.heading(title)), .caption(folder.path)]
    guard let result = usage.folderUsage else {
      return lines + [.caption(UsageWording.reading)]
    }
    let builder = UsageLines(agentNames: model.agentNames, now: now())
    lines += builder.folder(
      result, sessions: model.sessions,
      membership: usage.folderMembership ?? ProjectUsageMembership(),
      isTrackingEnabled: usage.isTrackingEnabled, hasTrackingGaps: usage.hasTrackingGaps,
      pricesFetchedAt: usage.pricesFetchedAt, expanded: expanded)
    return lines
  }

  public func perform(_ command: InspectorCommand) {
    guard case .toggle(let id) = command else { return }
    if expanded.remove(id) == nil { expanded.insert(id) }
  }
}

extension SessionUsageSummary {
  /// “◑ 55 % · $4.82 · total $31.40”: the Mac's widest label, its ring drawn by a character. A
  /// dash while nothing was read.
  func label(locale: Locale) -> String {
    var parts = [labelWithoutCost(locale: locale)]
    if let cost {
      parts.append(UsagePresentation.cost(cost, approximate: false, locale: locale))
    }
    if let familyCost {
      let total = UsagePresentation.cost(familyCost, approximate: false, locale: locale)
      parts.append(
        String(
          localized: LocalizedStringResource(
            "total \(total)", locale: locale, bundle: .module,
            comment:
              "The status bar's Usage button: what a coordinator and its child sessions cost together, such as “total 31,40 $”."
          )))
    }
    return parts.joined(separator: " · ")
  }

  /// “◑ 55 %”, or the running time when the window is unknown.
  package func labelWithoutCost(locale: Locale) -> String {
    if let percent {
      return Self.ring(percent) + " " + (Double(percent) / 100).formatted(.percent.locale(locale))
    }
    return figures.map { UsagePresentation.duration($0.total.runningTime) } ?? "—"
  }

  /// “◑”: the narrowest, when there is a share to draw.
  package func gauge(locale: Locale) -> String {
    percent.map(Self.ring) ?? labelWithoutCost(locale: locale)
  }

  static func ring(_ percent: Int) -> String {
    switch percent {
    case ..<13: "○"
    case ..<38: "◔"
    case ..<63: "◑"
    case ..<88: "◕"
    default: "●"
    }
  }
}
