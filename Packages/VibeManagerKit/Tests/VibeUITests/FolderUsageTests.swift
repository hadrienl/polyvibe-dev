import AppKit
import SwiftUI
import Testing
import VibeDomain

@testable import VibeApplication
@testable import VibeUI

@MainActor
@Suite("Folder usage in the sidebar (#673)", .timeLimit(.minutes(1)))
struct FolderUsageTests {
  @MainActor
  private final class Fixture {
    var sessions: [WorkSession]
    let usage: UsageModel
    let reader = Reader()

    init(prices: ModelPriceUpdater? = nil) {
      let root = WorkSession(name: "Root", repositories: [RepositoryContext(path: "/project")])
      let child = WorkSession(
        name: "Child", status: .archived,
        repositories: [RepositoryContext(path: "/elsewhere")], coordination: .child(of: root.id))
      let other = WorkSession(name: "Other", repositories: [RepositoryContext(path: "/other")])
      sessions = [root, child, other]
      let files = Dictionary(
        uniqueKeysWithValues: sessions.enumerated().map { index, session in
          (
            session.id.description,
            TokenUsageFile(
              sessionID: session.id, providerID: "test",
              tallies: [
                .init(
                  model: "test", day: LocalDay(Date(), calendar: .current),
                  tokens: TokenCounts(input: index == 2 ? 900 : (index + 1) * 100), responses: 1)
              ])
          )
        })
      let ledger = InMemoryUsageLedger()
      let tracking = InMemoryUsageTrackingStore()
      usage = UsageModel(
        service: UsageService(
          recorder: UsageRecorder(ledger: ledger, tracking: tracking), ledger: ledger,
          tracking: tracking,
          tokenStore: InMemoryTokenUsageStore(
            snapshot: TokenUsageSnapshot(files: files)), reader: reader, prices: prices),
        refreshInterval: .seconds(3_600))
      usage.connect(sessions: { [weak self] in self?.sessions ?? [] })
    }

    func expectAfterRefresh(_ condition: () -> Bool) async throws {
      // Await the operation being checked instead of racing a wall-clock deadline with
      // unrelated synchronous AppKit layout tests sharing the main actor in the full suite.
      await usage.refresh()
      try #require(condition())
    }
  }

  private actor Reader: TokenUsageReading {
    var requests: [Set<SessionID>] = []
    var blocksNext = false
    var continuation: CheckedContinuation<Void, Never>?

    func blockNext() { blocksNext = true }
    func isBlocked() -> Bool { continuation != nil }
    func release() {
      continuation?.resume()
      continuation = nil
    }
    func readRequests() -> [Set<SessionID>] { requests }

    func refresh(
      _ sessions: [WorkSession], from snapshot: TokenUsageSnapshot,
      isTracked: @escaping @Sendable (Date) -> Bool
    ) async -> TokenUsageSnapshot {
      requests.append(Set(sessions.map(\.id)))
      if blocksNext {
        blocksNext = false
        await withCheckedContinuation { continuation = $0 }
      }
      return snapshot
    }
  }

  private actor BlockingPrices: ModelPriceFetching {
    private var continuation: CheckedContinuation<Data, Never>?
    func fetchPriceList() async throws -> Data {
      await withCheckedContinuation { continuation = $0 }
    }
    func isBlocked() -> Bool { continuation != nil }
    func release() {
      continuation?.resume(returning: Data("{}".utf8))
      continuation = nil
    }
  }

  private actor EmptyPriceStore: ModelPriceStore {
    func load() -> ModelPriceList? { nil }
    func save(_ list: ModelPriceList) {}
  }

  @Test("A stalled price download never blocks local folder reads")
  func readsWhilePricesDownload() async throws {
    let fetcher = BlockingPrices()
    let f = Fixture(
      prices: ModelPriceUpdater(
        fetcher: fetcher, store: EmptyPriceStore(), bundled: nil))
    defer {
      f.usage.presentedFolder = nil
      Task { await fetcher.release() }
    }
    f.usage.presentedFolder = .lexical("/project")
    try await f.expectAfterRefresh { f.usage.folderUsage != nil }
    while await !fetcher.isBlocked() { await Task.yield() }
    f.usage.presentedFolder = .lexical("/other")
    try await f.expectAfterRefresh {
      f.usage.folderUsage?.figures.total.tokens.input == 900 && !f.usage.isReading
    }
    #expect(await fetcher.isBlocked())
  }

