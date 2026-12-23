import Foundation
import VibeApplication
import VibeDomain

/// What the settings window of a platform shows (#499): the Mac's, or that of Windows and Linux.
///
/// A page is offered when the model it edits is composed — the web view's when there is a web
/// view, the companion's when there is a companion. Beyond that, two things differ by platform:
/// Full Disk Access is macOS's alone, and a page whose model Windows and Linux compose may wait for
/// a part of their window that is not ported yet.
public struct SettingsWindowScope: Hashable, Sendable {
  /// Whether Full Disk Access, and the access of each process, have a meaning here: macOS's
  /// privacy (TCC) only. Windows and Linux grant it at once (#488), and say nothing of it.
  public var showsFullDiskAccess: Bool
  /// The pages whose model is composed, but which this window does not offer yet: what they set
  /// would show in a part of the window not ported, or not at all.
  public var unported: Set<SettingsPage>

  public init(showsFullDiskAccess: Bool, unported: Set<SettingsPage> = []) {
    self.showsFullDiskAccess = showsFullDiskAccess
    self.unported = unported
  }

  /// The Mac's window: every page whose model is there.
  public static let mac = SettingsWindowScope(showsFullDiskAccess: true)

  /// The window of Windows and Linux (#499), as recorded in ADR 0047, "Settings (#499)":
  /// Backup Accounts (its service is composed by the Mac alone), and Tickets (its form is the
  /// Mac's). Of Notifications, only the floating panel and the palette are ported (#497). Pages
  /// whose model is not composed disappear by themselves.
  public static let desktop = SettingsWindowScope(
    showsFullDiskAccess: false,
    unported: [.alertSounds, .backupAccounts, .tickets])
}

/// A group of the settings window's sidebar (#313): its title, and its pages in order.
public struct SettingsSidebarGroup: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: LocalizedStringResource?
  public let pages: [SettingsPage]

  public init(id: String, title: LocalizedStringResource?, pages: [SettingsPage]) {
    self.id = id
    self.title = title
    self.pages = pages
  }
}

extension AppModel {
  public func settingsTitle(for page: SettingsPage) -> String {
    if case .agent(let id) = page,
      let agent = settingsAgents.first(where: { $0.id == id })
    {
      return agent.displayName
    }
    return String(localized: page.title)
  }

  /// The page the window of Windows and Linux shows: the one selected, or General when it has
  /// none such — a page of the sidebar, or one reached from it whose model is composed.
  public func shownSettingsPage(
    in groups: [SettingsSidebarGroup], scope: SettingsWindowScope
  ) -> SettingsPage {
    let page = settingsPage
    let isOffered =
      groups.contains { $0.pages.contains(page.parent ?? page) } && !scope.unported.contains(page)
      && (page != .avatars || avatarLibrary != nil)
    return isOffered ? page : .general
  }

  /// The pages of the settings window, grouped as its sidebar lists them: the application, the
  /// agents, the endpoints, the tools, the system. Read by the Mac's sidebar and by that of
  /// Windows and Linux, so that both offer a page on the same condition.
  ///
  /// `hasPermissions` says whether the window was given Full Disk Access's model.
  public func settingsGroups(
    hasPermissions: Bool, scope: SettingsWindowScope = .mac, hasWebView: Bool? = nil
  ) -> [SettingsSidebarGroup] {
    func offered(_ pages: [SettingsPage]) -> [SettingsPage] {
      pages.filter { !scope.unported.contains($0) }
    }
    var groups = [
      SettingsSidebarGroup(
        id: "application", title: nil,
        pages: offered([.general, .conversation, .sessionAppearance, .requests]))
    ]
    let agents = settingsAgents
    if !agents.isEmpty {
      groups.append(
        SettingsSidebarGroup(
          id: "agents",
          title: LocalizedStringResource(
            "Agents", bundle: .module, comment: "A group of the Settings window's sidebar."),
          pages: offered(agents.map { .agent($0.id) } + (agentAccounts == nil ? [] : [.newAccount]))
        ))
    }
    if let endpoints {
      groups.append(
        SettingsSidebarGroup(
          id: "endpoints",
          title: LocalizedStringResource(
            "Endpoints", bundle: .module, comment: "A group of the Settings window's sidebar."),
          pages: offered(endpoints.endpoints.map { .endpoint($0.id) } + [.newEndpoint])))
    }
    var tools: [SettingsPage] = []
    if hasWebView ?? (webBrowsing != nil) { tools.append(.webView) }
    tools.append(.templates)
    tools.append(.coordination)
    if usage != nil { tools.append(.backupAccounts) }
    tools.append(.worktrees)
    if companion != nil { tools.append(.companion) }
    // On the desktop the voice does without the dictation: its language is chosen there (#511).
    if dictation != nil || (scope == .desktop && readAloud != nil) { tools.append(.dictation) }
    if ticketTitles.canReadPages { tools.append(.tickets) }
    if archiveRules != nil { tools.append(.archiveRules) }
    groups.append(
      SettingsSidebarGroup(
        id: "tools",
        title: LocalizedStringResource(
          "Tools", bundle: .module, comment: "A group of the Settings window's sidebar."),
        pages: offered(tools)))
    var system: [SettingsPage] = []
    if (hasPermissions && scope.showsFullDiskAccess) || usage != nil || canExportDiagnostics {
      system.append(.privacy)
    }
    if updates != nil { system.append(.updates) }
    system = offered(system)
    if !system.isEmpty {
      groups.append(SettingsSidebarGroup(id: "system", title: nil, pages: system))
    }
    return groups.filter { !$0.pages.isEmpty }
  }
}
