import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

/// A menu item as the window draws it, read from the model: what Windows' menu bar and GNOME's main
/// menu show, and what their shortcuts run.
public struct DesktopMenuItem: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case action
    case toggle(isOn: Bool)
    case separator
    case submenu([DesktopMenuItem])
  }

  /// Stable from one reading to the next, and a valid name of a GTK action: letters, digits, `-`.
  public let id: String
  public let title: String
  public let kind: Kind
  public let shortcut: DesktopShortcut?
  public let isEnabled: Bool

  public var children: [DesktopMenuItem] {
    if case .submenu(let children) = kind { return children }
    return []
  }

  /// The item as built, without what changes in place — whether it is enabled, whether it is
  /// checked: menus of the same outline are updated rather than built again, and a menu the user
  /// has open stays open.
  public var outline: DesktopMenuItem {
    let outlined: Kind
    switch kind {
    case .toggle: outlined = .toggle(isOn: false)
    case .submenu(let children): outlined = .submenu(children.map(\.outline))
    case .action, .separator: outlined = kind
    }
    return DesktopMenuItem(
      id: id, title: title, kind: outlined, shortcut: shortcut, isEnabled: true)
  }
}

/// The parts of the window ported so far. A command whose effect would be drawn by a part not yet
/// there is not shown: it would change the model and show nothing, or open a dialog nobody sees.
/// Each ticket that ports a part declares it, and its commands appear (#494 onwards).
public struct DesktopSurfaces: OptionSet, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  /// The list of sessions in the sidebar.
  public static let sessionList = DesktopSurfaces(rawValue: 1 << 0)
  /// The sidebar's groups by folder, its focus, its tabs by state (#494).
  public static let sidebar = DesktopSurfaces(rawValue: 1 << 1)
  /// The session itself: its conversation or its terminal (#495, #504).
  public static let session = DesktopSurfaces(rawValue: 1 << 2)
  public static let notes = DesktopSurfaces(rawValue: 1 << 3)
  public static let sideTerminals = DesktopSurfaces(rawValue: 1 << 4)
  public static let webView = DesktopSurfaces(rawValue: 1 << 5)
  /// The other dialogs: import of conversations, attached files…
  public static let dialogs = DesktopSurfaces(rawValue: 1 << 6)
  public static let settings = DesktopSurfaces(rawValue: 1 << 7)
  public static let usage = DesktopSurfaces(rawValue: 1 << 8)
  /// The agent's own terminal in place of its conversation (#504).
  public static let agentTerminal = DesktopSurfaces(rawValue: 1 << 9)

  /// The new session's draft (#497).
  public static let newSession = DesktopSurfaces(rawValue: 1 << 10)
  /// Open Quickly (#497).
  public static let quickOpen = DesktopSurfaces(rawValue: 1 << 11)
  /// The palette of the agents' requests (#497).
  public static let requests = DesktopSurfaces(rawValue: 1 << 12)
  /// The switch of agent (#497).
  public static let agentSwitch = DesktopSurfaces(rawValue: 1 << 13)
  /// What the commands on a session show: the questions asked first, its name, its icon and its
  /// theme edited, the summary a restart would send (#493, #494).
  public static let sessionCommands = DesktopSurfaces(rawValue: 1 << 14)

  /// The sidebar folded and shown again (#881).
  public static let sidebarFold = DesktopSurfaces(rawValue: 1 << 15)

  /// The export of diagnostics, asked and answered in the window's questions (#905).
  public static let diagnostics = DesktopSurfaces(rawValue: 1 << 16)

  /// The overview beside the conversation, with its bookmarks and moments (#903).
  public static let moments = DesktopSurfaces(rawValue: 1 << 17)

  public static let all = DesktopSurfaces(rawValue: (1 << 18) - 1)
}

/// The Mac's menu bar (`VibeManagerApp`'s commands) on Windows and Linux (#493): the same commands,
/// the same conditions, the same calls on `AppModel`, under the shortcuts of `DesktopShortcut`.
///
/// Read again whenever the model changes (`resolve()` under observation); `perform` runs an item
/// of the last reading, only if it was enabled then — a shortcut pressed on a disabled item does
/// nothing, as on the Mac.
@MainActor
public final class DesktopMenus {
  public static let issues = URL(string: "https://github.com/hadrienl/polyvibe-dev/issues")
  public static let newIssue = URL(string: "https://github.com/hadrienl/polyvibe-dev/issues/new")
  public static let troubleshooting = URL(
    string: "https://github.com/hadrienl/polyvibe-dev/blob/main/docs/operations.md")

