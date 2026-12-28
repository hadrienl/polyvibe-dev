import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeDesktopComposition

/// The Mac's menu bar on Windows and Linux (#493): every shortcut of the table, none taken twice
/// nor from the system or the terminal, and the commands run on the model composed for real.
@MainActor
@Suite("The menus and shortcuts of Windows and Linux")
struct DesktopMenusTests {
  /// What each of the Mac's shortcuts became (ADR 0047): the item, and its shortcut as Windows and
  /// GNOME write it.
  static let table: [String: String] = [
    "new-session": "Ctrl+Shift+N", "new-session-from-template": "Alt+Shift+N",
    "close": "Ctrl+Shift+W", "quit": "Ctrl+Shift+Q", "open-quickly": "Ctrl+Shift+P",
    "copy-as-markdown": "Alt+Shift+C",
    "zoom-in": "Ctrl+=", "zoom-out": "Ctrl+-", "actual-size": "Ctrl+0",
    "toggle-sidebar": "Alt+Shift+0", "toggle-web-view": "Alt+Shift+B", "edit-notes": "Ctrl+Shift+D",
    "toggle-presentation": "Alt+Shift+T", "toggle-side-terminals": "Ctrl+Shift+J",
    "new-terminal": "Ctrl+Shift+T", "next-session": "Alt+Shift+Down",
    "previous-session": "Alt+Shift+Up",
    "toggle-bookmark": "Ctrl+Shift+B", "next-moment": "Alt+Shift+J",
    "previous-moment": "Alt+Shift+K", "move-up": "Ctrl+Shift+PgUp", "move-down": "Ctrl+Shift+PgDn",
    "session-1": "Ctrl+1", "session-2": "Ctrl+2", "session-3": "Ctrl+3", "session-4": "Ctrl+4",
    "session-5": "Ctrl+5", "session-6": "Ctrl+6", "session-7": "Ctrl+7", "session-8": "Ctrl+8",
    "session-9": "Ctrl+9", "group-by-folder": "Ctrl+Shift+G", "collapse-group": "Alt+Shift+-",
    "expand-group": "Alt+Shift+=", "next-column": "Alt+Shift+Right",
    "previous-column": "Alt+Shift+Left",
    "focus-sidebar": "Alt+Shift+1", "show-archived-sessions": "Ctrl+Shift+H",
    "focus-session": "Alt+Shift+2", "focus-web-view": "Alt+Shift+4",
    "focus-side-terminals": "Alt+Shift+5", "focus-pending-requests": "Alt+Shift+P",
    "read-last-output": "Alt+Shift+O", "usage": "Alt+Shift+U", "restart": "Ctrl+Shift+R",
    "switch-agent": "Ctrl+Shift+M", "rename": "Ctrl+Shift+E", "change-icon": "Ctrl+Shift+I",
    "attach-files": "Ctrl+Shift+O", "next-status": "Alt+Shift+PgDn",
    "previous-status": "Alt+Shift+PgUp", "close-session": "Alt+Shift+W",
    "archive": "Ctrl+Shift+A", "unarchive": "Alt+Shift+A", "toggle-tabs": "Alt+Shift+S",
    "open-location": "Ctrl+Shift+L", "reload-page": "F5", "back": "Alt+Left",
    "forward": "Alt+Right", "show-next-tab": "Ctrl+Tab", "show-previous-tab": "Ctrl+Shift+Tab",
    "help": "Alt+Shift+H",
  ]

  @Test("Every shortcut of the table, each on one item, none the system's nor the terminal's")
  func shortcuts() async throws {
    try await withComposedApplication { environment in
      let menus = DesktopMenus(
        model: environment.appModel, surfaces: .all, openURL: { _ in }, quit: {})
      let items = Self.flatten(menus.resolve())
      var shortcuts: [String: DesktopShortcut] = [:]
      for item in items {
        guard let shortcut = item.shortcut else { continue }
        #expect(!shortcut.isReserved, "\(item.id): \(shortcut)")
        // Taken for the whole window, it must not be a key the terminal with the focus would want.
        if shortcut.scope == .window {
          #expect(!shortcut.reachesTerminal, "\(item.id): \(shortcut)")
        }
        let other = shortcuts.first { $0.value == shortcut }?.key
        #expect(other == nil, "\(item.id) and \(other ?? "") both take \(shortcut)")
        shortcuts[item.id] = shortcut
      }
      #expect(shortcuts.mapValues(\.description) == Self.table)
    }
  }

