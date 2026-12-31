import Foundation
import Observation
import VibeApplication
import VibePresentation

/// The page of messages the overview scrolls (#903): the native view of Windows or Linux.
@MainActor
public protocol ConversationOverviewPage: AnyObject {
  /// Where the blocks it holds are, from the top of what it scrolls.
  func rows() -> [(id: String, top: Double, height: Double)]
  /// What it shows of them now.
  var visible: (top: Double, height: Double) { get }
  /// Brings a point of a block to the top. Asked again before it went there, the last one counts.
  func scroll(to blockID: String, offset: Double)
  func scroll(by distance: Double)
  func scrollToEnd()
  /// The block some text is selected in.
  func selectedBlockID() -> String?
  /// The same, to a passage of the block, wherever it is once laid out.
  func scroll(to blockID: String, passage: Int)
  /// How far under the top of its block a passage is, and its height; `nil` while it is not laid
  /// out, or is folded.
  func place(ofPassage passage: Int, in blockID: String) -> (top: Double, height: Double)?
  /// The passage the selection of text starts in.
  func selectedPassage() -> (blockID: String, passage: Int)?
  /// Lights a block a moment brought up, or none.
  func light(_ blockID: String?)
  /// How much of what it holds is under what it shows.
  var distanceToEnd: Double { get }
  /// It was sent to its end, and is not there yet.
  var isSentToEnd: Bool { get }
  /// The button back to the end of the conversation (#619, #913): none, an arrow alone (0), or how
  /// many messages came while the reader was above.
  func showWayToEnd(_ unseen: Int?)
}

/// What draws the overview beside the page.
@MainActor
public protocol ConversationOverviewBand: AnyObject {
  /// Its width and what the messages give up for it; `nil` hides it, and the system's scroll bar
  /// comes back.
  func place(_ placement: ConversationOverviewLayout.Placement?)
  func show(_ drawing: OverviewDrawing)
  /// What is read, framed; `progress`, how far in the conversation, from 0 to 1.
  func showFrame(_ frame: (top: Double, height: Double)?, progress: Double, isDragged: Bool)
  func showPreview(_ preview: OverviewPreview?)
  /// The kinds of moments, and how many there are of each, changed.
  func filtersChanged()
}

/// The overview of the conversation on Windows and Linux (#903), as `ConversationOverview` is on
/// the Mac: it follows the model and what the page tells of its rows, and asks both views for what
/// changed. The page holds a part of the conversation only (`ConversationReader`): going anywhere
/// else has it written there first.
@MainActor
public final class ConversationOverviewDriver {
  public enum Key: Sendable { case up, down, pageUp, pageDown, home, end }

  public struct Filter: Equatable, Sendable {
    public var kind: ConversationMomentKind
    public var count: Int
    public var isShown: Bool
  }

  public let reader: ConversationReader
  public weak var page: (any ConversationOverviewPage)?
  public weak var band: (any ConversationOverviewBand)?
  /// A moment was brought up: said to a screen reader, whose focus stays where it is.
  public var revealed: (OverviewPreview.Item) -> Void = { _ in }
  /// A bookmark was set, or taken away.
  public var bookmarked: (Bool) -> Void = { _ in }

  /// What a screen reader calls the overview.
  public static var accessibleName: String {
    String(localized: "Conversation overview", bundle: .module)
  }
  /// Said once a bookmark is set or taken away.
  public static func said(bookmarked isSet: Bool) -> String {
    isSet
      ? String(localized: "Bookmark added", bundle: .module)
      : String(localized: "Bookmark removed", bundle: .module)
  }

  /// Over the drawing, where the filters are.
  public static let filterHeight = 28.0
  /// What a line of the keyboard and of the wheel scrolls.
  public static let lineStep = 48.0
  /// The size of the messages' text, which nothing changes there yet.
  static let textSize = 14.0
  /// The drawing is made again at most that often while the agent writes.
  static let drawInterval = Duration.milliseconds(200)

