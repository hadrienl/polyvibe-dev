import Foundation
import Observation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeDesktopComposition
@testable import VibePresentation

/// The sidebar of Windows and Linux (#494), read from the application composed for real: sessions
/// a Mac wrote, copied into several columns and folders.
@MainActor
@Suite("The sidebar outside the Mac")
struct SidebarPresentationTests {
  private static var macSessions: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("VibePersistenceTests/Fixtures", isDirectory: true)
      .appendingPathComponent("mac-sessions.json")
  }

  /// A store of `count` sessions made from the fixture's, closed, spread over `columns` and over
  /// three folders, named "Session 1"… With `children`, that many after the first one are its children.
  private static func store(
    count: Int, columns: [String] = ["doing"], children: Int = 0, in data: URL
  ) throws {
    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: macSessions))
    guard var document = fixture as? [String: Any],
      let sessions = document["sessions"] as? [[String: Any]], sessions.count > 1
    else { throw CocoaError(.fileReadCorruptFile) }
    let template = sessions[1]
    let first = UUID().uuidString
    document["sessions"] = (0..<count).map { index -> [String: Any] in
      var session = template
      session["id"] = index == 0 ? first : UUID().uuidString
      if children > 0, index <= children {
        session["coordination"] =
          index == 0 ? ["role": "coordinator"] : ["role": "child", "coordinator": first]
      }
      session["name"] = "Session \(index + 1)"
      session["rank"] = index
      session["taskStatus"] = columns[index % columns.count]
      var lifecycle = template["lifecycle"] as? [String: Any] ?? [:]
      // One minute apart, the first one last at work: listed in their order.
      if children > 0 { lifecycle["updatedAt"] = "2026-09-21T15:\(59 - index):00.000Z" }
      lifecycle["status"] = "closed"
      lifecycle["closedAt"] = lifecycle["updatedAt"]
      session["lifecycle"] = lifecycle
      var repository = (template["repositories"] as? [[String: Any]])?.first ?? [:]
      repository["id"] = UUID().uuidString
      repository["path"] = "/projects/folder-\(index % 3)"
      repository.removeValue(forKey: "git")
      session["repositories"] = [repository]
      session.removeValue(forKey: "statusHistory")
      return session
    }
    try JSONSerialization.data(withJSONObject: document)
      .write(to: data.appendingPathComponent("sessions.json"))
  }

  static func environment(
    count: Int, columns: [String] = ["doing"], crashKeeper: (any CrashFileKeeper)? = nil
  ) async throws -> (DesktopEnvironment, SidebarPresentation, cleanUp: () -> Void) {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSidebar-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try store(count: count, columns: columns, in: data)
    let suite = "polyvibe-sidebar-tests-\(UUID().uuidString)"
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
        hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite),
      crashKeeper: crashKeeper)
    await environment.appModel.load()
    let sidebar = SidebarPresentation(model: environment.appModel) { "Ctrl+\($0)" }
    return (
      environment, sidebar,
      {
        try? FileManager.default.removeItem(at: data)
        UserDefaults.standard.removePersistentDomain(forName: suite)
      }
    )
  }

  /// The application on `data`, with the stand-in agent, as a launch composes it.
  private static func launch(on data: URL, suite: String) async -> (
    DesktopEnvironment, SidebarPresentation
  ) {
    var variables = ProcessInfo.processInfo.environment
    variables["VIBE_DATA_DIRECTORY"] = data.path
    variables["VIBE_TERMINAL_HOST"] = "off"
    variables["VIBE_ENABLE_MOCK_AGENT"] = "only"
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: variables, hostLaunch: .none, defaultsSuite: suite))
    await environment.appModel.load()
    return (environment, SidebarPresentation(model: environment.appModel))
  }

  private func children(_ line: SidebarLine?) -> SidebarChildrenRow? {
    guard case .session(let row)? = line?.content else { return nil }
    return row.children
  }

  private func label(_ line: SidebarLine?) -> String {
    guard case .session(let row)? = line?.content else { return "" }
    return row.accessibilityLabel
  }

  /// Waits for what a command started as a task.
  private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<400 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(25))
    }
    return condition()
  }

  private func names(_ lines: [SidebarLine]) -> [String] {
    lines.compactMap {
      if case .session(let row) = $0.content { return row.name }
      return nil
    }
  }

  @Test("A line's identifier goes through a native list's string and back")
  func tokens() {
    let session = SessionID()
    let lines: [SidebarLineID] = [
      .session(session), .doneChildren(session), .group(SessionFolderKey(path: "/a b/c:d")),
      .group(SessionFolderKey(path: "")),
    ]
    for line in lines {
      #expect(SidebarLineID(token: line.token) == line)
    }
    #expect(SidebarLineID(token: "x:1") == nil)
    #expect(SidebarLineID(token: "s:not-a-uuid") == nil)
  }

  @Test("The column on screen is listed, the tabs count every column", .timeLimit(.minutes(2)))
  func columns() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(
      count: 8, columns: ["doing", "todo", "waiting", "done"])
    defer { cleanUp() }
    let model = environment.appModel
    #expect(model.filter.column == .doing)
    #expect(names(sidebar.lines) == model.displayedSessions.map(\.name))
    #expect(sidebar.lines.count == 2)
    #expect(sidebar.tabs.map(\.count) == [2, 2, 2, 2])
    #expect(sidebar.tabs.first { $0.isSelected }?.column == .doing)
    // The first nine rows say the shortcut that selects them.
    if case .session(let row) = sidebar.lines[0].content {
      #expect(row.shortcut == "Ctrl+1")
      #expect(row.monogram == "S")
      #expect(!row.symbolName.isEmpty)
      #expect(!row.accessibilityLabel.isEmpty)
    } else {
      Issue.record("The first line is not a session.")
    }

    sidebar.choose(.todo)
    #expect(model.filter.column == .todo)
    #expect(names(sidebar.lines).count == 2)

    sidebar.setSearchText("Session 1")
    #expect(sidebar.footer.isNarrowing)
    // "Session 1" and none other among To Do's "Session 2" and "Session 6".
    #expect(sidebar.emptyState?.clearFilterTitle != nil)
    sidebar.perform(.clearFilter, on: [])
    #expect(!sidebar.footer.isNarrowing)
    #expect(sidebar.emptyState == nil)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("Grouped by folder: a header per folder, folded by activating it", .timeLimit(.minutes(2)))
  func groups() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 9)
    defer { cleanUp() }
    let model = environment.appModel
    sidebar.perform(.toggleGrouping, on: [])
    #expect(model.sidebarMode == .byFolder)
    let headers = sidebar.lines.filter { !$0.isSelectable }
    #expect(headers.count == 3)
    #expect(sidebar.lines.count == 12)
    let first = try #require(headers.first)
    #expect(sidebar.menu(for: [first.id]).contains { $0.command == .toggleGroup })

    sidebar.activate(first.id)
    #expect(sidebar.lines.count == 9)
    if case .group(let row) = sidebar.lines[0].content {
      #expect(!row.isExpanded)
      #expect(row.count == 3)
    }
    sidebar.activate(first.id)
    #expect(sidebar.lines.count == 12)

    // Renaming a group keeps the name apart from the folder.
    sidebar.perform(.renameGroup, on: [first.id])
    // The groups follow the sort: the first header's folder is whichever comes first.
    guard case .group(let key) = first.id else {
      Issue.record("The first line is not a header.")
      return
    }
    #expect(sidebar.rename?.target == .group(key))
    #expect(await sidebar.commitRename("Le dossier") == nil)
    #expect(sidebar.rename == nil)
    #expect(await eventually { model.groups.contains { $0.title == "Le dossier" } })
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test(
    "A group renamed or folded while the disk is asked for its folder keeps its name and its fold",
    .timeLimit(.minutes(2)))
  func groupRenamedDuringResolution() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 6)
    defer { cleanUp() }
    let model = environment.appModel
    sidebar.perform(.toggleGrouping, on: [])
    // As at launch, before the disk has answered.
    await model.folderResolutionTask?.value
    model.folderResolution = SessionFolderResolution()
    let headers = sidebar.lines.filter { !$0.isSelectable }.map(\.id)
    try #require(headers.count == 3)
    let paths = Set(model.sessions.compactMap(SessionFolderKey.primaryPath(of:)))
    let resolved = SessionFolderResolution(
      keys: Dictionary(
        uniqueKeysWithValues: paths.map { path in
          (path, SessionFolderKey(path: "/real" + SessionFolderKey.lexical(path).path))
        }))

    // Named before the answer; the second one's field is open when it comes.
    sidebar.perform(.renameGroup, on: [headers[0]])
    #expect(await sidebar.commitRename("Avant") == nil)
    sidebar.activate(headers[2])
    sidebar.perform(.renameGroup, on: [headers[1]])
    await model.adopt(resolved)
    #expect(sidebar.rename != nil, "The field stays open.")
    #expect(await sidebar.commitRename("Pendant") == nil)
    #expect(sidebar.rename == nil)

    #expect(model.groups.map(\.title).prefix(2) == ["Avant", "Pendant"])
    #expect(model.groups.map { model.isExpanded($0) } == [true, true, false])
    #expect(model.folderLabels.count == 2)
    #expect(model.folderLabels.keys.allSatisfy { $0.path.hasPrefix("/real") })

    // Two spellings of one folder, each named before the answer: neither name is thrown away.
    model.folderResolution = SessionFolderResolution()
    let spelled = sidebar.lines.filter { !$0.isSelectable }.map(\.id)
    try #require(spelled.count == 3)
    for (header, name) in zip(spelled, ["Un", "Deux"]) {
      sidebar.perform(.renameGroup, on: [header])
      #expect(await sidebar.commitRename(name) == nil)
    }
    let shared = SessionFolderKey(path: "/shared")
    await model.adopt(
      SessionFolderResolution(
        keys: Dictionary(uniqueKeysWithValues: paths.map { ($0, shared) })))
    #expect(model.groups.count == 1)
    #expect(["Un", "Deux"].contains(model.groups.first?.title))
    #expect(Set(model.folderLabels.values).isSuperset(of: ["Un", "Deux"]))
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test(
    "A group's name refused is told by its field, and forgotten once one is written",
    .timeLimit(.minutes(2)))
  func groupRenameRefused() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 6)
    defer { cleanUp() }
    let model = environment.appModel
    sidebar.perform(.toggleGrouping, on: [])
    let header = try #require(sidebar.lines.first { !$0.isSelectable })
    // A document that cannot be read is never written over: the name is refused.
    let folders = environment.dataDirectory.appendingPathComponent("folders.json")
    try Data("{".utf8).write(to: folders)

    sidebar.perform(.renameGroup, on: [header.id])
    let target = try #require(sidebar.rename?.target)
    #expect(await sidebar.commitRename("Refusé") != nil)
    #expect(sidebar.rename?.target == target, "The field stays open on the name refused.")
    #expect(sidebar.notice == nil, "The field tells it, not a second message.")

    try FileManager.default.removeItem(at: folders)
    #expect(await sidebar.commitRename("Accepté") == nil)
    #expect(sidebar.rename == nil)
    #expect(await eventually { model.groups.contains { $0.title == "Accepté" } })

    // Given back its folder's name from its menu, refused: told until dismissed.
    try Data("{".utf8).write(to: folders)
    sidebar.perform(.useFolderName, on: [header.id])
    #expect(await eventually { sidebar.notice != nil })
    #expect(sidebar.notice?.message.isEmpty == false)
    sidebar.dismissNotice()
    #expect(sidebar.notice == nil)
    try FileManager.default.removeItem(at: folders)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("Several sessions selected: the commands on all of them", .timeLimit(.minutes(2)))
  func selection() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 4)
    defer { cleanUp() }
    let model = environment.appModel
    let ids = sidebar.lines.map(\.id)
    sidebar.select([ids[0]], byKeyboard: false)
    #expect(model.selectedSessionID == ids[0].sessionID)
    #expect(sidebar.selection == [ids[0]])

    let one = sidebar.menu(for: [ids[0]])
    #expect(one.contains { $0.command == .rename })
    #expect(one.contains { $0.command == .archive && $0.isEnabled })
    #expect(!one.contains { $0.command == .close }, "A closed session has nothing to close.")

    sidebar.select([ids[0], ids[2]], byKeyboard: false)
    #expect(sidebar.selection == [ids[0], ids[2]])
    let several = sidebar.menu(for: [ids[0], ids[2]])
    #expect(several.contains { $0.command == .batch(.archive) })
    #expect(!several.contains { $0.command == .rename })

    // Archiving several asks first; the question is the model's.
    sidebar.perform(.batch(.archive), on: [ids[0], ids[2]])
    #expect(await eventually { sidebar.question != nil })
    let question = try #require(sidebar.question)
    #expect(question.answers.contains { $0.kind == .cancel })
    sidebar.answer(.confirm)
    #expect(
      await eventually {
        model.archivedSessions.count == 2 && sidebar.lines.count == 2
      })
    #expect(sidebar.archivedLines.count == 2)
    #expect(sidebar.footer.archivedTitle.contains("2"))

    // An archived session comes back.
    let archived = try #require(sidebar.archivedLines.first)
    sidebar.perform(.unarchive, on: [archived.id])
    #expect(await eventually { model.archivedSessions.count == 1 })
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("A session renamed from its menu, and moved in the manual order", .timeLimit(.minutes(2)))
  func renameAndMove() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 3)
    defer { cleanUp() }
    let model = environment.appModel
    let first = sidebar.lines[0].id
    sidebar.perform(.rename, on: [first])
    #expect(sidebar.rename?.target == first.sessionID.map { .session($0) })
    #expect(await sidebar.commitRename("Renommée") == nil)
    #expect(await eventually { model.sessions.contains { $0.name == "Renommée" } })
    #expect(sidebar.rename == nil)

    #expect(!sidebar.menu(for: [first]).contains { $0.command == .moveDown })
    sidebar.perform(.sort(.manual), on: [])
    #expect(model.filter.sort == .manual)
    let before = sidebar.lines.map(\.id)
    let moved = before[0]
    #expect(sidebar.menu(for: [moved]).contains { $0.command == .moveDown && $0.isEnabled })
    sidebar.perform(.moveDown, on: [moved])
    #expect(await eventually { sidebar.lines.map(\.id) == [before[1], before[0], before[2]] })
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test(
    "A coordinator folds its children: by its count, its menu and the keyboard, found by a search",
    .timeLimit(.minutes(2)))
  func coordinatorChildren() async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSidebar-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let suite = "polyvibe-sidebar-tests-\(UUID().uuidString)"
    defer {
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    try Self.store(count: 4, children: 2, in: data)
    let (environment, sidebar) = await Self.launch(on: data, suite: suite)
    let model = environment.appModel
    let all = ["Session 1", "Session 2", "Session 3", "Session 4"]
    let folded = ["Session 1", "Session 4"]
    #expect(names(sidebar.lines) == all)
    let line = try #require(sidebar.lines.first).id
    let other = try #require(sidebar.lines.last).id

    var row = try #require(children(sidebar.lines.first))
    #expect(row.isExpanded && !row.needsAttention)
    #expect(row.words == SidebarWording.children(2))
    #expect(row.action == SidebarWording.toggleChildren(isExpanded: true))
    #expect(label(sidebar.lines.first).hasSuffix(SidebarWording.folding(isExpanded: true)))
    #expect(sidebar.lines.dropFirst().allSatisfy { children($0) == nil })

    // Its menu and a click on its count run the same command; the child on screen stays selected.
    let child = sidebar.lines[1].id
    sidebar.select([child], byKeyboard: false)
    #expect(
      sidebar.menu(for: [line]).contains {
        $0.command == .toggleChildren && $0.title == row.action
      })
    sidebar.perform(.toggleChildren, on: [line])
    #expect(names(sidebar.lines) == folded)
    #expect(model.selectedSessionID == child.sessionID)
    row = try #require(children(sidebar.lines.first))
    #expect(!row.isExpanded)
    #expect(row.words == SidebarWording.children(2))
    #expect(row.action == SidebarWording.toggleChildren(isExpanded: false))
    #expect(label(sidebar.lines.first).hasSuffix(SidebarWording.folding(isExpanded: false)))

    // The keyboard: a key already obeyed is still taken, and any other row leaves it to the list.
    #expect(sidebar.setChildrenShown(true, of: line))
    #expect(names(sidebar.lines) == all)
    #expect(sidebar.setChildrenShown(true, of: line))
    #expect(names(sidebar.lines) == all)
    #expect(!sidebar.setChildrenShown(false, of: other))
    #expect(sidebar.setChildrenShown(false, of: line))
    #expect(names(sidebar.lines) == folded)

    // A search shows a folded child under its coordinator, and folds nothing meanwhile.
    sidebar.setSearchText("Session 3")
    #expect(names(sidebar.lines) == ["Session 1", "Session 3"])
    sidebar.setSearchText("Session")
    #expect(names(sidebar.lines) == all)
    _ = sidebar.setChildrenShown(false, of: line)
    #expect(names(sidebar.lines) == all)
    sidebar.setSearchText("")
    #expect(names(sidebar.lines) == folded)

    // Folded, it still says that it calls the user.
    sidebar.select([other], byKeyboard: false)
    #expect(
      await model.runCoordinationToolForProof(
        "notify_user", json: #"{"message": "Approve the plan."}"#,
        caller: try #require(line.sessionID)))
    row = try #require(children(sidebar.lines.first))
    #expect(row.needsAttention && !row.isExpanded)
    #expect(row.words == SidebarWording.callingYou)
    #expect(row.tooltip == "Approve the plan.")
    #expect(label(sidebar.lines.first).contains(SidebarWording.callingYou))
    await environment.shutdown(keepingAgentsRunning: false)

    // The next launch finds it folded.
    let (next, reopened) = await Self.launch(on: data, suite: suite)
    #expect(names(reopened.lines) == folded)
    #expect(children(reopened.lines.first)?.isExpanded == false)
    await next.shutdown(keepingAgentsRunning: false)
  }

  @Test("Children added while their coordinator folds and unfolds", .timeLimit(.minutes(2)))
  func childrenAddedWhileFolding() async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSidebar-\(UUID().uuidString)", isDirectory: true)
    let project = data.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let suite = "polyvibe-sidebar-tests-\(UUID().uuidString)"
    defer {
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    try Self.store(count: 3, children: 1, in: data)
    let (environment, sidebar) = await Self.launch(on: data, suite: suite)
    let model = environment.appModel
    let line = try #require(sidebar.lines.first).id
    let coordinator = try #require(line.sessionID)
    for index in 1...6 {
      sidebar.perform(.toggleChildren, on: [line])
      let isExpanded = model.isExpanded(coordinator: coordinator)
      #expect(isExpanded == index.isMultiple(of: 2))
      let arguments = try JSONSerialization.data(withJSONObject: [
        "name": "Added \(index)", "folder": project.path, "mission": "Wait.", "agent": "mock",
        "start": false,
      ])
      #expect(
        await model.runCoordinationToolForProof(
          "session_create", json: String(decoding: arguments, as: UTF8.self), caller: coordinator))
      #expect(model.isExpanded(coordinator: coordinator) == isExpanded)
      #expect(sidebar.lines.count == (isExpanded ? 3 + index : 2))
      #expect(children(sidebar.lines.first)?.words == SidebarWording.children(1 + index))
      #expect(Set(sidebar.lines.map(\.id)).count == sidebar.lines.count)
    }
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("A row dragged: its place among its own, in the manual order only", .timeLimit(.minutes(2)))
  func dragging() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 9)
    defer { cleanUp() }
    let model = environment.appModel
    let unsorted = sidebar.lines.map(\.id)
    #expect(!sidebar.canDrag(unsorted[0]), "Only the manual order is arranged by hand.")
    sidebar.perform(.sort(.manual), on: [])
    let ids = sidebar.lines.map(\.id)
    #expect(sidebar.canDrag(ids[0]))
    #expect(sidebar.dropIndex(of: ids[0], on: ids[0], after: true) == nil)
    #expect(sidebar.dropIndex(of: ids[0], on: ids[1], after: false) == nil, "Already there.")
    #expect(sidebar.dropIndex(of: ids[0], on: ids[2], after: true) == 2)
    sidebar.drop(ids[0], on: ids[2], after: true)
    #expect(
      await eventually { sidebar.lines.map(\.id).prefix(3) == [ids[1], ids[2], ids[0]] })
    sidebar.drop(ids[0], on: ids[1], after: false)
    #expect(await eventually { sidebar.lines.map(\.id) == ids })

    // By folder: a session stays in its folder, a folder goes among the folders.
    sidebar.perform(.toggleGrouping, on: [])
    let lines = sidebar.lines.map(\.id)
    let headers = sidebar.lines.filter { !$0.isSelectable }.map(\.id)
    try #require(headers.count == 3 && lines.count == 12)
    #expect(sidebar.dropIndex(of: lines[1], on: lines[5], after: true) == nil)
    #expect(sidebar.dropIndex(of: lines[3], on: headers[0], after: true) == 0)
    #expect(sidebar.canDrag(headers[0]))
    #expect(sidebar.dropIndex(of: headers[0], on: headers[1], after: true) == 1)
    // Held over a session: under that session's folder.
    #expect(sidebar.dropIndex(of: headers[0], on: lines[9], after: false) == 2)
    sidebar.drop(headers[0], on: headers[2], after: true)
    #expect(
      await eventually {
        sidebar.lines.filter { !$0.isSelectable }.map(\.id) == [headers[1], headers[2], headers[0]]
      })
    #expect(model.sidebarMode == .byFolder)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("Five hundred sessions are listed in one reading", .timeLimit(.minutes(2)))
  func fiveHundred() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 500)
    defer { cleanUp() }
    let lines = sidebar.lines
    #expect(lines.count == 500)
    #expect(Set(lines.map(\.id)).count == 500)
    sidebar.perform(.toggleGrouping, on: [])
    #expect(sidebar.lines.count == 503)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  /// SwiftCrossUI lays out again whatever holds a view that read what changed: for the search's
  /// field or the fold of the sidebar, read by the window, that is all of it (#924).
  @Test("What the window reads is not told of another selection", .timeLimit(.minutes(2)))
  func windowIsNotTold() async throws {
    let (environment, sidebar, cleanUp) = try await Self.environment(count: 3)
    defer { cleanUp() }
    let model = environment.appModel
    model.layout.keepsSidebar = true
    let sessions = model.sessions.map(\.id)
    model.select(sessions[0])

    #expect(!Self.tells({ _ = sidebar.searchText }) { model.select(sessions[1]) })
    #expect(!Self.tells({ _ = model.layout.columns }) { model.select(sessions[2]) })
    #expect(model.selectedSessionID == sessions[2])

    // The field is written from what is typed, or cleared by a command, without being told of it.
    #expect(!Self.tells({ _ = sidebar.typedSearchText }) { sidebar.setSearchText("Session 2") })
    #expect(sidebar.typedSearchText == "Session 2")
    #expect(Self.tells({ _ = sidebar.searchText }) { sidebar.perform(.clearFilter, on: []) })
    #expect(sidebar.typedSearchText == "")

    #expect(Self.tells({ _ = model.layout.columns }) { model.layout.setSidebarVisible(false) })
    #expect(!Self.tells({ _ = model.layout.columns }) { model.layout.setSidebarVisible(false) })
    await environment.shutdown(keepingAgentsRunning: false)
  }

  /// Whether a change is told to who read `read`, as a view would be.
  private static func tells(_ read: () -> Void, when change: () -> Void) -> Bool {
    final class Flag: @unchecked Sendable { var isRaised = false }
    let flag = Flag()
    withObservationTracking(read) { flag.isRaised = true }
    change()
    return flag.isRaised
  }
}