  @Test("Only the commands of the parts ported are shown")
  func surfaces() async throws {
    try await withComposedApplication { environment in
      let menus = DesktopMenus(
        model: environment.appModel, surfaces: .sessionList, openURL: { _ in })
      let menuIDs = menus.resolve().map(\.id)
      #expect(menuIDs == ["view", "session", "help"])
      let ids = Set(Self.flatten(menus.resolve()).map(\.id))
      #expect(ids.isSuperset(of: ["next-session", "previous-session", "session-1", "move-up"]))
      #expect(ids.isSuperset(of: ["unarchive", "help", "troubleshooting"]))
      // A move of status can start an agent or ask first: not without the dialogs and the session.
      #expect(
        ids.isDisjoint(with: [
          "new-session", "rename", "zoom-in", "export-diagnostics", "status", "next-status",
        ]))
    }
  }

  @Test(
    "The commands on tabs are there with the drawer or the web view, whichever is ported (#504)")
  func tabs() async throws {
    try await withComposedApplication { environment in
      let tabs: Set = ["close", "show-next-tab", "show-previous-tab"]
      for surfaces: DesktopSurfaces in [.sideTerminals, .webView] {
        let menus = DesktopMenus(
          model: environment.appModel, surfaces: surfaces, openURL: { _ in })
        #expect(Set(Self.flatten(menus.resolve()).map(\.id)).isSuperset(of: tabs))
      }
      let menus = DesktopMenus(
        model: environment.appModel, surfaces: [.sideTerminals, .agentTerminal],
        openURL: { _ in })
      let ids = Set(Self.flatten(menus.resolve()).map(\.id))
      #expect(
        ids.isSuperset(of: [
          "toggle-side-terminals", "new-terminal", "focus-side-terminals", "toggle-presentation",
          "focus-session",
        ]))
      #expect(ids.isDisjoint(with: ["zoom-in", "copy-as-markdown", "toggle-web-view"]))

      // Both, as the window has them: each command once, whichever has the keyboard.
      let both = DesktopMenus(
        model: environment.appModel, surfaces: [.sideTerminals, .agentTerminal, .webView],
        openURL: { _ in })
      let items = Self.flatten(both.resolve())
      for id in tabs { #expect(items.filter { $0.id == id }.count == 1, "\(id)") }
      // Named for what it can close: a terminal, or a web tab too.
      let close = Self.flatten(menus.resolve()).first { $0.id == "close" }
      #expect(items.first { $0.id == "close" }?.title != close?.title)
      let webIDs = Set(items.map(\.id))
      #expect(
        webIDs.isSuperset(of: ["toggle-side-terminals", "toggle-web-view", "toggle-presentation"]))
    }
  }

  @Test("Bookmarks and moments have their commands with the overview, without the session's (#903)")
  func moments() async throws {
    try await withComposedApplication { environment in
      let menus = DesktopMenus(
        model: environment.appModel, surfaces: .moments, openURL: { _ in })
      let ids = Set(Self.flatten(menus.resolve()).map(\.id))
      #expect(ids.isSuperset(of: ["toggle-bookmark", "next-moment", "previous-moment"]))
      #expect(ids.isDisjoint(with: ["zoom-in", "copy-as-markdown", "next-session"]))
    }
  }

  @Test("The sidebar folds and comes back with its command, without the rest of its column (#881)")
  func foldsSidebar() async throws {
    try await withComposedApplication { environment in
      let layout = environment.appModel.layout
      let menus = DesktopMenus(
        model: environment.appModel, surfaces: .sidebarFold, openURL: { _ in })
      #expect(Self.flatten(menus.resolve()).contains { $0.id == "toggle-sidebar" && $0.isEnabled })
      menus.perform("toggle-sidebar")
      #expect(!layout.columns.isSidebarVisible)
      _ = menus.resolve()
      menus.perform("toggle-sidebar")
      #expect(layout.columns.isSidebarVisible)
    }
  }

  @Test("A shortcut runs its command on the model; a disabled one does nothing")
  func perform() async throws {
    try await withComposedApplication { environment in
      let model = environment.appModel
      let menus = DesktopMenus(model: model, surfaces: .sessionList, openURL: { _ in })
      // The fixture's second session is archived: unarchived by the model's own command, it comes
      // back done; the other, stopped, is moved to done too, and the sidebar shows that column —
      // one column at a time —: the shortcuts have two sessions to go between.
      for session in model.sessions where session.status == .archived {
        await model.restore(session.id)
      }
      for session in model.sessions where session.taskStatus != .done {
        await model.setTaskStatus(.done, for: session.id, restarting: false)
      }
      model.setColumn(.done)
      let displayed = model.displayedSessions
      try #require(displayed.count >= 2)
      _ = menus.resolve()
      menus.perform("session-2")
      #expect(model.selectedSessionID == displayed[1].id)
      _ = menus.resolve()
      menus.perform("session-1")
      #expect(model.selectedSessionID == displayed[0].id)
      _ = menus.resolve()
      menus.perform("next-session")
      #expect(model.selectedSessionID == displayed[1].id)

      // Beyond the sessions shown: disabled, and pressing its shortcut changes nothing.
      let position = displayed.count + 1
      if position <= AppModel.shortcutPositionLimit {
        let item = try #require(
          Self.flatten(menus.resolve()).first { $0.id == "session-\(position)" })
        #expect(!item.isEnabled)
        menus.perform(item.id)
        #expect(model.selectedSessionID == displayed[1].id)
      }
    }
  }

  @Test("Help opens the project's pages")
  func help() async throws {
    try await withComposedApplication { environment in
      let opened = Opened()
      let menus = DesktopMenus(
        model: environment.appModel, surfaces: [], openURL: { opened.urls.append($0) })
      _ = menus.resolve()
      menus.perform("help")
      menus.perform("troubleshooting")
      #expect(opened.urls == [DesktopMenus.issues, DesktopMenus.troubleshooting].compactMap { $0 })
    }
  }

  @Test("No separator at either end of a menu, nor two in a row")
  func tidy() {
    let separator = DesktopMenuItem(
      id: "", title: "", kind: .separator, shortcut: nil, isEnabled: true)
    let item = DesktopMenuItem(id: "a", title: "A", kind: .action, shortcut: nil, isEnabled: true)
    let tidied = DesktopMenus.tidy([separator, item, separator, nil, separator, item, separator])
    #expect(tidied.map(\.kind) == [.action, .separator, .action])
  }

  @Test("Shortcuts as GTK parses them")
  func gtkAccelerators() {
    #expect(DesktopShortcut.command("n").gtkAccelerator == "<Control><Shift>n")
    #expect(DesktopShortcut(.pageDown, .control).gtkAccelerator == "<Control>Page_Down")
    #expect(DesktopShortcut(.character("="), .control).gtkAccelerator == "<Control>equal")
    #expect(DesktopShortcut.option("1").gtkAccelerator == "<Alt><Shift>1")
    #expect(DesktopShortcut(.function(6), .shift).gtkAccelerator == "<Shift>F6")
  }

  @Test("What the system and the terminal keep is reserved")
  func reserved() {
    #expect(DesktopShortcut(.character("w"), .control).isReserved)
    #expect(DesktopShortcut(.character("t"), [.control, .alt]).isReserved)
    #expect(DesktopShortcut.command("c").isReserved)
    #expect(DesktopShortcut.command("u").isReserved)
    #expect(DesktopShortcut(.function(4), .alt).isReserved)
    #expect(DesktopShortcut(.function(10)).isReserved)
    #expect(DesktopShortcut(.tab, .control).isReserved)
    #expect(!DesktopShortcut(.tab, .control).inWebView.isReserved)
    #expect(DesktopShortcut(.function(1)).reachesTerminal)
    #expect(DesktopShortcut(.pageDown, .control).reachesTerminal)
    #expect(DesktopShortcut(.left, .alt).reachesTerminal)
    #expect(!DesktopShortcut(.character("1"), .control).reachesTerminal)
    #expect(!DesktopShortcut(.character("="), .control).reachesTerminal)
    #expect(!DesktopShortcut.option("h").reachesTerminal)
    #expect(!DesktopShortcut.command("n").isReserved)
    #expect(!DesktopShortcut.option("n").isReserved)
  }

  // MARK: -

  @MainActor private final class Opened {
    var urls: [URL] = []
  }

  static func flatten(_ items: [DesktopMenuItem]) -> [DesktopMenuItem] {
    items.flatMap { [$0] + flatten($0.children) }
  }

  /// The sessions a Mac wrote with `FileSessionRepository` (#488), read from VibePersistenceTests.
  private static var macSessions: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("VibePersistenceTests/Fixtures", isDirectory: true)
      .appendingPathComponent("mac-sessions.json")
  }

  private func withComposedApplication(
    _ body: (DesktopEnvironment) async throws -> Void
  ) async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeDesktopMenus-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: data) }
    try FileManager.default.copyItem(
      at: Self.macSessions, to: data.appendingPathComponent("sessions.json"))
    let suite = "polyvibe-desktop-menus-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
        hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite))
    await environment.appModel.load()
    do {
      try await body(environment)
    } catch {
      await environment.shutdown(keepingAgentsRunning: false)
      throw error
    }
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("Enabled or checked, an item keeps its outline; a title changed does not")
  func outline() {
    let item = DesktopMenuItem(
      id: "group-by-folder", title: "Group", kind: .toggle(isOn: true),
      shortcut: .command("g"), isEnabled: false)
    let other = DesktopMenuItem(
      id: "group-by-folder", title: "Group", kind: .toggle(isOn: false),
      shortcut: .command("g"), isEnabled: true)
    let renamed = DesktopMenuItem(
      id: "group-by-folder", title: "Grouped", kind: .toggle(isOn: false),
      shortcut: .command("g"), isEnabled: true)
    #expect(item.outline == other.outline)
    #expect(item.outline != renamed.outline)
  }

}