  private var theme: ConversationTheme = .desktop(isDark: false)
  /// The margins of the column of messages, and the room between two of its blocks.
  private var margins = (leading: 32.0, trailing: 32.0)
  private var spacing = 0.0
  private var pane = (width: 0.0, height: 0.0)
  private var placement: ConversationOverviewLayout.Placement?

  public private(set) var layout = ConversationOverviewLayout()
  private var scale = ConversationOverviewLayout.Scale.linear(
    ConversationOverviewLayout.maximumScale)
  private var blocksRevision = -1
  private weak var model: ConversationModel?

  private var grab: Double?
  private var dragged: Double?
  private var holdsMeasures = false
  private var pointer: CGPoint?
  private var preview: OverviewPreview?

  private var state = State()
  private var tracking = 0
  private var lastDrawing: ContinuousClock.Instant?
  private var waitsToDraw = false

  /// What is followed of the model.
  private struct State: Equatable {
    var isShown = false
    var compresses = false
    var hidden: Set<String> = []
    var blocks = -1
    var measures = 0
    var moments = 0
    var reveals = 0
    var ends = 0
    var echoes = 0
    var lit: String?
    var unseen: Int?

    init() {}

    @MainActor
    init(_ model: ConversationModel, awaitsHistory: Bool) {
      isShown = model.usesMoments && !model.blocks.isEmpty && !awaitsHistory
      compresses = model.appearance.compressesOlderOverview
      hidden = model.appearance.hiddenMomentKinds
      blocks = model.blocksRevision
      measures = model.overview.measureRevision
      moments = model.momentsRevision
      reveals = model.revealRequest
      ends = model.scrollToBottomRequest
      echoes = model.echoes.count
      lit = model.highlightedBlockID
      unseen = model.unseenMessages
    }
  }

  public init(reader: ConversationReader) {
    self.reader = reader
    reader.onShow = { [weak self] in self?.modelChanged() }
  }

  /// The views are there: what is shown already is drawn.
  public func connect(page: any ConversationOverviewPage, band: any ConversationOverviewBand) {
    self.page = page
    self.band = band
    // Its place may be known already, by what was told of the page before.
    band.place(placement)
    modelChanged()
  }

  public var isShown: Bool { placement != nil }
  /// The milliseconds the longest drawing took, and the block read at the top: for the interface's
  /// proof.
  public private(set) var slowestDrawing = 0.0
  public var topBlockID: String? { model?.overview.top?.blockID }

  // MARK: - The model

  private func modelChanged() {
    model = reader.model
    // A conversation opens on its end, wherever its reader was the last time.
    model?.followEnd()
    model?.selectedBlockID = { [weak self] in self?.page?.selectedBlockID() }
    model?.selectedBookmarkPlace = { [weak self] in
      self?.page?.selectedPassage().flatMap {
        self?.bookmarkPlace(near: $0.passage, in: $0.blockID)
      }
    }
    model?.visibleBookmarkPlace = { [weak self] in self?.visiblePassage() }
    model?.bookmarkToggled = { [weak self] _, isSet in self?.bookmarked(isSet) }
    layout = ConversationOverviewLayout()
    blocksRevision = -1
    grab = nil
    dragged = nil
    holdsMeasures = false
    pointer = nil
    setPreview(nil)
    state = State()
    follow(isNew: true)
  }

  /// The bookmark beside a passage, to take it away, or the passage: a message folded shows its
  /// bookmarks as one.
  private func bookmarkPlace(near passage: Int, in blockID: String) -> SelectionPlace? {
    let marked = reader.shown.first { $0.id == blockID }?.bookmark(beside: passage)
    return bookmarkPlace(marked ?? passage, in: blockID)
  }