  public var surfaces: DesktopSurfaces
  private let model: AppModel
  private let openURL: @MainActor (URL) -> Void
  private let copyAsMarkdown: @MainActor () -> Void
  private let quit: (@MainActor () -> Void)?
  private let openSettings: @MainActor () -> Void
  public let diagnostics: Diagnostics
  private var actions: [String: @MainActor () -> Void] = [:]

  public init(
    model: AppModel, surfaces: DesktopSurfaces, openURL: @escaping @MainActor (URL) -> Void,
    copyAsMarkdown: @escaping @MainActor () -> Void = {}, quit: (@MainActor () -> Void)? = nil,
    openSettings: @escaping @MainActor () -> Void = {}, diagnostics: Diagnostics = .disabled
  ) {
    self.diagnostics = diagnostics
    self.model = model
    self.surfaces = surfaces
    self.openURL = openURL
    self.copyAsMarkdown = copyAsMarkdown
    self.quit = quit
    self.openSettings = openSettings
  }

  /// The name of the button that opens these menus in GNOME's header bar.
  public static var mainMenuTitle: String {
    String(
      localized: "Main Menu", bundle: .module,
      comment: "Name of the button that opens the application's menu in the window's header bar.")
  }

  /// The command that folds the sidebar, and the button of the title bar that does the same (#881).
  public static func sidebarTitle(isShown: Bool) -> String {
    isShown
      ? String(
        localized: "Hide Sidebar", bundle: .module,
        comment: "Menu item, and button of the title bar, that folds the sidebar.")
      : String(
        localized: "Show Sidebar", bundle: .module,
        comment: "Menu item, and button of the title bar, that unfolds the sidebar.")
  }

  /// The edge of the sidebar, to a screen reader.
  public static var sidebarWidth: String {
    String(
      localized: "Width of the sidebar", bundle: .module,
      comment: "Screen reader: the edge of the sidebar, which the arrow keys move.")
  }

  /// Runs the item `id` of the last reading, if it was enabled.
  public func perform(_ id: String) {
    guard let action = actions[id] else { return }
    diagnostics.step("ui.command", of: DetailedLog.command(id)) { action() }
  }

  /// The menus, in the order of the Mac's menu bar: File, Edit, View, Session, Web, Help.
  public func resolve() -> [DesktopMenuItem] {
    actions = [:]
    let menus = [
      menu(
        "file", String(localized: "File", bundle: .module, comment: "Menu of the menu bar."), file),
      menu(
        "edit", String(localized: "Edit", bundle: .module, comment: "Menu of the menu bar."), edit),
      menu(
        "view", String(localized: "View", bundle: .module, comment: "Menu of the menu bar."), view),
      menu("session", String(localized: "Session", bundle: .module), session),
      menu("web", String(localized: "Web", bundle: .module), web),
      menu(
        "help", String(localized: "Help", bundle: .module, comment: "Menu of the menu bar."), help),
    ]
    return menus.compactMap { $0 }
  }

  // MARK: - File

  private var file: [DesktopMenuItem?] {
    let canCreate = model.canCreateSession
    let hasTemplates = !model.templates.all.isEmpty
    let templates = model.templates.all.enumerated().map { index, template in
      button("new-session-template-\(index)", template.trimmedName, needs: .newSession) {
        [model] in model.beginNewSession(template: template.id)
      }
    }
    return [
      button(
        "new-session", String(localized: "New Session", bundle: .module), .command("n"),
        needs: .newSession, enabled: canCreate
      ) { [model] in model.beginNewSession() },
      button(
        "new-session-from-template",
        String(localized: "New Session from Template", bundle: .module), .option("n"),
        needs: .newSession, enabled: canCreate && hasTemplates
      ) { [model] in model.beginNewSession(template: model.templates.all.first?.id) },
      submenu(
        "new-session-from", String(localized: "New Session from", bundle: .module),
        enabled: canCreate && hasTemplates, templates),
      separator,
      button(
        "manage-templates", String(localized: "Manage Prompt Templates…", bundle: .module),
        needs: .settings
      ) { [model] in model.settingsPage = .templates },
      separator,
      innerClose,
      separator,
      button(
        "open-quickly", String(localized: "Open Quickly…", bundle: .module), .command("p"),
        needs: .quickOpen, enabled: model.isLoaded
      ) { [model] in model.presentQuickOpen() },
      button(
        "import-conversations", String(localized: "Import Conversations…", bundle: .module),
        needs: .dialogs, enabled: model.canImportConversations
      ) { [model] in model.showConversationImport() },
      separator,
      quit.flatMap { quit in
        button(
          "quit",
          String(
            localized: "Quit", bundle: .module, comment: "Menu item that closes the application."),
          .command("q"), action: quit)
      },
    ]
  }

