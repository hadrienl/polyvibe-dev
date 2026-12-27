import Foundation
import Observation
import VibeApplication
import VibeDomain
import VibePresentation

extension Diagnostics {
  /// What the window does, said before and after (#905): a crash in between leaves the first line
  /// alone, the last of the file.
  public func step<Result>(
    _ name: StaticString, of command: DiagnosticToken? = nil, _ perform: () throws -> Result
  ) rethrows -> Result {
    func say(_ phase: DiagnosticToken) {
      var fields: [(name: StaticString, value: DiagnosticValue)] = [("phase", .token(phase))]
      if let command { fields.append(("command", .token(command))) }
      log.record(DiagnosticEvent(.interface, .debug, name, fields: fields))
    }
    say("began")
    defer { say("ended") }
    return try perform()
  }
}

/// The changes of state the detailed log keeps (#905): which session is shown, what is open over
/// it, and what each session and its agent are doing. A session is its pseudonym, the rest words
/// of the source: `DiagnosticValue` has no room for a name or a text.
@MainActor
public final class DetailedLog {
  struct Session: Equatable {
    var status: DiagnosticToken
    var agent: DiagnosticToken?
    var activity: DiagnosticToken?
    var isRunning: Bool
    var requests: Int
  }

  /// An account's quota as last read: what it used of its nearest limit, `nil` when not measured.
  struct Quota: Equatable {
    var usedPercent: Int?
  }

  struct State: Equatable {
    var sessions: [SessionID: Session] = [:]
    var quotas: [String: Quota] = [:]
    var showsTerminals = false
    var showsWebView = false
    var selected: SessionID?
    var panel: DiagnosticToken = "none"
    var settings: DiagnosticToken = "none"
  }

  private weak var model: AppModel?
  private let diagnostics: Diagnostics
  private var state = State()
  /// Follows the model only while on: a turn of it leaves the reading before without effect.
  private var turn = 0
  public private(set) var isOn = false

  init(model: AppModel, diagnostics: Diagnostics) {
    self.model = model
    self.diagnostics = diagnostics
  }

  func set(_ isOn: Bool) {
    guard isOn != self.isOn else { return }
    self.isOn = isOn
    turn += 1
    state = State()
    if isOn { follow(turn) }
  }

  private func follow(_ turn: Int) {
    guard isOn, turn == self.turn, let model else { return }
    let next = withObservationTracking {
      Self.state(of: model)
    } onChange: { [weak self] in
      Task { @MainActor in self?.follow(turn) }
    }
    say(next)
    state = next
  }

  private func say(_ next: State) {
    for (id, session) in next.sessions where state.sessions[id] != session {
      var fields: [(name: StaticString, value: DiagnosticValue)] = [
        ("session", diagnostics.pseudonym(id)), ("status", .token(session.status)),
        ("running", .flag(session.isRunning)), ("requests", .count(session.requests)),
      ]
      if let agent = session.agent { fields.append(("agent", .token(agent))) }
      if let activity = session.activity { fields.append(("activity", .token(activity))) }
      record("session.state", fields)
    }
    for id in state.sessions.keys where next.sessions[id] == nil {
      record("session.gone", [("session", diagnostics.pseudonym(id))])
    }
    for (id, quota) in next.quotas where state.quotas[id] != quota {
      var fields: [(name: StaticString, value: DiagnosticValue)] = [
        ("agent", .token(AgentProviderID(id).diagnosticToken)),
        ("measured", .flag(quota.usedPercent != nil)),
      ]
      if let used = quota.usedPercent { fields.append(("usedPercent", .count(used))) }
      record("agent.quota", fields)
    }
    if next.showsTerminals != state.showsTerminals {
      record("ui.terminals", [("shown", .flag(next.showsTerminals))])
    }
    if next.showsWebView != state.showsWebView {
      record("ui.webView", [("shown", .flag(next.showsWebView))])
    }
    if next.selected != state.selected {
      var fields: [(name: StaticString, value: DiagnosticValue)] = []
      if let id = next.selected { fields.append(("session", diagnostics.pseudonym(id))) }
      record("ui.selected", fields)
    }
    if next.panel != state.panel { record("ui.panel", [("panel", .token(next.panel))]) }
    if next.settings != state.settings {
      record("ui.settingsPage", [("page", .token(next.settings))])
    }
  }

  private func record(
    _ name: StaticString, _ fields: [(name: StaticString, value: DiagnosticValue)]
  ) {
    diagnostics.log.record(DiagnosticEvent(.interface, .debug, name, fields: fields))
  }