  /// A passage as the model names a place of a message.
  private func bookmarkPlace(_ passage: Int, in blockID: String) -> SelectionPlace? {
    guard let model, let block = model.blocks.first(where: { $0.id == blockID }) else { return nil }
    let units = model.units(in: block)
    guard units.indices.contains(passage) else { return nil }
    return SelectionPlace(
      block: blockID, segment: units[passage].segment, offset: units[passage].range.location)
  }

  /// The first passage that starts in what is read, of the message at its top.
  private func visiblePassage() -> SelectionPlace? {
    guard let page, let top = model?.overview.top,
      let block = reader.shown.first(where: { $0.id == top.blockID })
    else { return nil }
    let passages = Set(block.paragraphs.compactMap(\.passage)).sorted()
    let first =
      passages.first { passage in
        page.place(ofPassage: passage, in: block.id).map { $0.top >= top.offset - 0.5 } ?? false
      } ?? passages.last
    return bookmarkPlace(near: first ?? 0, in: block.id)
  }

  private func follow(isNew: Bool = false) {
    tracking += 1
    let token = tracking
    let model = model
    let next = Observation.withObservationTracking {
      model.map { State($0, awaitsHistory: reader.awaitsHistory) } ?? State()
    } onChange: { [weak self] in
      // Called as the change begins: the model is read again once it is made.
      Task { @MainActor [weak self] in
        guard let self, self.tracking == token else { return }
        self.follow()
      }
    }
    let previous = state
    state = next
    // A moment asked for while the history is read is brought up once it is (#924).
    if reader.awaitsHistory { state.reveals = previous.reveals }
    if isNew || next.isShown != previous.isShown { place() }
    guard page != nil else { return }
    if isNew || next.unseen != previous.unseen { page?.showWayToEnd(next.unseen) }
    if next.isShown {
      if isNew || !previous.isShown {
        rowsChanged()
        draw()
      } else if (next.blocks, next.measures, next.moments, next.compresses)
        != (previous.blocks, previous.measures, previous.moments, previous.compresses)
      {
        scheduleDrawing()
      }
      if isNew || next.moments != previous.moments || next.blocks != previous.blocks
        || next.hidden != previous.hidden
      {
        band?.filtersChanged()
      }
    }
    guard !isNew else {
      page?.light(next.lit)
      return
    }
    // A message just sent is at the end, wherever the reader was.
    if next.ends != previous.ends, next.echoes > previous.echoes { goToEnd() }
    if next.reveals != previous.reveals, let id = model?.revealedBlockID { reveal(id) }
    // Once its block is on the page.
    if next.lit != previous.lit { page?.light(next.lit) }
  }

  // MARK: - The views

  /// The screen draws finer, or coarser: the window went to another one.
  public func scaleChanged() { draw() }

  /// The room the page and the overview share, and the margins of the messages in it.
  public func resized(width: Double, height: Double) {
    guard width != pane.width || height != pane.height else { return }
    let isWider = width != pane.width
    pane = (width, height)
    if isWider { place() }
    draw()
  }

  /// - Parameters:
  ///   - margins: those of the column of messages.
  ///   - spacing: the room the page leaves between two blocks, outside the height of its rows.
  public func dress(
    _ theme: ConversationTheme, margins: (leading: Double, trailing: Double), spacing: Double
  ) {
    self.theme = theme
    self.margins = margins
    self.spacing = spacing
    place()
    draw()
  }

  private func place() {
    let next: ConversationOverviewLayout.Placement? =
      state.isShown && pane.width > 0
      ? ConversationOverviewLayout.placement(
        paneWidth: pane.width, contentWidth: theme.layout.contentWidth,
        leadingMargin: margins.leading, trailingMargin: margins.trailing) : nil
    guard next != placement else { return }
    placement = next
    band?.place(next)
  }