  /// What has tabs: a command on them is there as soon as one of the two is (#504).
  private static let tabs: DesktopSurfaces = [.sideTerminals, .webView]

  /// The Mac's ⌘W: the side terminal or the web tab in front, never the window (Alt+F4 does).
  private var innerClose: DesktopMenuItem? {
    let target = model.innerCloseTarget
    // The same wherever the keyboard is, unlike the Mac's: opening the menu takes the keyboard from
    // the terminal, and another title would build the menu again under the pointer (#504).
    let title =
      surfaces.contains(.webView)
      ? String(localized: "Close", bundle: .module)
      : String(localized: "Close Terminal", bundle: .module)
    return button(
      "close", title, .command("w"), needsOneOf: Self.tabs, enabled: target != nil
    ) { [model] in model.closeInnerElement() }
  }

  // MARK: - Edit

  /// Undo, cut, copy and paste are the text fields' own, under their system shortcuts.
  private var edit: [DesktopMenuItem?] {
    [
      button(
        "copy-as-markdown", String(localized: "Copy as Markdown", bundle: .module),
        .option("c"), needs: .session, action: copyAsMarkdown)
    ]
  }

  // MARK: - View

  private var view: [DesktopMenuItem?] {
    var items: [DesktopMenuItem?] = [
      button(
        "zoom-in", String(localized: "Zoom In", bundle: .module),
        DesktopShortcut(.character("="), .control), needs: .session, enabled: model.canZoomIn
      ) { [model] in model.zoomIn() },
      button(
        "zoom-out", String(localized: "Zoom Out", bundle: .module),
        DesktopShortcut(.character("-"), .control), needs: .session, enabled: model.canZoomOut
      ) { [model] in model.zoomOut() },
      button(
        "actual-size", String(localized: "Actual Size", bundle: .module),
        DesktopShortcut(.character("0"), .control), needs: .session, enabled: !model.isActualSize
      ) { [model] in model.resetZoom() },
      separator,
      button(
        "toggle-sidebar", Self.sidebarTitle(isShown: model.layout.columns.isSidebarVisible),
        .option("0"), needs: .sidebarFold
      ) { [model] in model.layout.setSidebarVisible(!model.layout.columns.isSidebarVisible) },
      button(
        "toggle-web-view",
        model.isWebViewOpen
          ? String(localized: "Hide Web View", bundle: .module)
          : String(localized: "Show Web View", bundle: .module),
        .option("b"), needs: .webView, enabled: model.isWebViewAvailable
      ) { [model] in model.toggleWebView() },
      button(
        "edit-notes", String(localized: "Edit Notes", bundle: .module), .command("d"),
        needs: .notes, enabled: model.isSessionOnScreen
      ) { [model] in model.focusNotes() },
      button(
        "toggle-presentation",
        model.selectedSession.map { model.presentation(of: $0) } == .conversation
          ? String(localized: "Show Terminal", bundle: .module)
          : String(localized: "Show Conversation", bundle: .module),
        .option("t"), needs: .agentTerminal, enabled: model.canTogglePresentation
      ) { [model] in model.togglePresentation() },
      button(
        "toggle-side-terminals",
        model.isDrawerShown
          ? String(localized: "Hide Terminals", bundle: .module)
          : String(localized: "Show Terminals", bundle: .module),
        .command("j"), needs: .sideTerminals, enabled: model.canToggleDrawer
      ) { [model] in model.toggleDrawer() },
    ]
    if model.closesWebTab {
      items.append(
        button(
          "new-tab", String(localized: "New Tab", bundle: .module), .command("t"), needs: .webView
        ) {
          [model] in model.newWebTab()
        })
    } else {
      items.append(
        button(
          "new-terminal", String(localized: "New Terminal", bundle: .module), .command("t"),
          needs: .sideTerminals, enabled: model.canAddDrawerTerminal
        ) { [model] in model.newDrawerTerminal() })
    }
    items += [separator] + sessions + [separator] + groups + [separator] + focus
    return items
  }

