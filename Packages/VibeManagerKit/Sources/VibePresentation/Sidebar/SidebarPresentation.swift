import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The sidebar of Windows and Linux (#494), read from `AppModel` as values its views draw and
/// commands they run: the Mac's `SessionSidebar`, `SessionRow`, `SessionGroupHeader` and their
/// menus, without SwiftUI. The order, the groups, the columns, the filter and the selection are the
/// model's; nothing here keeps a copy of them.
///
/// What it offers is what Windows and Linux can show today. A command that asks first — Archive or
/// Close while an agent works, a move that closes it — leaves its question to the model, and the
/// window asks it (`WindowQuestions`).
@MainActor
@Observable
public final class SidebarPresentation {
  public let model: AppModel
  /// The shortcut that selects the session at a position, 1 to 9, when the window has one.
  private let shortcut: (Int) -> String?
  /// What the window does for the sidebar: a folder shown in the file manager, the settings
  /// opened. Without one, its command is not offered.
  public var revealFolder: (@MainActor (String) -> Void)?
  public var openSettings: (@MainActor () -> Void)?
  /// The group whose name is being edited. A session's is the model's (`renaming`).
  public private(set) var renamingGroup: SessionFolderKey?

  public init(model: AppModel, shortcut: @escaping (Int) -> String? = { _ in nil }) {
    self.model = model
    self.shortcut = shortcut
  }

  // MARK: - Lines

  /// The column on screen as the list draws it: the sessions, cut into groups when the user asked
  /// for them, each header followed by its sessions unless it is folded, and after a coordinator's
  /// children the line that shows its done ones.
  public var lines: [SidebarLine] {
    let positions = Dictionary(
      uniqueKeysWithValues: model.displayedSessions.prefix(AppModel.shortcutPositionLimit)
        .enumerated().map { ($0.element.id, $0.offset + 1) })
    let parents = Set(model.sessions.compactMap { $0.coordination?.coordinatorID })
    func rows(_ sessions: [WorkSession]) -> [SidebarLine] {
      SidebarItem.items(of: sessions) {
        parents.contains($0) ? model.doneChildren(ofCoordinator: $0) : nil
      }.map { item in
        switch item {
        case .session(let session):
          return SidebarLine(
            id: .session(session.id),
            content: .session(listedRow(session, position: positions[session.id])))
        case .doneChildren(let coordinator, let done):
          return SidebarLine(
            id: .doneChildren(coordinator),
            content: .doneChildren(
              SidebarDoneChildrenRow(
                coordinator: coordinator,
                title: SidebarWording.doneChildren(done.count, isShown: done.isShown),
                isShown: done.isShown)))
        }
      }
    }
    let pending = pendingLines
    switch model.sidebarContent {
    case .flat(let sessions):
      return pending + rows(sessions)
    case .grouped(let groups):
      return pending
        + groups.flatMap { group -> [SidebarLine] in
          let isExpanded = model.isExpanded(group)
          let line = SidebarLine(
            id: .group(group.foldKey), content: .group(header(group, isExpanded: isExpanded)))
          return [line] + (isExpanded ? rows(group.sessions) : [])
        }
    }
  }

  /// The drafts, then the session on its way, over the column as on the Mac.
  private var pendingLines: [SidebarLine] {
    var lines = model.newSessionDrafts.map { draft in
      let name =
        draft.draft.trimmedName.isEmpty ? draft.placeholderName : draft.draft.trimmedName
      return SidebarLine(
        id: SidebarLineID(draft: draft),
        content: .draft(
          Self.pendingRow(
            name, status: CreationWording.draft, appearance: draft.draft.effectiveAppearance)))
    }
    if let creation = model.creationRow {
      lines.append(
        SidebarLine(
          id: .creation,
          content: .creation(
            Self.pendingRow(
              creation.name, status: CreationWording.progress(creation.phase),
              appearance: creation.appearance))))
    }
    return lines
  }

  private static func pendingRow(
    _ name: String, status: String, appearance: SessionAppearance
  ) -> SidebarPendingRow {
    SidebarPendingRow(
      name: name, status: status, colorHex: appearance.colorHex,
      accessibilityLabel: "\(name), \(status)")
  }

  private func draftFor(_ line: SidebarLineID) -> NewSessionModel? {
    model.newSessionDrafts.first { SidebarLineID(draft: $0) == line }
  }

  /// What a session's line says, for the head of the session itself.
  public func row(of session: WorkSession) -> SidebarSessionRow { row(session, position: nil) }

  /// A session's row in its column: a coordinator's says what its children do as well, to a screen
  /// reader too, whether they show or not (#914).
  private func listedRow(_ session: WorkSession, position: Int?) -> SidebarSessionRow {
    var listed = row(session, position: position)
    listed.children = childrenRow(of: session)
    if let children = listed.children {
      listed.accessibilityLabel += ", " + children.words
      if children.action != nil {
        listed.accessibilityLabel +=
          ", " + SidebarWording.folding(isExpanded: children.isExpanded)
      }
    }
    return listed
  }

  private func childrenRow(of session: WorkSession) -> SidebarChildrenRow? {
    guard model.showsAsCoordinator(session) else { return nil }
    let summary = model.summary(ofCoordinator: session.id)
    let isExpanded = model.isExpanded(coordinator: session.id)
    let call = model.coordination.calls[session.id]
    let words: String
    if call != nil {
      words = SidebarWording.callingYou
    } else if summary.needingUser > 0 {
      words = SidebarWording.needYou(summary.needingUser)
    } else if summary.count == 0 {
      words = SidebarWording.coordinator
    } else {
      let count = SidebarWording.children(summary.count)
      words =
        summary.running > 0 ? "\(count) · \(SidebarWording.running(summary.running))" : count
    }
    let action = summary.count > 0 ? SidebarWording.toggleChildren(isExpanded: isExpanded) : nil
    return SidebarChildrenRow(
      words: words, needsAttention: call != nil || summary.needingUser > 0,
      isExpanded: isExpanded, action: action,
      tooltip: call.map { DisplaySafeText.visible($0) } ?? action ?? "")
  }

  private func row(_ session: WorkSession, position: Int?) -> SidebarSessionRow {
    let status =
      model.isRestoring(session.id) ? .restoring : model.statusPresentation(for: session)
    let appearance = model.displayedAppearance(of: session)
    var detail = session.agent.map { AgentNaming.name(of: $0.providerID, names: model.agentNames) }
    // A child is listed in its coordinator's column: its own is said here (#352).
    let parent = model.coordinator(of: session)
    if let parent, parent.taskStatus != session.taskStatus {
      let own = String(localized: session.taskStatus.label)
      detail = detail.map { "\($0) · \(own)" } ?? own
    }
    return SidebarSessionRow(
      id: session.id,
      name: session.name,
      detail: detail ?? "",
      status: String(localized: status.label),
      tone: model.isRestoring(session.id) ? .secondary : SidebarTone(status.severity),
      needsAttention: status.needsAttention,
      colorHex: appearance.colorHex,
      symbolName: appearance.symbolName,
      iconID: appearance.iconID,
      monogram: Self.monogram(of: session.name),
      shortcut: position.flatMap(shortcut),
      isChild: parent != nil,
      accessibilityLabel: SessionStatusPresentation.accessibilityLabel(
        for: session, status: status, labels: model.agentLabels))
  }

  private func header(_ group: SessionGroup, isExpanded: Bool) -> SidebarGroupRow {
    let summary = model.summary(of: group)
    let containsSelection =
      !isExpanded && group.sessions.contains { $0.id == model.selectedSessionID }
    return SidebarGroupRow(
      key: group.foldKey,
      title: group.id == nil ? SidebarWording.noFolder : group.title,
      count: model.count(of: group),
      isExpanded: isExpanded,
      canFold: model.canFold,
      isMissing: group.isMissing,
      headline: summary.headline.map { String(localized: $0.label) },
      headlineTone: summary.headline.map { SidebarTone($0.severity) },
      iconID: group.id == nil
        ? nil
        : group.sessions.lazy.compactMap { self.model.displayedAppearance(of: $0).iconID }.first,
      accessibilityLabel: SessionGroupStatus.accessibilityLabel(
        for: group, count: model.count(of: group), summary: summary, isExpanded: isExpanded,
        containsSelection: containsSelection))
  }

  /// The first letter of the name, the badge's mark where the Mac draws a symbol.
  static func monogram(of name: String) -> String {
    let letter = name.first { $0.isLetter || $0.isNumber }
    return letter.map { String($0).uppercased() } ?? "•"
  }

  /// The archived sessions, last archived first, as the list at the foot of the sidebar shows
  /// them: the search and the facets narrow it like a column.
  public var archivedLines: [SidebarLine] {
    model.archivedSessions.map { session in
      let base = row(session, position: nil)
      let date = session.archivedAt.map { $0.interfaceText(date: .abbreviated, time: .omitted) }
      return SidebarLine(
        id: .session(session.id),
        content: .session(
          SidebarSessionRow(
            id: base.id, name: base.name, detail: date ?? base.detail,
            status: String(localized: SessionTaskStatus.archived.label), tone: .secondary,
            needsAttention: false, colorHex: base.colorHex, symbolName: base.symbolName,
            iconID: base.iconID,
            monogram: base.monogram,
            shortcut: nil, isChild: false, accessibilityLabel: base.accessibilityLabel)))
    }
  }

  // MARK: - Around the list

  public var tabs: [SidebarColumnTab] {
    let current = model.filter.column
    return SessionTaskStatus.columns.map { column in
      let summary = model.summary(of: column)
      let title = String(localized: column.label)
      return SidebarColumnTab(
        column: column, title: title, count: summary.count,
        needsAttention: summary.needsAttention, isSelected: column == current,
        accessibilityLabel: SidebarWording.tab(
          title, count: summary.count, needsAttention: summary.needsAttention))
    }
  }

  public var footer: SidebarFooter {
    let filter = model.filter
    return SidebarFooter(
      sortTitle: String(localized: filter.sort.label),
      isGrouped: model.sidebarMode == .byFolder,
      isNarrowing: filter.isNarrowing,
      groupingTitle: SidebarWording.groupByFolder,
      clearFilterTitle: SidebarWording.clearFilter,
      archivedTitle: SidebarWording.archived(model.archivedSessions.count))
  }

  public var searchText: String { model.searchText }
  /// The same, for the field it is typed in: SwiftCrossUI reads it while it lays the window out, and
  /// would lay all of it out again at each letter (#924).
  public var typedSearchText: String { model.unobservedSearchText }
  public var searchPlaceholder: String { SidebarWording.searchSessions }
  public var listName: String { SidebarWording.sessions }
  public var noArchivedSession: String { SidebarWording.noArchivedSession }

  public var emptyState: SidebarEmptyState? {
    guard model.visibleSessions.isEmpty, model.creationRow == nil,
      model.newSessionDrafts.isEmpty
    else { return nil }
    let column = model.filter.column
    let name = String(localized: column.label)
    if model.filter.isNarrowing {
      return SidebarEmptyState(
        title: SidebarWording.noMatchingSession, message: SidebarWording.noMatch(in: name),
        clearFilterTitle: SidebarWording.clearFilter)
    }
    return SidebarEmptyState(
      title: name, message: SidebarWording.empty(column), clearFilterTitle: nil)
  }

  /// The sort, the agents and the folders to filter on, as the Mac's foot menu lists them.
  public var footerMenu: [SidebarMenuItem] {
    let filter = model.filter
    var items = [
      SidebarMenuItem(
        title: SidebarWording.sortBy,
        kind: .submenu(
          SessionSort.allCases.map { sort in
            SidebarMenuItem(
              title: String(localized: sort.label),
              kind: .toggle(.sort(sort), isOn: filter.sort == sort))
          }))
    ]
    let providers = model.availableProviderIDs
    if !providers.isEmpty {
      items.append(
        SidebarMenuItem(
          title: SidebarWording.agent,
          kind: .submenu(
            providers.map { id in
              SidebarMenuItem(
                title: AgentNaming.name(of: id, names: model.agentNames),
                kind: .toggle(.agentFacet(id), isOn: filter.agentProviderIDs.contains(id)))
            })))
    }
    let folders = model.availableRepositoryPaths
    if !folders.isEmpty {
      let any = SidebarMenuItem(
        title: SidebarWording.anyFolder,
        kind: .toggle(.folderFacet(nil), isOn: filter.repositoryPath == nil))
      items.append(
        SidebarMenuItem(
          title: SidebarWording.folder,
          kind: .submenu(
            [any]
              + folders.map { path in
                SidebarMenuItem(
                  title: QuickOpenPresentation.abbreviated(path),
                  kind: .toggle(.folderFacet(path), isOn: filter.repositoryPath == path))
              })))
    }
    items.append(
      SidebarMenuItem(
        title: SidebarWording.groupByFolder,
        kind: .toggle(.toggleGrouping, isOn: model.sidebarMode == .byFolder)))
    if filter.isNarrowing {
      items += [
        .separator, SidebarMenuItem(title: SidebarWording.clearFilter, kind: .action(.clearFilter)),
      ]
    }
    // The Mac's button at the head of the Done column, and only there (#405).
    if filter.column == .done, model.archiveRules != nil, openSettings != nil {
      items += [
        .separator,
        SidebarMenuItem(title: SidebarWording.automaticArchive, kind: .action(.archiveRules)),
      ]
    }
    return items
  }

  public func choose(_ column: SessionTaskStatus) {
    model.chooseColumn(column)
  }

  public func setSearchText(_ text: String) {
    guard text != model.filter.searchText else { return }
    model.setSearchText(text)
  }

  // MARK: - Selection

  /// What the list draws as selected: the sessions selected, or the one on screen.
  public var selection: Set<SidebarLineID> {
    if model.isPresentingNewSession, let draft = model.newSessionModel {
      return [SidebarLineID(draft: draft)]
    }
    return Set(model.selectedSessionIDs.map { SidebarLineID.session($0) })
  }

  /// What the list asks for after a click, a Ctrl-click, a Shift-click, Ctrl+A, or an arrow key
  /// (`byKeyboard`). Headers and folds are never selected: only the sessions among the lines count.
  public func select(_ lines: [SidebarLineID], byKeyboard: Bool) {
    let ids = Set(lines.compactMap(\.sessionID))
    if ids.isEmpty, let draft = lines.lazy.compactMap(draftFor).first {
      if !model.isPresentingNewSession || draft !== model.newSessionModel {
        model.showNewSessionDraft(draft, takingKeyboard: !byKeyboard)
      }
      return
    }
    guard !ids.isEmpty, ids != model.selectedSessionIDs else { return }
    model.selectFromList(ids, byKeyboard: byKeyboard)
  }

  /// Return or a double-click: a header folds or unfolds, a fold shows or hides the done children,
  /// a session takes the keyboard when it can.
  public func activate(_ line: SidebarLineID) {
    switch line {
    case .group(let key):
      guard let group = groupFor(key), model.canFold else { return }
      model.setExpanded(!model.isExpanded(group), group: group)
    case .doneChildren(let coordinator):
      let isShown = model.doneChildren(ofCoordinator: coordinator)?.isShown ?? false
      model.setShowingDoneChildren(!isShown, coordinator: coordinator)
    case .draft:
      if let draft = draftFor(line) { model.showNewSessionDraft(draft) }
    case .creation:
      break
    case .session:
      _ = model.focusSession()
    }
  }

  /// Left and Right on a coordinator's row fold and unfold its children, the keyboard's way to what
  /// a click on their count does (#914). False on any other row, which leaves the key to the list.
  public func setChildrenShown(_ isShown: Bool, of line: SidebarLineID) -> Bool {
    guard let id = line.sessionID, !model.children(of: id).isEmpty else { return false }
    if model.isExpanded(coordinator: id) != isShown {
      model.setExpanded(isShown, coordinator: id)
    }
    return true
  }

  /// Escape: back to the session on screen alone.
  public func collapseSelection() {
    model.collapseSelection()
  }

  /// The group of a line, or of the name being edited, even when the disk has said since where its
  /// folder really is.
  private func groupFor(_ key: SessionFolderKey) -> SessionGroup? {
    let current = model.currentFolder(key)
    return model.groups.first { $0.foldKey == current }
  }

  private func sessionFor(_ id: SessionID) -> WorkSession? {
    model.sessions.first { $0.id == id }
  }

  // MARK: - Menus

  /// The menu of the lines a right click, Shift+F10 or the menu key reached: a header's, one
  /// session's, or the commands on several (#77).
  public func menu(for lines: [SidebarLineID]) -> [SidebarMenuItem] {
    if lines.count == 1, case .group(let key) = lines[0], let group = groupFor(key) {
      return groupMenu(group)
    }
    let ids = lines.compactMap(\.sessionID)
    if ids.count == 1, let session = sessionFor(ids[0]) {
      return sessionMenu(session)
    }
    if ids.count > 1 {
      return batchMenu(ordered(ids))
    }
    return []
  }

  /// In the order the sidebar draws them, which is the order the commands go through them.
  private func ordered(_ ids: [SessionID]) -> [SessionID] {
    let wanted = Set(ids)
    let drawn = model.displayedSessions.map(\.id).filter { wanted.contains($0) }
    return drawn + ids.filter { !drawn.contains($0) }
  }

  private func sessionMenu(_ session: WorkSession) -> [SidebarMenuItem] {
    var items: [SidebarMenuItem] = []
    if model.canEditIdentity(of: session.id) {
      items += [
        SidebarMenuItem(title: SidebarWording.rename, kind: .action(.rename)),
        SidebarMenuItem(title: SidebarWording.changeIcon, kind: .action(.changeIcon)),
        SidebarMenuItem(title: SidebarWording.changeTheme, kind: .action(.changeTheme)),
        .separator,
      ]
    }
    if model.canSwitchAgent(session) {
      items += [
        SidebarMenuItem(title: SidebarWording.switchAgent, kind: .action(.switchAgent)),
        .separator,
      ]
    }
    if session.taskStatus != .archived {
      let statuses = SessionTaskStatus.columns.map { status in
        SidebarMenuItem(
          title: String(localized: status.label),
          kind: .toggle(.setStatus(status), isOn: session.taskStatus == status))
      }
      items += [
        SidebarMenuItem(title: SidebarWording.status, kind: .submenu(statuses)), .separator,
      ]
    }
    if model.canReorder {
      items += [
        SidebarMenuItem(
          title: SidebarWording.moveUp, kind: .action(.moveUp),
          isEnabled: model.canMove(session.id, by: -1)),
        SidebarMenuItem(
          title: SidebarWording.moveDown, kind: .action(.moveDown),
          isEnabled: model.canMove(session.id, by: 1)),
        .separator,
      ]
    }
    if model.showsAsCoordinator(session), !model.children(of: session.id).isEmpty {
      items.append(
        SidebarMenuItem(
          title: SidebarWording.toggleChildren(
            isExpanded: model.isExpanded(coordinator: session.id)),
          kind: .action(.toggleChildren)))
    }
    if model.canRestart(session) {
      items.append(
        SidebarMenuItem(title: model.restartTitle(for: session), kind: .action(.restart)))
    }
    if model.canClose(session) {
      items.append(SidebarMenuItem(title: SidebarWording.closeSession, kind: .action(.close)))
    }
    if model.canArchive(session) {
      items.append(
        SidebarMenuItem(
          title: SidebarWording.archive(asks: model.archiveAsks(session)),
          kind: .action(.archive)))
    }
    if model.canRestore(session) {
      items.append(SidebarMenuItem(title: SidebarWording.unarchive, kind: .action(.unarchive)))
    }
    return Self.tidy(items)
  }

  private func batchMenu(_ ids: [SessionID]) -> [SidebarMenuItem] {
    var items: [SidebarMenuItem] = []
    let moves = SessionTaskStatus.columns
      .map { model.batchPlan(.move(to: $0), for: ids) }
      .filter { !$0.isEmpty }
      .map { plan in
        SidebarMenuItem(
          title: model.batchTitle(for: plan), kind: .action(.batch(plan.action)))
      }
    if !moves.isEmpty {
      items += [SidebarMenuItem(title: SidebarWording.status, kind: .submenu(moves)), .separator]
    }
    for action in [SessionBatchAction.restart, .close, .archive, .unarchive] {
      let plan = model.batchPlan(action, for: ids)
      if !plan.isEmpty {
        items.append(
          SidebarMenuItem(title: model.batchTitle(for: plan), kind: .action(.batch(action))))
      }
    }
    return Self.tidy(items)
  }

  private func groupMenu(_ group: SessionGroup) -> [SidebarMenuItem] {
    var items: [SidebarMenuItem] = []
    let creation = model.newSessionAvailability(
      in: group, isRenaming: renamingGroup == group.foldKey)
    if creation.isShown {
      items += [
        SidebarMenuItem(
          title: SidebarWording.newSession, kind: .action(.newSession),
          isEnabled: creation.isEnabled),
        .separator,
      ]
    }
    if group.id != nil {
      items.append(SidebarMenuItem(title: SidebarWording.renameGroup, kind: .action(.renameGroup)))
      if group.isRenamed {
        items.append(
          SidebarMenuItem(title: SidebarWording.useFolderName, kind: .action(.useFolderName)))
      }
    }
    items.append(
      SidebarMenuItem(
        title: SidebarWording.toggleGroup(isExpanded: model.isExpanded(group)),
        kind: .action(.toggleGroup), isEnabled: model.canFold))
    if group.id != nil, SessionInspector.offersFolderUsage(in: model) {
      items.append(SidebarMenuItem(title: UsageWording.folderUsage, kind: .action(.folderUsage)))
    }
    if group.id != nil, model.canReorder {
      items += [
        .separator,
        SidebarMenuItem(
          title: SidebarWording.moveGroupUp, kind: .action(.moveGroupUp),
          isEnabled: model.canMoveGroup(group, by: -1)),
        SidebarMenuItem(
          title: SidebarWording.moveGroupDown, kind: .action(.moveGroupDown),
          isEnabled: model.canMoveGroup(group, by: 1)),
      ]
    }
    if group.id != nil, revealFolder != nil {
      items += [
        .separator,
        SidebarMenuItem(
          title: SidebarWording.showInFolder, kind: .action(.reveal), isEnabled: !group.isMissing),
      ]
    }
    return Self.tidy(items)
  }

  /// No separator first, last, or twice in a row.
  static func tidy(_ items: [SidebarMenuItem]) -> [SidebarMenuItem] {
    var result: [SidebarMenuItem] = []
    for item in items {
      if item.kind == .separator, result.last.map({ $0.kind == .separator }) ?? true { continue }
      result.append(item)
    }
    while result.last?.kind == .separator { result.removeLast() }
    return result
  }

  // MARK: - Commands

  /// Runs a command of a menu on the lines it was opened for. Asynchronous ones go on as tasks,
  /// as the Mac's menus run them.
  public func perform(_ command: SidebarCommand, on lines: [SidebarLineID]) {
    let ids = lines.compactMap(\.sessionID)
    let first = ids.first
    let model = model
    switch command {
    case .newSession:
      guard let key = groupKey(lines), let group = groupFor(key) else { return }
      model.beginNewSession(in: group)
    case .switchAgent:
      guard let first else { return }
      model.beginAgentSwitch(first)
    case .rename:
      guard let first else { return }
      renamingGroup = nil
      model.beginRename(first, in: .sidebar)
    case .renameGroup:
      guard let key = groupKey(lines), groupFor(key)?.id != nil else { return }
      model.cancelRename()
      renamingGroup = key
    case .useFolderName:
      guard let key = groupKey(lines), let group = groupFor(key) else { return }
      model.dismissFolderLabelFailure()
      Task { await model.rename(group, to: "") }
    case .toggleGroup:
      if let key = groupKey(lines) { activate(.group(key)) }
    case .toggleChildren:
      guard let first else { return }
      model.setExpanded(!model.isExpanded(coordinator: first), coordinator: first)
    case .moveUp, .moveDown:
      guard let first else { return }
      let offset = command == .moveUp ? -1 : 1
      Task { await model.move(first, by: offset) }
    case .moveGroupUp, .moveGroupDown:
      guard let key = groupKey(lines), let group = groupFor(key) else { return }
      let offset = command == .moveGroupUp ? -1 : 1
      Task { await model.moveGroup(group, by: offset) }
    case .folderUsage:
      // Its popover follows the model, which reads the folder's transcripts while it is open.
      if let key = groupKey(lines), groupFor(key)?.id != nil { model.usage?.presentedFolder = key }
    case .reveal:
      guard let key = groupKey(lines), let folder = groupFor(key)?.id else { return }
      revealFolder?(folder.path)
    case .changeIcon:
      guard let first else { return }
      renamingGroup = nil
      model.beginAppearanceEditing(first, in: .sidebar)
    case .changeTheme:
      guard let first else { return }
      renamingGroup = nil
      model.beginThemeEditing(first, in: .sidebar)
    case .restart:
      guard let first else { return }
      Task { await model.restart(first) }
    case .archiveRules:
      model.showArchiveRulesSettings()
      openSettings?()
    case .setStatus(let status):
      guard let first, let session = sessionFor(first), session.taskStatus != status else {
        return
      }
      Task { await model.setTaskStatus(status, for: first) }
    case .close:
      guard let first else { return }
      Task { await model.requestClose(first) }
    case .archive:
      guard let first else { return }
      Task { await model.requestArchive(first) }
    case .unarchive:
      guard let first else { return }
      Task { await model.restore(first) }
    case .batch(let action):
      let plan = model.batchPlan(action, for: ordered(ids))
      guard !plan.isEmpty else { return }
      Task { await model.requestBatch(plan) }
    case .sort(let sort):
      model.setSort(sort)
    case .agentFacet(let id):
      model.toggleProviderFacet(id)
    case .folderFacet(let path):
      model.setRepositoryFacet(path)
    case .clearFilter:
      model.clearNarrowing()
    case .toggleGrouping:
      model.toggleGrouping()
    }
  }

  private func groupKey(_ lines: [SidebarLineID]) -> SessionFolderKey? {
    for line in lines {
      if case .group(let key) = line { return key }
    }
    return nil
  }

  // MARK: - Renaming

  /// The name being edited, in the bar above the list.
  public var rename: SidebarRename? {
    if let key = renamingGroup, let group = groupFor(key) {
      return SidebarRename(
        target: .group(key), name: group.title, placeholder: SidebarWording.groupName,
        confirmTitle: SidebarWording.rename, cancelTitle: SidebarWording.cancel)
    }
    guard let editing = model.renaming, let session = sessionFor(editing.sessionID) else {
      return nil
    }
    return SidebarRename(
      target: .session(session.id), name: session.name, placeholder: SidebarWording.name,
      confirmTitle: SidebarWording.rename, cancelTitle: SidebarWording.cancel)
  }

  /// Return: the name typed is kept. Returns why it is refused, the field staying open; `nil`
  /// once it is written. A group given an empty name, or its folder's, takes its folder's back.
  public func commitRename(_ text: String) async -> String? {
    guard let rename else { return nil }
    switch rename.target {
    case .session(let id):
      return await model.commitRename(id, to: text)?.errorDescription
    case .group(let key):
      guard let group = groupFor(key), FolderLabel.normalized(text) != group.customName else {
        renamingGroup = nil
        return nil
      }
      // A failure is told by the field, which stays open: not again by `notice`.
      model.dismissFolderLabelFailure()
      await model.rename(group, to: text == group.folderName ? "" : text)
      if let failure = model.folderLabelFailure {
        model.dismissFolderLabelFailure()
        return failure
      }
      if renamingGroup == key { renamingGroup = nil }
      return nil
    }
  }

  /// Escape: the name stays as it was.
  public func cancelRename() {
    renamingGroup = nil
    model.cancelRename()
  }

  // MARK: - What a command could not do

  /// A group's name that could not be given back, or the report of a batch: there is one only
  /// when some session was left as it was.
  public var notice: SidebarNotice? {
    if let failure = model.folderLabelFailure {
      return SidebarNotice(
        title: SidebarWording.groupNotRenamed, message: failure, dismissTitle: SidebarWording.ok)
    }
    if let report = model.batchReport {
      let lines = report.lines.map { line in
        line.suggestion.map { line.text + "\n" + $0 } ?? line.text
      }
      return SidebarNotice(
        title: report.message, message: lines.joined(separator: "\n\n"),
        dismissTitle: SidebarWording.ok)
    }
    return nil
  }

  public func dismissNotice() {
    if model.folderLabelFailure != nil {
      model.dismissFolderLabelFailure()
    } else {
      model.dismissBatchReport()
    }
  }

  // MARK: - The question of a batch

  /// The question a command on several sessions asks, worded by the model (#77).
  public var question: SidebarQuestion? {
    guard let confirmation = model.pendingBatch else { return nil }
    var answers: [SidebarQuestion.Answer] = []
    if let title = confirmation.withoutRestartTitle {
      answers.append(.init(kind: .withoutRestart, title: title))
    }
    answers.append(.init(kind: .confirm, title: confirmation.confirmTitle))
    if let title = confirmation.keepOpenTitle {
      answers.append(.init(kind: .keepOpen, title: title))
    }
    if let title = confirmation.summarizeTitle {
      answers.append(.init(kind: .summarize, title: title))
    }
    answers.append(.init(kind: .cancel, title: SidebarWording.cancel))
    return SidebarQuestion(
      title: confirmation.title, message: confirmation.message, answers: answers)
  }

  /// The answer given. The question is taken from the model before anything runs, as the Mac's
  /// dialogs take it (`confirmBatch`).
  public func answer(_ kind: SidebarQuestion.Answer.Kind, askAgain: Bool = true) {
    guard let confirmation = model.pendingBatch else { return }
    let model = model
    switch kind {
    case .cancel:
      model.cancelBatch()
    case .confirm:
      Task { await model.confirmBatch(confirmation, askAgain: askAgain) }
    case .withoutRestart:
      Task { await model.confirmBatch(confirmation, askAgain: askAgain, restarting: false) }
    case .keepOpen:
      Task { await model.confirmBatch(confirmation, askAgain: askAgain, closing: false) }
    case .summarize:
      Task { await model.confirmBatch(confirmation, askAgain: askAgain, summarizing: true) }
    }
  }
}