  /// The page wrote blocks, or laid them out again.
  public func rowsChanged() {
    guard state.isShown else { return followReader() }
    // Another conversation's page is written before `onShow` says so.
    guard let model, reader.model === model, let page else { return }
    model.overview.rowsLaidOut(
      page.rows().filter {
        $0.id != ConversationTextBlock.earlierID && $0.id != ConversationTextBlock.laterID
      }
      .map { ($0.id, CGRect(x: 0, y: $0.top, width: 0, height: $0.height)) })
    // Where its bookmarks are, for the overview and for Next Moment.
    for block in reader.shown where block.mark == .set {
      model.recordBookmarkPositions(
        block.marked.sorted().compactMap { passage in
          page.place(ofPassage: passage, in: block.id).map {
            ParagraphBookmarkPosition(unit: passage, top: $0.top, height: $0.height)
          }
        }, for: block.id)
    }
    scrolled()
  }

  /// Whether the reader is at the end of the conversation or above, which the model counts the
  /// messages that come by. With the overview or without.
  private func followReader() {
    guard let model, reader.model === model, let page else { return }
    let visible = page.visible
    guard visible.height > 0 else { return }
    if reader.endShown != nil {
      // The end of this page is not that of the conversation.
      model.jumpAway()
    } else {
      model.scrollGeometryChanged(
        contentFrame: CGRect(
          x: 0, y: -visible.top, width: 0,
          height: visible.top + visible.height + page.distanceToEnd),
        viewportHeight: visible.height)
      // Its lines are still being laid out: it passes above the end on its way there.
      if page.isSentToEnd { model.followEnd() }
    }
  }

  /// The page stays where the reader is rather than at its end: under a title just unfolded.
  public func leftEnd() { model?.jumpAway() }

  public func scrolled() {
    followReader()
    guard state.isShown, let model, reader.model === model, let visible = page?.visible else {
      return
    }
    model.overview.scrolled(readableTop: visible.top, readableHeight: visible.height)
    showFrame()
  }

  // MARK: - The drawing

  private var metrics: ConversationOverviewLayout.Metrics {
    let available =
      pane.width - margins.leading - margins.trailing - (placement?.reserved ?? 0)
    let column = min(theme.layout.contentWidth, max(available, 200))
    // By steps, as on the Mac: a window resized does not have each block estimated at each frame.
    return ConversationOverviewLayout.Metrics(
      columnWidth: (column / 40).rounded() * 40, textSize: Self.textSize,
      lineHeight: theme.layout.lineHeight, blockSpacing: spacing,
      paragraphSpacing: theme.layout.paragraphSpacing)
  }

  public var drawingHeight: Double { max(pane.height - Self.filterHeight, 0) }

  private func scheduleDrawing() {
    guard !waitsToDraw else { return }
    let elapsed = lastDrawing.map { ContinuousClock.now - $0 } ?? Self.drawInterval
    guard elapsed < Self.drawInterval else { return draw() }
    waitsToDraw = true
    Task { [weak self] in
      try? await Task.sleep(for: Self.drawInterval - elapsed)
      guard let self else { return }
      self.waitsToDraw = false
      self.draw()
    }
  }

  private func draw() {
    guard let model, let placement, let band, drawingHeight > 0 else { return }
    let started = ContinuousClock.now
    lastDrawing = started
    defer {
      let taken = (ContinuousClock.now - started) / .milliseconds(1)
      slowestDrawing = max(slowestDrawing, taken)
    }
    layOut(model)
    scale = layout.scale(forHeight: drawingHeight, logarithmic: state.compresses)
    band.show(
      OverviewDrawing(
        layout: layout, scale: scale, moments: model.shownMoments, theme: theme,
        width: placement.width, height: drawingHeight))
    showFrame()
    if let pointer { _ = hovered(at: pointer) }
  }