  private var sessions: [DesktopMenuItem?] {
    let displayed = model.displayedSessions
    let positions = (1...AppModel.shortcutPositionLimit).map { position in
      button(
        "session-\(position)",
        displayed.indices.contains(position - 1)
          ? displayed[position - 1].name
          : String(localized: "Session \(position)", bundle: .module),
        DesktopShortcut(.character(Character("\(position)")), .control), needs: .sessionList,
        enabled: displayed.count >= position
      ) { [model] in model.select(position: position) }
    }
    return [
      button(
        "next-session", String(localized: "Next Session", bundle: .module),
        DesktopShortcut(.down, [.alt, .shift]), needs: .sessionList
      ) { [model] in model.selectNext() },
      button(
        "previous-session", String(localized: "Previous Session", bundle: .module),
        DesktopShortcut(.up, [.alt, .shift]), needs: .sessionList
      ) { [model] in model.selectPrevious() },
      button(
        "toggle-bookmark", String(localized: "Toggle Bookmark", bundle: .module), .command("b"),
        needs: .moments, enabled: model.canUseBookmarks
      ) { [model] in model.toggleBookmark() },
      button(
        "next-moment", String(localized: "Next Moment", bundle: .module), .option("j"),
        needs: .moments, enabled: model.canUseBookmarks
      ) { [model] in model.revealNextMoment() },
      button(
        "previous-moment", String(localized: "Previous Moment", bundle: .module), .option("k"),
        needs: .moments, enabled: model.canUseBookmarks
      ) { [model] in model.revealPreviousMoment() },
      button(
        "move-up", String(localized: "Move Up", bundle: .module),
        DesktopShortcut(.pageUp, [.control, .shift]), needs: .sessionList,
        enabled: model.canMoveSelection(by: -1)
      ) { [model] in Task { await model.moveSelection(by: -1) } },
      button(
        "move-down", String(localized: "Move Down", bundle: .module),
        DesktopShortcut(.pageDown, [.control, .shift]), needs: .sessionList,
        enabled: model.canMoveSelection(by: 1)
      ) { [model] in Task { await model.moveSelection(by: 1) } },
    ] + positions
  }

  private var groups: [DesktopMenuItem?] {
    let canFoldSelected = model.selectedGroup != nil && model.canFold
    let canFoldAll = !model.groups.isEmpty && model.canFold
    return [
      toggle(
        "group-by-folder", String(localized: "Group Sessions by Folder", bundle: .module),
        .command("g"), needs: .sidebar, isOn: model.sidebarMode == .byFolder
      ) { [model] isOn in model.setSidebarMode(isOn ? .byFolder : .flat) },
      button(
        "collapse-group", String(localized: "Collapse Group", bundle: .module),
        DesktopShortcut(.character("-"), [.alt, .shift]), needs: .sidebar,
        enabled: canFoldSelected
      ) { [model] in model.collapseSelectedGroup() },
      button(
        "expand-group", String(localized: "Expand Group", bundle: .module),
        DesktopShortcut(.character("="), [.alt, .shift]), needs: .sidebar,
        enabled: canFoldSelected
      ) { [model] in model.expandSelectedGroup() },
      button(
        "collapse-all-groups", String(localized: "Collapse All Groups", bundle: .module),
        needs: .sidebar, enabled: canFoldAll
      ) { [model] in model.setAllGroupsExpanded(false) },
      button(
        "expand-all-groups", String(localized: "Expand All Groups", bundle: .module),
        needs: .sidebar, enabled: canFoldAll
      ) { [model] in model.setAllGroupsExpanded(true) },
      button(
        "move-group-up", String(localized: "Move Group Up", bundle: .module), needs: .sidebar,
        enabled: model.canMoveSelectedGroup(by: -1)
      ) { [model] in Task { await model.moveSelectedGroup(by: -1) } },
      button(
        "move-group-down", String(localized: "Move Group Down", bundle: .module),
        needs: .sidebar, enabled: model.canMoveSelectedGroup(by: 1)
      ) { [model] in Task { await model.moveSelectedGroup(by: 1) } },
    ]
  }