  static func state(of model: AppModel) -> State {
    var state = State()
    for session in model.sessions where session.status != .archived {
      let activity = model.activity(for: session.id)
      state.sessions[session.id] = Session(
        status: session.taskStatus.diagnosticToken,
        agent: session.agent.map { AgentProviderID($0.providerID).diagnosticToken },
        activity: activity.map { word(for: $0.activity) },
        isRunning: model.launcher?.isRunning(session.id) == true,
        requests: activity?.requests.count ?? 0)
    }
    for (id, entry) in model.usage?.quotas.entries ?? [:] {
      let used = entry.reading.quota?.mostUsed(at: Date())?.usedFraction
      state.quotas[id] = Quota(
        usedPercent: used.flatMap {
          $0.isFinite ? Int((min(max($0, 0), 10) * 100).rounded()) : nil
        })
    }
    state.showsTerminals = model.isDrawerShown
    state.showsWebView = model.isWebViewOpen
    state.selected = model.selectedSessionID
    state.panel = panel(of: model)
    state.settings = page(model.settingsPage)
    return state
  }

  private static func word(for activity: AgentActivity) -> DiagnosticToken {
    switch activity {
    case .idle: "idle"
    case .working: "working"
    case .awaitingUser(.approval): "awaitingApproval"
    case .awaitingUser(.question): "awaitingAnswer"
    }
  }

  /// What is open over the session, the most pressing first.
  private static func panel(of model: AppModel) -> DiagnosticToken {
    if model.hookConsentRequest != nil { return "hookConsent" }
    if model.pendingCloseRequest != nil { return "close" }
    if model.pendingArchive != nil { return "archive" }
    if model.pendingRestart != nil { return "restart" }
    if model.pendingSwitch != nil { return "switchAgent" }
    if model.diagnosticsExport != nil { return "diagnostics" }
    if model.appearanceEditor != nil { return "icon" }
    if model.themeEditing != nil { return "theme" }
    if model.quickOpen.isPresented { return "quickOpen" }
    if model.isPresentingNewSession { return "newSession" }
    return "none"
  }

  private static func page(_ page: SettingsPage) -> DiagnosticToken {
    switch page {
    case .general: "general"
    case .conversation: "conversation"
    case .sessionAppearance: "sessionAppearance"
    case .requests: "requests"
    case .avatars: "avatars"
    case .alertSounds: "alertSounds"
    // Neither the account nor the server: their names are the user's.
    case .agent: "agent"
    case .endpoint: "endpoint"
    case .templates: "templates"
    case .privacy: "privacy"
    default: "other"
    }
  }

  // MARK: - Commands

  /// The commands of the menus, by the words of the source: an identifier that carries a number —
  /// the third session, the second template — is said without it, any other is `other`.
  private static let commands: [StaticString] = [
    "actual-size", "archive", "attach-files", "back", "change-icon", "change-theme",
    "check-for-updates", "close", "close-session", "collapse-all-groups", "collapse-group",
    "copy-as-markdown", "edit", "edit-notes", "expand-all-groups", "expand-group",
    "export-diagnostics", "focus-pending-requests", "focus-session", "focus-side-terminals",
    "focus-sidebar", "focus-web-view", "forward", "group-by-folder", "help",
    "import-conversations", "manage-templates", "move-down", "move-group-down", "move-group-up",
    "move-up", "new-session", "new-session-from-template", "new-session-template", "new-tab",
    "new-terminal", "next-column", "next-moment", "next-session", "next-status", "open-location",
    "open-page-in-browser", "open-quickly", "previous-column", "previous-moment",
    "previous-session", "previous-status", "quit", "read-last-output", "reload-page", "rename",
    "report-issue", "restart", "session", "settings", "show-archived-sessions", "show-next-tab",
    "show-previous-tab", "status", "switch-agent", "toggle-bookmark", "toggle-presentation",
    "toggle-side-terminals", "toggle-sidebar", "toggle-tabs", "toggle-web-view",
    "troubleshooting", "unarchive", "usage", "web-new-tab", "zoom-in", "zoom-out",
  ]
  private static let tokens = Dictionary(
    uniqueKeysWithValues: commands.map { ($0.description, DiagnosticToken($0)) })

  static func command(_ id: String) -> DiagnosticToken {
    if let token = tokens[id] { return token }
    guard let dash = id.lastIndex(of: "-"), id[id.index(after: dash)...].allSatisfy(\.isNumber)
    else { return "other" }
    return tokens[String(id[..<dash])] ?? "other"
  }
}