  private func layOut(_ model: ConversationModel) {
    let changedFrom = model.takeBlocksChangedFrom()
    let tracker = model.overview
    let metrics = metrics
    if metrics != layout.metrics {
      // Heights measured at another width no longer hold.
      if layout.metrics != nil { tracker.forgetMeasures() }
      layout = ConversationOverviewLayout(
        blocks: model.blocks, measured: tracker.measured, metrics: metrics,
        shapes: tracker.shapes)
    } else if model.blocksRevision != blocksRevision {
      // Only what changed, at the end of a conversation that grows.
      layout = layout.replacing(
        from: changedFrom ?? 0, blocks: model.blocks, measured: tracker.measured,
        shapes: tracker.shapes)
    } else if grab != nil {
      // Laid out again once the drag ends: the drawing would move under the pointer.
      holdsMeasures = true
    } else {
      layout = layout.remeasured(tracker.measured)
    }
    blocksRevision = model.blocksRevision
  }

  private var frame: (top: Double, height: Double)? {
    model.flatMap { OverviewGeometry.thumb(tracker: $0.overview, layout: layout, scale: scale) }
  }

  /// How far the top of what is read is, of all it can go down.
  public var progress: Double {
    guard let tracker = model?.overview, let top = tracker.top,
      let index = layout.index(of: top.blockID)
    else { return 1 }
    let room = layout.height - tracker.readableHeight
    guard room > 0 else { return 1 }
    return min(max(layout.y(of: .init(index: index, offset: top.offset)) / room, 0), 1)
  }

  private func showFrame() {
    guard placement != nil else { return }
    band?.showFrame(frame, progress: progress, isDragged: grab != nil)
  }

  // MARK: - The pointer, from the top left of the drawing

  /// A click on a moment brings it up; anywhere else, the frame is taken, centred there unless it
  /// was under the pointer.
  public func pressed(at point: CGPoint) {
    guard let model, placement != nil else { return }
    if let touched = OverviewGeometry.cluster(
      near: point, moments: model.shownMoments, layout: layout, scale: scale)?.touched
    {
      let placed = model.shownMoments[touched]
      // Nothing more until the button is released.
      grab = .infinity
      guard model.blocks.indices.contains(placed.blockIndex) else { return }
      model.revealMoment(
        model.blocks[placed.blockIndex].id, unit: placed.moment.unit,
        bookmark: placed.moment.kind == .bookmark, moment: placed.moment)
      return
    }
    grab = OverviewGeometry.grab(
      at: point.y, thumb: frame, readableHeight: model.overview.readableHeight, scale: scale)
    setPreview(nil)
    drag(to: point.y)
  }

  /// The page follows the last place of the pointer, not each: a page is written for some.
  public func moved(to point: CGPoint) {
    guard let grab, grab.isFinite else { return }
    let isWaiting = dragged != nil
    dragged = point.y
    guard !isWaiting else { return }
    Task { [weak self] in
      guard let self, let y = self.dragged else { return }
      self.dragged = nil
      self.drag(to: y)
    }
  }

  public func released() {
    guard grab != nil else { return }
    if let y = dragged {
      dragged = nil
      drag(to: y)
    }
    grab = nil
    if holdsMeasures {
      holdsMeasures = false
      draw()
    } else {
      showFrame()
    }
  }

  private func drag(to y: Double) {
    guard let grab, grab.isFinite, scale.factor > 0 else { return }
    go(to: scale.documentY(at: y) - grab)
  }

  /// The pointer is there, or left. Whether what is under it is a link.
  public func hovered(at point: CGPoint?) -> Bool {
    pointer = point
    guard let point, let model, placement != nil, grab == nil,
      let cluster = OverviewGeometry.cluster(
        near: point, moments: model.shownMoments, layout: layout, scale: scale)
    else {
      setPreview(nil)
      return false
    }
    let blocks = model.blocks
    let items = model.shownMoments[cluster.moments].prefix(OverviewPreview.limit).map {
      OverviewPreview.Item(
        moment: $0.moment,
        block: blocks.indices.contains($0.blockIndex) ? blocks[$0.blockIndex] : nil,
        agentName: model.agentName)
    }
    setPreview(
      OverviewPreview(
        y: cluster.y, items: items, more: cluster.moments.count - items.count))
    return true
  }