  private var focus: [DesktopMenuItem?] {
    [
      button(
        "next-column", String(localized: "Next Column", bundle: .module),
        DesktopShortcut(.right, [.alt, .shift]), needs: .sidebar
      ) { [model] in model.showNextColumn() },
      button(
        "previous-column", String(localized: "Previous Column", bundle: .module),
        DesktopShortcut(.left, [.alt, .shift]), needs: .sidebar
      ) { [model] in model.showPreviousColumn() },
      separator,
      button(
        "focus-sidebar", String(localized: "Focus Sidebar", bundle: .module), .option("1"),
        needs: .sidebar
      ) { [model] in model.focusSidebar() },
      button(
        "show-archived-sessions",
        String(
          localized: "Show Archived Sessions (\(model.archivedSessions.count))", bundle: .module),
        .command("h"), needs: .dialogs, enabled: model.isLoaded
      ) { [model] in model.showArchivedSessions() },
      button(
        "focus-session", String(localized: "Focus Session", bundle: .module), .option("2"),
        needs: .agentTerminal, enabled: model.isSessionOnScreen
      ) { [model] in _ = model.focusSession() },
      button(
        "focus-web-view", String(localized: "Focus Web View", bundle: .module), .option("4"),
        needs: .webView, enabled: model.isWebViewAvailable
      ) { [model] in model.focusWebView() },
      button(
        "focus-side-terminals", String(localized: "Focus Side Terminals", bundle: .module),
        .option("5"), needs: .sideTerminals, enabled: model.canToggleDrawer
      ) { [model] in model.focusDrawer() },
      button(
        "focus-pending-requests", String(localized: "Focus Pending Requests", bundle: .module),
        .option("p"), needs: .requests,
        enabled: model.pendingRequestCount > 0 || model.isConversationRequestOnScreen
      ) { [model] in model.focusRequestPalette() },
      button(
        "read-last-output", String(localized: "Read Last Output", bundle: .module),
        .option("o"), needs: .session
      ) { [model] in Task { await model.readLastOutput() } },
      button("usage", String(localized: "Usage", bundle: .module), .option("u"), needs: .usage) {},
    ]
  }

  // MARK: - Session

  private var session: [DesktopMenuItem?] {
    let creating = model.isPresentingNewSession
    let selected = model.selectedSession
    let canEditIdentity =
      !model.hasMultipleSelection && model.canEditIdentity(of: model.selectedSessionID)
    var items: [DesktopMenuItem?] = []
    if let plan = batchPlan(.restart) {
      items.append(
        button(
          "restart", model.batchTitle(for: plan), .command("r"), needs: .sessionCommands,
          enabled: !creating
        ) { [model] in Task { await model.requestBatch(plan) } })
    } else {
      items.append(
        button(
          "restart",
          selected.map(model.restartTitle) ?? String(localized: "Restart Session", bundle: .module),
          .command("r"), needs: .sessionCommands,
          enabled: !creating && (selected.map(model.canRestart) ?? false)
        ) { [model] in
          guard let session = model.selectedSession else { return }
          Task { await model.restart(session.id) }
        })
    }
    items += [
      button(
        "switch-agent", String(localized: "Switch Agent…", bundle: .module), .command("m"),
        needs: .agentSwitch,
        enabled: !creating && !model.hasMultipleSelection
          && (selected.map(model.canSwitchAgent) ?? false)
      ) { [model] in
        guard let session = model.selectedSession else { return }
        model.beginAgentSwitch(session.id)
      },
      button(
        "rename", String(localized: "Rename…", bundle: .module), .command("e"),
        needs: .sessionCommands, enabled: !creating && canEditIdentity
      ) { [model] in
        guard let id = model.selectedSessionID else { return }
        // The name is typed in the sidebar.
        model.layout.setSidebarVisible(true)
        model.beginRename(id)
      },
      button(
        "change-icon", String(localized: "Change Icon…", bundle: .module), .command("i"),
        needs: .sessionCommands, enabled: !creating && canEditIdentity
      ) { [model] in
        guard let id = model.selectedSessionID else { return }
        model.beginAppearanceEditing(id)
      },
      button(
        "change-theme", String(localized: "Change Conversation Theme…", bundle: .module),
        needs: .sessionCommands, enabled: !creating && canEditIdentity
      ) { [model] in
        guard let id = model.selectedSessionID else { return }
        model.beginThemeEditing(id)
      },
      button(
        "attach-files", String(localized: "Attach Files…", bundle: .module), .command("o"),
        needs: .dialogs, enabled: model.canAttachFiles
      ) { [model] in model.beginAttachingFiles() },
      separator,
      status(enabled: !creating && !(selected.map { $0.taskStatus == .archived } ?? true)),
      separator,
      close(enabled: !creating),
    ]
    items += archive(enabled: !creating)
    return items
  }