  @Test("A replacement watcher finishes its pending read despite the previous watcher closing")
  func replacementWatcherDuringRead() async throws {
    let f = Fixture()
    await f.reader.blockNext()
    f.usage.presentedFolder = .lexical("/project")
    defer {
      f.usage.presentedFolder = nil
      Task { await f.reader.release() }
    }
    while await !f.reader.isBlocked() { await Task.yield() }
    f.usage.presentedFolder = nil
    f.usage.presentedFolder = .lexical("/other")
    // Let the new scheduler join the reading before releasing the old one.
    let joined = Task { await f.usage.refresh() }
    await Task.yield()
    await f.reader.release()
    await joined.value
    #expect(f.usage.folderUsage?.figures.total.tokens.input == 900)
    #expect(f.usage.folderMembership?.ids == [f.sessions[2].id])
  }

  @Test("The open folder watches raw members and preserves the session and global period")
  func watchesOnlyItsScope() async throws {
    let f = Fixture()
    let root = f.sessions[0], child = f.sessions[1], other = f.sessions[2]
    f.usage.period = .previousMonth
    f.usage.startWatching(other.id)
    f.usage.presentedFolder = .lexical("/project")
    defer {
      f.usage.presentedFolder = nil
      f.usage.stopWatching(other.id)
    }
    try await f.expectAfterRefresh { f.usage.folderUsage?.figures.total.tokens.input == 300 }
    #expect(f.usage.folderMembership?.ids == [root.id, child.id])
    #expect(f.usage.period == .previousMonth)
    let requests = await f.reader.readRequests()
    #expect(requests.contains([root.id, child.id, other.id]))
    f.usage.presentedFolder = nil
    try await f.expectAfterRefresh { !f.usage.isReading }
    let last = await f.reader.readRequests().last
    #expect(last == [other.id])
    #expect(f.usage.folderUsage == nil)
  }

  @Test("Switching folders during a read never publishes the previous folder's figures")
  func changeDuringRead() async throws {
    let f = Fixture()
    await f.reader.blockNext()
    f.usage.presentedFolder = .lexical("/project")
    defer { f.usage.presentedFolder = nil }
    while await !f.reader.isBlocked() { await Task.yield() }
    f.usage.presentedFolder = .lexical("/other")
    #expect(f.usage.folderUsage == nil)
    await f.reader.release()
    try await f.expectAfterRefresh {
      f.usage.folderMembership?.ids == [f.sessions[2].id] && f.usage.folderUsage != nil
    }
    #expect(f.usage.folderUsage?.figures.total.tokens.input == 900)
    #expect(f.usage.folderMembership?.ids == [f.sessions[2].id])
  }

  @Test("Moving a session invalidates membership, while tracking off reads no transcripts")
  func movedAndTrackingOff() async throws {
    let f = Fixture()
    f.usage.presentedFolder = .lexical("/project")
    defer { f.usage.presentedFolder = nil }
    try await f.expectAfterRefresh { f.usage.folderUsage != nil }
    await f.usage.setTracking(false)
    let before = await f.reader.readRequests().count
    f.sessions[0].repositories = [RepositoryContext(path: "/other")]
    f.usage.folderSessionsChanged()
    try await f.expectAfterRefresh {
      f.usage.folderMembership?.ids.isEmpty == true && f.usage.folderUsage != nil
    }
    #expect(f.usage.folderUsage?.figures.total.hasReportedTokens == false)
    #expect(await f.reader.readRequests().count == before)
    #expect(f.usage.hasTrackingGaps)
  }

  @Test("Clearing usage while a folder is open cannot restore its previous figures")
  func clear() async throws {
    let f = Fixture()
    f.usage.presentedFolder = .lexical("/project")
    defer { f.usage.presentedFolder = nil }
    try await f.expectAfterRefresh { f.usage.folderUsage != nil }
    await f.usage.clear()
    try await f.expectAfterRefresh { f.usage.folderUsage?.figures.total.hasReportedTokens == false }
    #expect(f.usage.folderUsage?.missingUsage.count == 2)
  }