  private func setPreview(_ next: OverviewPreview?) {
    guard next != preview else { return }
    preview = next
    band?.showPreview(next)
  }

  // MARK: - Going somewhere

  public func press(_ key: Key) {
    guard let page else { return }
    let screen = page.visible.height * 0.9
    switch key {
    case .up: page.scroll(by: -Self.lineStep)
    case .down: page.scroll(by: Self.lineStep)
    case .pageUp: page.scroll(by: -screen)
    case .pageDown: page.scroll(by: screen)
    case .home: go(to: 0)
    case .end: goToEnd()
    }
  }

  /// Asked by a screen reader, from 0 to 1.
  public func go(toProgress progress: Double) {
    guard let model else { return }
    go(to: progress * (layout.height - model.overview.readableHeight))
  }

  public func goToEnd() {
    model?.followEnd()
    reader.showEnd()
    page?.scrollToEnd()
  }

  /// To a point of the conversation, as the overview lays it out.
  private func go(to y: Double) {
    guard let model, let page else { return }
    let end = max(layout.height - model.overview.readableHeight, 0)
    guard y < end - 1 else { return goToEnd() }
    model.jumpAway()
    let y = max(y, 0)
    guard let position = layout.position(atY: y) else { return }
    write(around: y)
    // The first message with the margin over it.
    guard y > 0 else { return page.scroll(by: -1_000_000_000) }
    page.scroll(to: layout.ids[position.index], offset: position.offset)
  }

  private func reveal(_ blockID: String) {
    guard let model else { return }
    if model.blocksRevision != blocksRevision { draw() }
    guard let index = layout.index(of: blockID), model.blocks.indices.contains(index) else {
      return
    }
    write(around: layout.tops[index])
    if let moment = model.revealedMoment, moment.kind == .bookmark, moment.unit > 0 {
      page?.scroll(to: blockID, passage: moment.unit)
    } else {
      page?.scroll(to: blockID, offset: 0)
    }
    if let moment = model.revealedMoment {
      revealed(
        OverviewPreview.Item(
          moment: moment, block: model.blocks[index], agentName: model.agentName))
    }
  }

  /// Has the page hold what is read from there: as it is when it does already, else a screen
  /// before and two after, whatever the blocks' heights.
  private func write(around y: Double) {
    let height = max(page?.visible.height ?? 0, 400)
    guard let first = layout.position(atY: y)?.index,
      let last = layout.position(atY: y + height)?.index
    else { return }
    let shown = reader.shownRange
    guard !shown.contains(first) || !shown.contains(last) else { return }
    let start = layout.position(atY: y - height)?.index ?? first
    let end = layout.position(atY: y + 2 * height)?.index ?? last
    reader.show(blocks: start..<(end + 1))
  }

  // MARK: - The kinds of moments

  /// How many there are of each, and whether they are shown: in every session, as on the Mac.
  public var filters: [Filter] {
    // Every kind, always: a menu may be made before a conversation is shown.
    guard let model else {
      return ConversationMomentKind.allCases.map { Filter(kind: $0, count: 0, isShown: true) }
    }
    let appearance = model.appearance
    // A message bookmarked at its start is drawn as its bookmark alone, while those are shown.
    let drawn =
      appearance.shows(.bookmark)
      ? ConversationMoments.shown(model.moments, hiding: []) : model.moments
    let counts = Dictionary(grouping: drawn, by: \.moment.kind).mapValues(\.count)
    return ConversationMomentKind.allCases.map {
      Filter(kind: $0, count: counts[$0] ?? 0, isShown: appearance.shows($0))
    }
  }

  public func setShown(_ isShown: Bool, _ kind: ConversationMomentKind) {
    model?.setMomentKindShown?(kind, isShown)
  }
}