  private func status(enabled: Bool) -> DesktopMenuItem? {
    var items: [DesktopMenuItem?]
    if model.hasMultipleSelection {
      items = SessionTaskStatus.columns.enumerated().map { index, status in
        let plan = model.batchPlan(.move(to: status), for: model.commandTargets)
        return button(
          "status-\(index)",
          plan.isEmpty ? String(localized: status.label) : model.batchTitle(for: plan),
          needs: .sessionCommands, enabled: !plan.isEmpty
        ) { [model] in Task { await model.requestBatch(plan) } }
      }
    } else {
      items = SessionTaskStatus.columns.enumerated().map { index, status in
        // A move can start the agent, or ask first (a session running set aside, closed brought
        // back): the window shows both.
        toggle(
          "status-\(index)", String(localized: status.label), needs: .sessionCommands,
          isOn: model.selectedSession?.taskStatus == status
        ) { [model] isOn in
          guard isOn, let session = model.selectedSession else { return }
          Task { await model.setTaskStatus(status, for: session.id) }
        }
      }
    }
    items += [
      separator,
      button(
        "next-status", String(localized: "Move to Next Status", bundle: .module),
        DesktopShortcut(.pageDown, [.alt, .shift]), needs: .sessionCommands
      ) { [model] in Self.moveStatus(of: model, forward: true) },
      button(
        "previous-status", String(localized: "Move to Previous Status", bundle: .module),
        DesktopShortcut(.pageUp, [.alt, .shift]), needs: .sessionCommands
      ) { [model] in Self.moveStatus(of: model, forward: false) },
    ]
    return submenu("status", String(localized: "Status", bundle: .module), enabled: enabled, items)
  }

  private static func moveStatus(of model: AppModel, forward: Bool) {
    if let plan = model.batchMovePlan(forward: forward), model.hasMultipleSelection {
      Task { await model.requestBatch(plan) }
      return
    }
    guard let session = model.selectedSession else { return }
    Task { await model.moveTaskStatus(of: session.id, forward: forward) }
  }

  private func close(enabled: Bool) -> DesktopMenuItem? {
    if let plan = batchPlan(.close) {
      return button(
        "close-session", model.batchTitle(for: plan), .option("w"), needs: .sessionCommands,
        enabled: enabled
      ) { [model] in Task { await model.requestBatch(plan) } }
    }
    return button(
      "close-session", String(localized: "Close Session", bundle: .module), .option("w"),
      needs: .sessionCommands,
      enabled: enabled && (model.selectedSession.map(model.canClose) ?? false)
    ) { [model] in
      guard let session = model.selectedSession else { return }
      Task { await model.requestClose(session.id) }
    }
  }

  private func archive(enabled: Bool) -> [DesktopMenuItem?] {
    let selected = model.selectedSession
    let archive: DesktopMenuItem?
    if let plan = batchPlan(.archive) {
      archive = button(
        "archive", model.batchTitle(for: plan), .command("a"), needs: .sessionCommands,
        enabled: enabled
      ) { [model] in Task { await model.requestBatch(plan) } }
    } else {
      let asks = selected.map(model.archiveAsks) ?? false
      archive = button(
        "archive",
        asks
          ? String(localized: "Archive…", bundle: .module)
          : String(localized: "Archive", bundle: .module),
        .command("a"), needs: .sessionCommands,
        enabled: enabled && (selected.map(model.canArchive) ?? false)
      ) { [model] in
        guard let session = model.selectedSession else { return }
        Task { await model.requestArchive(session.id) }
      }
    }
    let unarchive: DesktopMenuItem?
    if let plan = batchPlan(.unarchive) {
      unarchive = button(
        "unarchive", model.batchTitle(for: plan), .option("a"), needs: .sessionCommands,
        enabled: enabled
      ) { [model] in Task { await model.requestBatch(plan) } }
    } else {
      unarchive = button(
        "unarchive", String(localized: "Unarchive", bundle: .module), .option("a"),
        enabled: enabled && (selected.map(model.canRestore) ?? false)
      ) { [model] in
        guard let session = model.selectedSession else { return }
        Task { await model.restore(session.id) }
      }
    }
    return [archive, unarchive]
  }

