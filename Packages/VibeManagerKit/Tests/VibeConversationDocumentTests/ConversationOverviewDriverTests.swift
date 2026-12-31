import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeConversationDocument

/// The overview on Windows and Linux (#903): what it asks of the page and of the band, checked
/// with a page whose blocks are all as tall.
@MainActor
@Suite("The overview that scrolls the conversation's page")
struct ConversationOverviewDriverTests {
  /// A page that lays its blocks out one under the other, 100 points each, and scrolls at once.
  @MainActor
  private final class Page: ConversationTextView, ConversationOverviewPage {
    static let rowHeight = 100.0
    weak var driver: ConversationOverviewDriver?
    var blocks: [ConversationTextBlock] = []
    var kinds: [ConversationTextChange.Kind] = []
    var top = 0.0
    var height = 500.0
    var lit: String?
    var selected: String?
    var unseen: Int?
    var isSentToEnd = false

    func apply(_ change: ConversationTextChange) {
      blocks.replaceSubrange(change.range, with: change.blocks)
      kinds.append(change.kind)
      if change.kind == .replaced { scrollToEnd() }
      driver?.rowsChanged()
    }

    func rows() -> [(id: String, top: Double, height: Double)] {
      blocks.enumerated().map { ($1.id, Double($0) * Self.rowHeight, Self.rowHeight) }
    }
    var visible: (top: Double, height: Double) { (top, height) }
    private var end: Double { max(Double(blocks.count) * Self.rowHeight - height, 0) }

    func scroll(to blockID: String, offset: Double) {
      guard let index = blocks.firstIndex(where: { $0.id == blockID }) else { return }
      go(to: Double(index) * Self.rowHeight + offset)
    }
    func scroll(by distance: Double) { go(to: top + distance) }
    func scrollToEnd() { go(to: end) }
    func selectedBlockID() -> String? { selected }
    func light(_ blockID: String?) { lit = blockID }
    var selection: (blockID: String, passage: Int)?
    /// Passages of 20 points, one under the other.
    func place(ofPassage passage: Int, in blockID: String) -> (top: Double, height: Double)? {
      let block = blocks.first { $0.id == blockID }
      return block?.paragraphs.contains { $0.passage == passage } == true
        ? (Double(passage) * 20, 20) : nil
    }
    func scroll(to blockID: String, passage: Int) {
      scroll(to: blockID, offset: place(ofPassage: passage, in: blockID)?.top ?? 0)
    }
    func selectedPassage() -> (blockID: String, passage: Int)? { selection }
    var distanceToEnd: Double { max(end - top, 0) }
    func showWayToEnd(_ unseen: Int?) { self.unseen = unseen }

    private func go(to y: Double) {
      top = min(max(y, 0), end)
      driver?.scrolled()
    }
    /// The block read at the top.
    var first: String? {
      let index = Int(top / Self.rowHeight)
      return blocks.indices.contains(index) ? blocks[index].id : nil
    }
  }

  @MainActor
  private final class Band: ConversationOverviewBand {
    var placement: ConversationOverviewLayout.Placement?
    var drawings: [OverviewDrawing] = []
    var frame: (top: Double, height: Double)?
    var progress = 0.0
    var isDragged = false
    var preview: OverviewPreview?
    var filterChanges = 0

    func place(_ placement: ConversationOverviewLayout.Placement?) { self.placement = placement }
    func show(_ drawing: OverviewDrawing) { drawings.append(drawing) }
    func showFrame(_ frame: (top: Double, height: Double)?, progress: Double, isDragged: Bool) {
      (self.frame, self.progress, self.isDragged) = (frame, progress, isDragged)
    }
    func showPreview(_ preview: OverviewPreview?) { self.preview = preview }
    func filtersChanged() { filterChanges += 1 }
  }

  @MainActor
  private struct Bench {
    let reader = ConversationReader()
    let page = Page()
    let band = Band()
    let driver: ConversationOverviewDriver
    let model: ConversationModel

    /// - Parameter compresses: the older messages drawn closer, as they are unless the setting says
    ///   otherwise; without, a place in the drawing is the same part of the conversation.
    init(messages count: Int = 1_000, width: Double = 1_100, compresses: Bool = false) {
      model = ConversationModel(
        sessionID: SessionID(), measureUnits: { ConversationPassages.units(in: $0) })
      model.appearance.compressesOlderOverview = compresses
      driver = ConversationOverviewDriver(reader: reader)
      reader.view = page
      page.driver = driver
      model.apply(Self.snapshot(count, revision: 1))
      reader.show(model)
      driver.resized(width: width, height: 628)
      driver.dress(.desktop(isDark: false), margins: (32, 32), spacing: 0)
      driver.connect(page: page, band: band)
    }

