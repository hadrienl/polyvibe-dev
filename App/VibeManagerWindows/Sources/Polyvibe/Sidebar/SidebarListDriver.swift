#if os(Linux) || os(Windows)
  import Foundation
  import Observation
  import VibePersistence
  import VibeDomain
  import VibePresentation

  /// What a native list of the sidebar does for the driver (#494): WinUI's `ListView` on Windows,
  /// GTK's `GtkListView` on Linux. Both keep their own rows, which SwiftCrossUI's `List` cannot:
  /// several selected at once, a menu per row, and rows that stay when the lines around them move.
  @MainActor
  protocol SidebarNativeList: AnyObject {
    /// The words of the lines that appeared or changed.
    func setRows(_ rows: [String: SidebarNativeRow])
    /// The lines, in order.
    func setOrder(_ tokens: [String])
    /// The lines selected, as the model has them. A list that already shows them does nothing.
    func setSelection(_ tokens: Set<String>)
    func showMenu(_ entries: [SidebarMenuEntry], at place: SidebarMenuPlace)
  }

  enum SidebarMenuPlace {
    /// In the list's coordinates.
    case point(Double, Double)
    /// Under a row: the keyboard's menu, at the row that has the focus.
    case row(String)
  }

  /// A context menu flattened for a native one: a submenu's entries between its start and its end.
  struct SidebarMenuEntry {
    enum Kind {
      case action
      case toggle(isOn: Bool)
      case separator
      case submenuStart
      case submenuEnd
    }

    let title: String
    let kind: Kind
    let isEnabled: Bool
    /// What the native menu gives back when the entry is chosen.
    let identifier: Int
  }

  /// A line as a native row draws it: words, a colour, an indent.
  struct SidebarNativeRow: Equatable {
    enum Kind: Int32 {
      case session = 0
      case group = 1
      case fold = 2
    }

    var kind: Kind
    var title: String
    var detail = ""
    var status = ""
    /// 0 secondary, 1 active, 2 attention, 3 error.
    var tone: Int32 = 0
    var needsAttention = false
    var colorHex = ""
    var icon: URL?
    var monogram = ""
    /// In the badge, in place of the letter.
    var symbol: Symbol?
    /// The shortcut of a session, the count of a group.
    var trailing = ""
    var indent: Int32 = 0
    var isExpanded = false
    /// A coordinator's children, and what folds them (#914).
    var children: SidebarChildrenRow?
    var accessibilityLabel: String

    /// Only once it is written: a row whose icon comes later is then a row that changed.
    static func file(_ icon: SessionIconID, in icons: FileSessionIconStore) -> URL? {
      let url = icons.fileURL(for: icon)
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    init(_ line: SidebarLine, icons: FileSessionIconStore) {
      switch line.content {
      case .session(let row):
        kind = .session
        title = row.name
        detail = row.detail
        status = row.status
        tone = Self.tone(row.tone)
        needsAttention = row.needsAttention
        colorHex = row.colorHex
        icon = row.iconID.flatMap { Self.file($0, in: icons) }
        monogram = row.monogram
        symbol = Symbol(session: row.symbolName)
        trailing = row.shortcut ?? ""
        indent = row.isChild ? 1 : 0
        children = row.children
        accessibilityLabel = row.accessibilityLabel
      case .group(let row):
        kind = .group
        title = row.title
        detail = row.headline ?? ""
        tone = row.headlineTone.map(Self.tone) ?? 0
        trailing = String(row.count)
        icon = row.iconID.flatMap { Self.file($0, in: icons) }
        isExpanded = row.isExpanded
        accessibilityLabel = row.accessibilityLabel
      case .doneChildren(let row):
        kind = .fold
        title = row.title
        indent = 1
        accessibilityLabel = row.title
      case .draft(let row):
        kind = .session
        title = row.name
        detail = row.status
        colorHex = row.colorHex
        monogram = "+"
        symbol = .add
        accessibilityLabel = row.accessibilityLabel
      case .creation(let row):
        kind = .fold
        title = row.name + " · " + row.status
        accessibilityLabel = row.accessibilityLabel
      }
    }

    private static func tone(_ tone: SidebarTone) -> Int32 {
      switch tone {
      case .secondary: 0
      case .active: 1
      case .attention: 2
      case .error: 3
      }
    }
  }

  /// The keys a native list leaves to the driver.
  enum SidebarListKey {
    /// F2.
    case rename
    /// Escape: back to the session on screen alone.
    case collapse
    /// Ctrl+Shift+Page Up and Page Down: the Mac's ⌥⌘↑ and ⌥⌘↓, without a drag (#494).
    case moveUp
    case moveDown
  }

  /// Between `SidebarPresentation` and a native list: what the model says is given to the list
  /// line by line, what the user does in the list is given to the model.
  ///
  /// It follows the model by Swift's Observation, as `ModelMirror` does, but without SwiftCrossUI
  /// in between: a list of five hundred lines is not laid out again by SwiftCrossUI for a change
  /// of one of them.
  @MainActor
  final class SidebarListDriver {
    enum Source: Equatable {
      /// The column on screen.
      case column
      /// The archived sessions, which the foot of the sidebar opens.
      case archived
    }

    let presentation: SidebarPresentation
    private(set) var source: Source = .column
    private weak var native: (any SidebarNativeList)?
    /// What the list was given, by line.
    private var given: [String: SidebarNativeRow] = [:]
    private var order: [String] = []
    private var selection: Set<String> = []
    /// The archived list's own selection: an archived session is not the one on screen.
    private var archivedSelection: [SidebarLineID] = []
    /// The menu shown last: its commands, by identifier, and the lines it was opened for.
    private var menuCommands: [SidebarCommand] = []
    private var menuLines: [SidebarLineID] = []
    /// Which tracking is current: one is made at each reading, and an older one that fires is
    /// let go.
    private var generation = 0

    private let icons: FileSessionIconStore

    /// The file of a session's icon, once it is written.
    func file(of icon: SessionIconID) -> URL? { SidebarNativeRow.file(icon, in: icons) }

    init(presentation: SidebarPresentation, icons: FileSessionIconStore) {
      self.icons = icons
      self.presentation = presentation
    }

    func attach(_ native: any SidebarNativeList) {
      self.native = native
      given = [:]
      order = []
      selection = []
      refresh()
    }

    #if os(Windows)
      func takeKeyboard() { (native as? WinUISidebarList)?.takeKeyboard() }
    #endif

    func show(_ source: Source) {
      guard source != self.source else { return }
      self.source = source
      archivedSelection = []
      refresh()
    }

    private func read() -> (lines: [SidebarLine], selection: Set<SidebarLineID>) {
      switch source {
      case .column: (presentation.lines, presentation.selection)
      case .archived: (presentation.archivedLines, Set(archivedSelection))
      }
    }

    /// Reads the lines under observation, and gives the list what changed.
    func refresh() {
      generation += 1
      let current = generation
      let (lines, selected) = withObservationTracking {
        read()
      } onChange: { [weak self] in
        // Called as the change begins: the new lines are read once it is made.
        Task { @MainActor in
          guard let self, self.generation == current else { return }
          self.refresh()
        }
      }
      guard let native else { return }
      var changed: [String: SidebarNativeRow] = [:]
      for line in lines {
        let row = SidebarNativeRow(line, icons: icons)
        let token = line.id.token
        if given[token] != row {
          changed[token] = row
          given[token] = row
        }
      }
      if !changed.isEmpty { native.setRows(changed) }
      let tokens = lines.map(\.id.token)
      if tokens != order {
        order = tokens
        native.setOrder(tokens)
      }
      selection = Set(selected.map(\.token))
      native.setSelection(selection)
    }

    // MARK: - From the list

    /// A click, a key or Ctrl+A changed the list's selection. What the model makes of it is shown
    /// back on the next turn: a header is never selected, and a selection the model refuses goes
    /// back to the one it keeps.
    func userSelected(_ tokens: [String], byKeyboard: Bool) {
      let lines = tokens.compactMap(SidebarLineID.init(token:))
      switch source {
      case .column:
        presentation.select(lines, byKeyboard: byKeyboard)
      case .archived:
        archivedSelection = lines.filter { $0.sessionID != nil }
      }
      Task { @MainActor [weak self] in self?.restoreSelection() }
    }

    private func restoreSelection() {
      let (_, selected) = read()
      selection = Set(selected.map(\.token))
      native?.setSelection(selection)
    }

    /// Return, a double click, a click on a header or a fold.
    func activated(_ token: String) {
      guard let line = SidebarLineID(token: token) else { return }
      switch source {
      case .column: presentation.activate(line)
      case .archived: break
      }
    }

    /// A click on a coordinator's count of children: they fold or unfold, the selection stays (#914).
    func childrenToggled(_ token: String) {
      guard source == .column, let line = SidebarLineID(token: token) else { return }
      presentation.perform(.toggleChildren, on: [line])
    }

    /// Left (`isShown` false) or Right on a row; false when the row has no children to fold.
    func showChildren(_ isShown: Bool, of token: String) -> Bool {
      guard source == .column, let line = SidebarLineID(token: token) else { return false }
      return presentation.setChildrenShown(isShown, of: line)
    }

    private var selectedLines: [SidebarLineID] {
      order.filter(selection.contains).compactMap(SidebarLineID.init(token:))
    }

    /// A right click at `point` on `token`, or the keyboard's menu (`point` nil) on the row that
    /// has the focus, `token`, nil when none has it. A row outside the selection has its own menu,
    /// a session's selecting it first, as Windows and GNOME do; a row of the selection, the
    /// selection's.
    func menuRequested(on token: String?, at point: (x: Double, y: Double)?) {
      var lines = selectedLines
      if let token, let line = SidebarLineID(token: token), !selection.contains(token) {
        lines = [line]
        if line.sessionID != nil { userSelected([token], byKeyboard: point == nil) }
      }
      let place: SidebarMenuPlace
      if let point {
        place = .point(point.x, point.y)
      } else if let row = token ?? order.first(where: selection.contains) {
        place = .row(row)
      } else {
        return
      }
      let items = presentation.menu(for: lines)
      guard !items.isEmpty, let native else { return }
      menuLines = lines
      menuCommands = []
      native.showMenu(flatten(items), at: place)
    }

    func menuChosen(_ identifier: Int) {
      guard menuCommands.indices.contains(identifier) else { return }
      presentation.perform(menuCommands[identifier], on: menuLines)
    }

    // MARK: - Dragging a row

    func canDrag(_ token: String) -> Bool {
      source == .column && (SidebarLineID(token: token).map(presentation.canDrag) ?? false)
    }

    func canDrop(_ token: String, on target: String, after: Bool) -> Bool {
      guard source == .column, let line = SidebarLineID(token: token),
        let over = SidebarLineID(token: target)
      else { return false }
      return presentation.dropIndex(of: line, on: over, after: after) != nil
    }

    func dropped(_ token: String, on target: String, after: Bool) {
      guard canDrop(token, on: target, after: after), let line = SidebarLineID(token: token),
        let over = SidebarLineID(token: target)
      else { return }
      presentation.drop(line, on: over, after: after)
    }

    func key(_ key: SidebarListKey) {
      let lines = selectedLines
      switch key {
      case .collapse:
        if source == .column { presentation.collapseSelection() }
      case .rename:
        perform(.rename, on: lines)
      case .moveUp:
        perform(.moveUp, on: lines)
      case .moveDown:
        perform(.moveDown, on: lines)
      }
    }

    /// Runs a command of the lines' menu, if their menu offers it enabled.
    private func perform(_ command: SidebarCommand, on lines: [SidebarLineID]) {
      guard Self.offers(command, in: presentation.menu(for: lines)) else { return }
      presentation.perform(command, on: lines)
    }

    private static func offers(_ command: SidebarCommand, in items: [SidebarMenuItem]) -> Bool {
      items.contains { item in
        (item.command == command && item.isEnabled) || offers(command, in: item.children)
      }
    }

    private func flatten(_ items: [SidebarMenuItem]) -> [SidebarMenuEntry] {
      var entries: [SidebarMenuEntry] = []
      for item in items {
        switch item.kind {
        case .action(let command):
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .action, isEnabled: item.isEnabled,
              identifier: register(command)))
        case .toggle(let command, let isOn):
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .toggle(isOn: isOn), isEnabled: item.isEnabled,
              identifier: register(command)))
        case .separator:
          entries.append(
            SidebarMenuEntry(title: "", kind: .separator, isEnabled: true, identifier: -1))
        case .submenu(let children):
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .submenuStart, isEnabled: item.isEnabled, identifier: -1))
          entries += flatten(children)
          entries.append(
            SidebarMenuEntry(title: "", kind: .submenuEnd, isEnabled: true, identifier: -1))
        }
      }
      return entries
    }

    private func register(_ command: SidebarCommand) -> Int {
      menuCommands.append(command)
      return menuCommands.count - 1
    }
  }
#endif