  private func batchPlan(_ action: SessionBatchAction) -> SessionBatchPlan? {
    guard model.hasMultipleSelection else { return nil }
    let plan = model.batchPlan(action, for: model.commandTargets)
    return plan.isEmpty ? nil : plan
  }

  // MARK: - Web

  /// The shortcuts a page leaves to the application while it has the keyboard (#506), as a browser
  /// names their keys: the web view hears them itself, the window does not. On Windows the page's
  /// process has the keyboard, and the window's own shortcuts are heard from it too.
  public static let webShortcuts: [String: String] = {
    var shortcuts = [
      "F5": "reload-page", "Alt+ArrowLeft": "back", "Alt+ArrowRight": "forward",
      "Ctrl+Tab": "show-next-tab", "Ctrl+Shift+Tab": "show-previous-tab",
    ]
    #if os(Windows)
      shortcuts["Ctrl+T"] = "new-tab"
      shortcuts["Ctrl+W"] = "close"
      shortcuts["Ctrl+L"] = "open-location"
    #endif
    return shortcuts
  }()

  /// The web view's tab, its history and its address (#506).
  private var web: [DesktopMenuItem?] {
    let available = model.isWebViewAvailable
    return [
      button(
        "web-new-tab", String(localized: "New Tab", bundle: .module), needs: .webView,
        enabled: available
      ) {
        [model] in model.newWebTab()
      },
      button(
        "toggle-tabs",
        model.isTabSidebarShown
          ? String(localized: "Hide Tabs", bundle: .module)
          : String(localized: "Show Tabs", bundle: .module),
        .option("s"), needs: .webView, enabled: available
      ) { [model] in model.toggleTabSidebar() },
      button(
        "open-location", String(localized: "Open Location…", bundle: .module), .command("l"),
        needs: .webView, enabled: available
      ) { [model] in model.focusAddressBar() },
      button(
        "reload-page", String(localized: "Reload Page", bundle: .module),
        DesktopShortcut(.function(5)).inWebView, needs: .webView, enabled: available
      ) { [model] in model.reloadWebTab() },
      button(
        "back", String(localized: "Back", bundle: .module), DesktopShortcut(.left, .alt).inWebView,
        needs: .webView, enabled: available
      ) { [model] in model.goBackInWebTab() },
      button(
        "forward", String(localized: "Forward", bundle: .module),
        DesktopShortcut(.right, .alt).inWebView,
        needs: .webView, enabled: available
      ) { [model] in model.goForwardInWebTab() },
      separator,
      button(
        "show-next-tab", String(localized: "Show Next Tab", bundle: .module),
        DesktopShortcut(.tab, .control).inWebView, needsOneOf: Self.tabs
      ) { [model] in
        if model.movesThroughDrawerTabs {
          model.selectNextDrawerTerminal()
        } else {
          model.selectNextWebTab()
        }
      },
      button(
        "show-previous-tab", String(localized: "Show Previous Tab", bundle: .module),
        DesktopShortcut(.tab, [.control, .shift]).inWebView, needsOneOf: Self.tabs
      ) { [model] in
        if model.movesThroughDrawerTabs {
          model.selectPreviousDrawerTerminal()
        } else {
          model.selectPreviousWebTab()
        }
      },
      separator,
      button(
        "open-page-in-browser", String(localized: "Open Page in Browser", bundle: .module),
        needs: .webView, enabled: model.canOpenWebTabOutside
      ) { [model] in model.openWebTabOutside() },
    ]
  }

  // MARK: - Help