    static func snapshot(_ count: Int, revision: Int) -> ConversationSnapshot {
      var snapshot = ConversationSnapshot(
        entries: (0..<count).map { index in
          ConversationEntry(
            id: "m\(index)",
            content: index.isMultiple(of: 2)
              ? .userPrompt("Question \(index)", attachments: []) : .agentText("Answer \(index)"))
        }, availability: .available)
      snapshot.revision = revision
      snapshot.unchangedPrefix = 0
      return snapshot
    }

    func settle(until condition: () -> Bool) async {
      for _ in 0..<400 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
      }
    }
  }

  @Test("It stands beside the messages, framed at the end where a conversation opens")
  func opens() throws {
    let bench = Bench()
    let placement = try #require(bench.band.placement)
    #expect(placement.width >= ConversationOverviewLayout.minimumWidth)
    #expect(!bench.band.drawings.isEmpty)
    #expect(bench.band.progress > 0.99)
    #expect(bench.band.frame != nil)
  }

  @Test("A click in the middle writes the messages there, and centres them on the click")
  func click() throws {
    let bench = Bench()
    bench.driver.pressed(at: CGPoint(x: 70, y: 300))
    bench.driver.released()

    #expect(bench.page.kinds.last == .jumped)
    #expect(bench.reader.shownRange.count < 120)
    let top = try #require(bench.page.first.flatMap { Int($0.dropFirst()) })
    #expect((400..<600).contains(top))
    #expect(abs(bench.band.progress - 0.5) < 0.05)
    #expect(!bench.band.isDragged)
  }

  @Test("It waits for the history to be read, and is drawn then (#924)")
  func waitsForHistory() async {
    let bench = Bench()
    let model = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] })
    var start = Bench.snapshot(500, revision: 1)
    start.isReadingHistory = true
    model.apply(start)
    bench.reader.show(model)
    let drawings = bench.band.drawings.count
    #expect(bench.band.placement == nil)
    // Asked for meanwhile, a moment is brought up in the end.
    model.revealMoment("m100")
    try? await Task.sleep(for: .milliseconds(30))
    #expect(bench.page.blocks.map(\.id) == ["status"])

    model.apply(Bench.snapshot(1_000, revision: 2))
    await bench.settle { bench.page.first == "m100" }

    #expect(bench.band.placement != nil)
    #expect(bench.band.drawings.count > drawings)
    #expect(bench.page.first == "m100")
  }

  @Test("Older messages drawn closer, the frame still goes where the click is")
  func clickCompressed() throws {
    let bench = Bench(compresses: true)
    for y in [60.0, 300] {
      bench.driver.pressed(at: CGPoint(x: 70, y: y))
      bench.driver.released()
      let frame = try #require(bench.band.frame)
      #expect(abs(frame.top + frame.height / 2 - y) < 8)
    }
    // The half drawn last is of the last messages: far less than a half of them.
    #expect(bench.band.progress > 0.6)
  }

  @Test("Dragged from end to end, the frame reaches the first message and the last")
  func drag() async throws {
    let bench = Bench()
    let frame = try #require(bench.band.frame)
    bench.driver.pressed(at: CGPoint(x: 70, y: frame.top + frame.height / 2))
    #expect(bench.band.isDragged)
    // Taken where it is, it does not move.
    #expect(bench.band.progress > 0.98)

    for y in stride(from: 550.0, through: -20, by: -30) {
      bench.driver.moved(to: CGPoint(x: 70, y: y))
      await Task.yield()
    }
    bench.driver.released()
    #expect(bench.page.first == "m0")
    #expect(bench.page.top == 0)

    bench.driver.pressed(at: CGPoint(x: 70, y: 300))
    bench.driver.moved(to: CGPoint(x: 70, y: 900))
    bench.driver.released()
    #expect(bench.reader.endShown == nil)
    #expect(bench.page.blocks.last?.id == "m999")
    #expect(bench.band.progress > 0.99)
  }

  @Test("The keyboard goes by a line, by a screen, and to both ends")
  func keys() {
    let bench = Bench()
    let end = bench.page.top
    bench.driver.press(.up)
    #expect(bench.page.top == end - ConversationOverviewDriver.lineStep)
    bench.driver.press(.down)
    #expect(bench.page.top == end)
    bench.driver.press(.pageUp)
    #expect(bench.page.top == end - 450)
    bench.driver.press(.home)
    #expect(bench.page.first == "m0")
    #expect(bench.band.progress == 0)
    bench.driver.press(.end)
    #expect(bench.page.blocks.last?.id == "m999")
    #expect(bench.page.top == end)
  }

  @Test("Hidden by the setting, it gives its room back, and comes back with it")
  func setting() async {
    let bench = Bench()
    bench.model.appearance.showsOverview = false
    await bench.settle { bench.band.placement == nil }
    #expect(bench.band.placement == nil)
    #expect(!bench.driver.isShown)

    bench.model.appearance.showsOverview = true
    await bench.settle { bench.band.placement != nil }
    #expect(bench.band.placement != nil)
  }

  @Test("The next and the previous moment are brought up wherever they are, lit and said")
  func moments() async {
    let bench = Bench()
    var said: [String] = []
    var bookmarks: [Bool] = []
    bench.driver.bookmarked = { bookmarks.append($0) }
    bench.driver.revealed = { said.append($0.excerpt) }
    bench.model.toggleBookmark(bench.model.blocks[101])
    #expect(bookmarks == [true])
    bench.model.revealMoment("m101", bookmark: true)
    await bench.settle { said == ["Answer 101"] }

    #expect(said == ["Answer 101"])
    #expect(bench.page.first == "m101")
    #expect(bench.page.kinds.last == .jumped || bench.page.kinds.contains(.jumped))
    await bench.settle { bench.page.lit == "m101" }
    #expect(bench.page.lit == "m101")
  }

  @Test("The line over the page is no message: what is read at the top is the first one")
  func earlierLine() throws {
    let bench = Bench()
    bench.driver.pressed(at: CGPoint(x: 70, y: 300))
    bench.driver.released()
    bench.page.scroll(to: ConversationTextBlock.earlierID, offset: 10)

    #expect(bench.page.first == ConversationTextBlock.earlierID)
    #expect(bench.driver.topBlockID == bench.page.blocks[1].id)
    #expect(bench.band.frame != nil)
    #expect(bench.band.progress < 0.6)
  }

  @Test("The moment asked for is said, not another of its message; what is no moment says nothing")
  func saidMoment() async throws {
    let bench = Bench()
    var said: [ConversationMoment] = []
    bench.driver.revealed = { said.append($0.moment) }
    bench.model.toggleBookmark(bench.model.blocks[100])
    let bookmark = try #require(
      bench.model.shownMoments.first { $0.blockIndex == 100 && $0.moment.kind == .bookmark })
    bench.model.revealMoment("m100", bookmark: true, moment: bookmark.moment)
    await bench.settle { !said.isEmpty }
    #expect(said == [bookmark.moment])

    bench.model.reveal("m300")
    await bench.settle { bench.page.first == "m300" }
    #expect(bench.page.first == "m300")
    #expect(said.count == 1)
  }

  @Test("A preview names a message as the Mac does")
  func excerpts() {
    func excerpt(_ content: ConversationEntry.Content) -> String {
      OverviewPreview.Item.excerpt(of: .entry(ConversationEntry(id: "p", content: content)))
    }
    let quote = ReplyQuote(excerpt: "the passage", author: .agent, date: nil)
    #expect(
      excerpt(.userPrompt(ReplyQuote.compose(quote, message: "Fix it"), attachments: []))
        == "Fix it")
    #expect(
      excerpt(.agentText("Fix the **tooltip**,\nthen test.")) == "Fix the tooltip, then test.")
    #expect(
      excerpt(
        .userPrompt(
          "[Coordinator “Release”] Fix the **tooltip**, then open a PR.", attachments: []))
        == "Fix the tooltip, then open a PR.")
  }

  @Test("Every kind has its box before a conversation is shown")
  func filtersOfNothing() {
    let driver = ConversationOverviewDriver(reader: ConversationReader())
    #expect(driver.filters.map(\.kind) == ConversationMomentKind.allCases)
  }

  @Test("A click on a bookmark's line brings its message up")
  func bookmarkLine() async throws {
    let bench = Bench()
    let drawn = bench.band.drawings.count
    bench.model.toggleBookmark(bench.model.blocks[301])
    await bench.settle { bench.band.drawings.count > drawn }
    let line = try #require(bench.band.drawings.last?.rects.last)

    bench.driver.pressed(at: CGPoint(x: 70, y: line.y + line.height / 2))
    bench.driver.released()
    await bench.settle { bench.page.first == "m301" }
    #expect(bench.page.first == "m301")
  }

  @Test("The pointer over an icon shows its moments, a few at most")
  func preview() throws {
    let bench = Bench()
    let icon = try #require(bench.band.drawings.last?.icons.first)
    #expect(bench.driver.hovered(at: CGPoint(x: 9, y: icon.y)))
    let preview = try #require(bench.band.preview)
    #expect(preview.items.count <= OverviewPreview.limit)
    #expect(preview.items.first?.author == .user)
    #expect(preview.items.first?.excerpt == "Question 0")
    #expect(preview.items.count + preview.more == icon.count)
    #expect(!bench.driver.hovered(at: nil))
    #expect(bench.band.preview == nil)
  }

  @Test("Read above, a message that arrives draws the overview again and moves nothing")
  func arrives() async {
    let bench = Bench()
    bench.driver.press(.home)
    let drawn = bench.band.drawings.count
    bench.model.apply(Bench.snapshot(1_002, revision: 2))
    await bench.settle { bench.band.drawings.count > drawn }

    #expect(bench.band.drawings.count > drawn)
    #expect(bench.page.first == "m0")
    #expect(bench.page.top == 0)
  }

  @Test("Scrolling moves the frame without drawing the conversation again")
  func scrollingIsLight() async {
    let bench = Bench()
    await bench.settle { false }
    let drawn = bench.band.drawings.count
    for _ in 0..<50 { bench.driver.press(.up) }
    #expect(bench.band.drawings.count == drawn)
  }

  @Test("The kinds of moments are counted, and hidden for every session")
  func filters() {
    let bench = Bench()
    var changed: [(ConversationMomentKind, Bool)] = []
    bench.model.setMomentKindShown = { changed.append(($0, $1)) }
    #expect(bench.driver.filters.first { $0.kind == .message }?.count == 500)
    bench.driver.setShown(false, .message)
    #expect(changed.map(\.0) == [.message] && changed.map(\.1) == [false])
  }

  @Test("Above the end, a button goes back to it, and counts the messages that come (#913)")
  func wayToEnd() async {
    let bench = Bench()
    #expect(bench.page.unseen == nil)
    bench.driver.press(.pageUp)
    await bench.settle { bench.page.unseen == 0 }
    #expect(bench.page.unseen == 0)

    bench.model.apply(Bench.snapshot(1_003, revision: 2))
    await bench.settle { bench.page.unseen == 3 }
    #expect(bench.page.unseen == 3)

    bench.driver.goToEnd()
    await bench.settle { bench.page.unseen == nil }
    #expect(bench.page.unseen == nil)
    #expect(bench.page.distanceToEnd == 0)
  }

  @Test("The end of a page that stops before the conversation's is not its end (#913)")
  func wayToEndFromAPage() async {
    let bench = Bench()
    bench.driver.press(.home)
    await bench.settle { bench.page.unseen == 0 }
    #expect(bench.reader.endShown != nil)
    bench.page.scrollToEnd()
    await bench.settle { false }
    #expect(bench.page.unseen == 0)
  }

  @Test("The button is there without the overview too (#913)")
  func wayToEndAlone() async {
    let bench = Bench()
    bench.model.appearance.showsOverview = false
    await bench.settle { !bench.driver.isShown }
    bench.page.scroll(by: -300)
    await bench.settle { bench.page.unseen == 0 }
    #expect(bench.page.unseen == 0)
    bench.page.scrollToEnd()
    await bench.settle { bench.page.unseen == nil }
    #expect(bench.page.unseen == nil)
  }

  @Test("Toggle Bookmark marks the passage selected, and Next Moment goes back to it (#913)")
  func passageBookmark() async {
    let bench = Bench(messages: 0)
    var snapshot = ConversationSnapshot(
      entries: (0..<40).map {
        ConversationEntry(id: "m\($0)", content: .agentText("One\n\nTwo\n\nThree \($0)"))
      }, availability: .available)
    snapshot.revision = 2
    snapshot.unchangedPrefix = 0
    bench.model.apply(snapshot)
    await bench.settle { bench.page.blocks.count == 40 }

    bench.page.selection = ("m30", 2)
    #expect(bench.model.toggleBookmarkInView())
    #expect(bench.model.bookmarks == ["m30#u2"])
    bench.page.selection = nil
    bench.driver.press(.home)
    #expect(bench.model.revealNextMoment())
    await bench.settle { bench.page.first == "m30" }
    #expect(bench.page.top == 3_040)
  }

  @Test("Without a selection, the first passage that starts in what is read is marked (#913)")
  func visiblePassageBookmark() async {
    let bench = Bench(messages: 0)
    var snapshot = ConversationSnapshot(
      entries: (0..<40).map {
        ConversationEntry(id: "m\($0)", content: .agentText("One\n\nTwo\n\nThree \($0)"))
      }, availability: .available)
    snapshot.revision = 2
    snapshot.unchangedPrefix = 0
    bench.model.apply(snapshot)
    await bench.settle { bench.page.blocks.count == 40 }
    bench.page.scroll(to: "m10", offset: 15)
    #expect(bench.model.toggleBookmarkInView())
    #expect(bench.model.bookmarks == ["m10#u1"])
  }
}