  @Test(
    "The folder popover shows the essentials, its details folded, and fits its width",
    arguments: ["en", "fr"])
  func layout(language: String) throws {
    _ = NSApplication.shared
    let figures = SessionUsageLayoutTests.figures()
    func content(_ expanded: Set<FolderUsageSection>) -> some View {
      FolderUsageContent(
        result: UsageOverview.Folder(figures: figures, missingUsage: [SessionID()]),
        sessions: [], membership: ProjectUsageMembership(ids: [SessionID()]),
        isTrackingEnabled: false, hasTrackingGaps: true,
        pricesFetchedAt: .now, agentNames: ["claude": "Claude Code"],
        expanded: .constant(expanded)
      )
      .environment(\.locale, Locale(identifier: language))
    }
    for (name, expanded) in [
      ("folded", Set<FolderUsageSection>()), ("unfolded", Set(FolderUsageSection.allCases)),
    ] {
      let host = NSHostingView(
        rootView: FolderUsagePopoverLayout { content(expanded) }.lineLimit(1))
      let reference = NSHostingView(
        rootView: content(expanded).padding(14)
          .frame(width: SessionUsagePopover.width).fixedSize(horizontal: false, vertical: true))
      #expect(host.fittingSize.width <= SessionUsagePopover.width + 1)
      // The production root, not just its figures: a scroll view alone fitted NSPopover to a
      // sliver. Below the cap, the content supplies the height.
      #expect(host.fittingSize.height > 150)
      #expect(
        abs(
          host.fittingSize.height
            - min(reference.fittingSize.height, FolderUsagePopoverLayout<EmptyView>.maximumHeight))
          < 1)
      if let folder = ProcessInfo.processInfo.environment["VIBE_FOLDER_USAGE_SNAPSHOTS"] {
        let shown = NSHostingView(
          rootView: FolderUsagePopoverLayout { content(expanded) }
            .background(Color(nsColor: .windowBackgroundColor)))
        shown.frame = NSRect(origin: .zero, size: shown.fittingSize)
        shown.layoutSubtreeIfNeeded()
        let image = try #require(shown.bitmapImageRepForCachingDisplay(in: shown.bounds))
        shown.cacheDisplay(in: shown.bounds, to: image)
        let data = try #require(image.representation(using: .png, properties: [:]))
        try data.write(
          to: URL(fileURLWithPath: folder).appendingPathComponent("folder-\(language)-\(name).png"))
      }
    }
  }

  @Test("A folder taller than the screen scrolls instead of growing past it")
  func capsItsHeight() {
    _ = NSApplication.shared
    let host = NSHostingView(
      rootView: FolderUsagePopoverLayout { Color.clear.frame(height: 5_000) })
    #expect(
      abs(host.fittingSize.height - FolderUsagePopoverLayout<EmptyView>.maximumHeight) < 1)
  }

  private func pixels<Content: View>(_ host: NSHostingView<Content>) throws -> Data {
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
    return Data(bytes: try #require(image.bitmapData), count: image.bytesPerRow * image.pixelsHigh)
  }

  @Test(
    "The popover keeps session-like text contrast inside a muted, inactive header",
    arguments: [false, true])
  func popoverDoesNotInheritHeaderStyle(dark: Bool) throws {
    _ = NSApplication.shared
    let scheme: ColorScheme = dark ? .dark : .light
    let standalone = NSHostingView(
      rootView: FolderUsagePopoverLayout {
        Text(verbatim: "Cost · $27.00")
      }.background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(scheme))
    let inHeader = NSHostingView(
      rootView: FolderUsagePopoverLayout {
        Text(verbatim: "Cost · $27.00")
      }.foregroundStyle(Color.secondary)
        .font(.subheadline.weight(.semibold))
        .environment(\.controlActiveState, .inactive)
        .background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(scheme))
    #expect(standalone.fittingSize == inHeader.fittingSize)
    #expect(try pixels(standalone) == pixels(inHeader))
  }

  private actor HeaderRepository: SessionRepository {
    let stored: [WorkSession]
    init(_ sessions: [WorkSession] = []) { stored = sessions }
    func sessions() -> [WorkSession] { stored }
    func session(id: SessionID) -> WorkSession? { stored.first { $0.id == id } }
    func save(_ session: WorkSession) {}
  }

  @Test("Mouseout keeps the complete button group unchanged while the popover is open")
  func openPopoverKeepsHeaderActions() throws {
    _ = NSApplication.shared
    let f = Fixture()
    let model = AppModel(repository: HeaderRepository(), usage: f.usage)
    let folder = SessionFolderKey.lexical("/project")
    let group = SessionGroup(
      id: folder, folderName: "Project", displayPath: folder.path,
      sessions: [f.sessions[0]])
    f.usage.presentedFolder = folder
    defer { f.usage.presentedFolder = nil }
    let hovered = NSHostingView(
      rootView: SessionGroupHeader(
        model: model, group: group, isHovering: true
      ).frame(width: 320, height: 32))
    let mouseout = NSHostingView(
      rootView: SessionGroupHeader(
        model: model, group: group, isHovering: false
      ).frame(width: 320, height: 32))
    // Real header rendering: the + must not turn back into the count while the anchor is open.
    #expect(try pixels(hovered) == pixels(mouseout))
  }

  @Test(
    "Folder sections never install AppKit's moving disclosure, and folding removes their rows",
    arguments: [false, true])
  func nativeSectionHasNoDisclosure(expanded: Bool) async throws {
    _ = NSApplication.shared
    let host = NSHostingView(
      rootView: List {
        SessionFolderSection(isExpanded: expanded) {
          Text(verbatim: "A session")
        } header: {
          Text(verbatim: "A project")
        }
      }.listStyle(.sidebar).frame(width: 320, height: 240))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func table(in view: NSView) -> NSTableView? {
      if let table = view as? NSTableView { return table }
      return view.subviews.lazy.compactMap { table(in: $0) }.first
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    let expectedRows = expanded ? 2 : 1
    var found: NSTableView?
    repeat {
      host.layoutSubtreeIfNeeded()
      found = table(in: host)
      if found?.numberOfRows == expectedRows { break }
      try Task.checkCancellation()
      await Task.yield()
    } while ContinuousClock.now < deadline
    let native = try #require(found)
    #expect(native.numberOfRows == expectedRows)
    if let outline = native as? NSOutlineView {
      // Children can still exist in the outline data source. The visual disclosure must be
      // absent: AppKit reports an empty cell frame when shouldShowOutlineCell is false.
      #expect(outline.frameOfOutlineCell(atRow: 0).isEmpty)
    }
  }

  @Test("A folded group keeps the same title color when it contains the selected session")
  func foldedTitleIsNeutral() async throws {
    _ = NSApplication.shared
    let f = Fixture()
    let selected = AppModel(repository: HeaderRepository(f.sessions))
    let unselected = AppModel(repository: HeaderRepository(f.sessions))
    await selected.load()
    await unselected.load()
    let folder = SessionFolderKey.lexical("/project")
    let group = SessionGroup(
      id: folder, folderName: "Project", displayPath: folder.path,
      sessions: [f.sessions[0]])
    selected.select(f.sessions[0].id)
    unselected.select(nil)
    selected.setExpanded(false, group: group)
    unselected.setExpanded(false, group: group)
    #expect(selected.selectedSessionID == f.sessions[0].id)
    #expect(unselected.selectedSessionID == nil)
    #expect(!selected.isExpanded(group))
    let selectedHost = NSHostingView(
      rootView: SessionGroupHeader(model: selected, group: group)
        .frame(width: 320, height: 32).preferredColorScheme(.dark))
    let unselectedHost = NSHostingView(
      rootView: SessionGroupHeader(model: unselected, group: group)
        .frame(width: 320, height: 32).preferredColorScheme(.dark))
    #expect(try pixels(selectedHost) == pixels(unselectedHost))
  }

}