  private var help: [DesktopMenuItem?] {
    [
      Self.issues.flatMap { url in
        button(
          "help", String(localized: "Polyvibe Help", bundle: .module),
          .option("h")
        ) { [openURL] in
          // Opens outside: `issues`, a constant https address of the project, in the browser.
          openURL(url)
        }
      },
      Self.newIssue.flatMap { url in
        button("report-issue", String(localized: "Report an Issue…", bundle: .module)) {
          [openURL] in
          // Opens outside: `newIssue`, a constant https address of the project, in the browser.
          openURL(url)
        }
      },
      separator,
      Self.troubleshooting.flatMap { url in
        button("troubleshooting", String(localized: "Troubleshooting", bundle: .module)) {
          [openURL] in
          // Opens outside: `troubleshooting`, a constant https address of the project.
          openURL(url)
        }
      },
      button(
        "export-diagnostics", String(localized: "Export Diagnostics…", bundle: .module),
        needs: .diagnostics, enabled: model.canExportDiagnostics
      ) { [model] in model.beginDiagnosticsExport() },
      separator,
      update,
    ]
  }

  /// The Mac's « Check for Updates… » (#92, #515), in the menu where Windows and GNOME have it. A
  /// copy that does not update itself still has it: it opens the page that says why.
  private var update: DesktopMenuItem? {
    guard let updates = model.updates else { return nil }
    let check = String(localized: "Check for Updates…", bundle: .module)
    if let ready = updates.readyToInstall, updates.canOfferReadyUpdate {
      return button(
        "check-for-updates",
        String(localized: "Install Polyvibe \(ready.version) and Relaunch…", bundle: .module)
      ) { updates.offerReadyUpdate() }
    }
    guard updates.isAvailable else {
      return button("check-for-updates", check) { [model, openSettings] in
        model.settingsPage = .updates
        openSettings()
      }
    }
    let title =
      updates.waitingVersion.map {
        String(localized: "Version \($0) Is Available…", bundle: .module)
      } ?? check
    return button("check-for-updates", title, enabled: updates.canCheck) { updates.checkNow() }
  }

  // MARK: - Building

  private let separator: DesktopMenuItem? = DesktopMenuItem(
    id: "", title: "", kind: .separator, shortcut: nil, isEnabled: true)

  private func button(
    _ id: String, _ title: String, _ shortcut: DesktopShortcut? = nil,
    needs: DesktopSurfaces = [], needsOneOf choices: DesktopSurfaces = [], enabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) -> DesktopMenuItem? {
    guard surfaces.isSuperset(of: needs), choices.isEmpty || !surfaces.isDisjoint(with: choices)
    else { return nil }
    if enabled { actions[id] = action }
    return DesktopMenuItem(
      id: id, title: title, kind: .action, shortcut: shortcut, isEnabled: enabled)
  }

  private func toggle(
    _ id: String, _ title: String, _ shortcut: DesktopShortcut? = nil,
    needs: DesktopSurfaces = [], isOn: Bool, action: @escaping @MainActor (Bool) -> Void
  ) -> DesktopMenuItem? {
    guard surfaces.isSuperset(of: needs) else { return nil }
    actions[id] = { action(!isOn) }
    return DesktopMenuItem(
      id: id, title: title, kind: .toggle(isOn: isOn), shortcut: shortcut, isEnabled: true)
  }

  private func submenu(
    _ id: String, _ title: String, enabled: Bool = true, _ items: [DesktopMenuItem?]
  ) -> DesktopMenuItem? {
    let children = Self.tidy(items)
    guard !children.isEmpty else { return nil }
    if !enabled { for child in children { actions[child.id] = nil } }
    return DesktopMenuItem(
      id: id, title: title, kind: .submenu(enabled ? children : children.map(Self.disabled)),
      shortcut: nil, isEnabled: enabled)
  }

  private func menu(_ id: String, _ title: String, _ items: [DesktopMenuItem?]) -> DesktopMenuItem?
  {
    submenu(id, title, items)
  }

  private static func disabled(_ item: DesktopMenuItem) -> DesktopMenuItem {
    DesktopMenuItem(
      id: item.id, title: item.title, kind: item.kind, shortcut: item.shortcut,
      isEnabled: item.kind == .separator)
  }

  /// The items shown, without a separator at either end or two in a row.
  static func tidy(_ items: [DesktopMenuItem?]) -> [DesktopMenuItem] {
    var tidied: [DesktopMenuItem] = []
    for case let item? in items {
      if item.kind == .separator, tidied.last.map({ $0.kind == .separator }) ?? true { continue }
      tidied.append(item)
    }
    if tidied.last?.kind == .separator { tidied.removeLast() }
    return tidied
  }
}
