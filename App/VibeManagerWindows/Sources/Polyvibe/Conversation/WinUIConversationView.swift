#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation
  import WinUI
  import WindowsFoundation

  /// The conversation on Windows (#495, #881): an element per block, one under the other in a
  /// `ScrollViewer`, drawn by `ConversationElements`. A page is 60 blocks: what each element costs
  /// (#763) stays bounded, and only the blocks that changed are drawn again.
  @MainActor
  final class WinUIConversationView: ConversationTextView {
    /// The page: the theme's colour, its picture and the veil over it (#509), under the text.
    /// swift-winui 0.2.2 does not project `ImageBrush`: the picture is an `Image`, which fills the
    /// page keeping its proportions (`UniformToFill`) and is clipped to it, as the Mac's is.
    let page: WinUI.Grid
    let scrollViewer: WinUI.ScrollViewer
    private let backdrop: WinUI.Image
    private let veil: WinUI.Border
    /// Called with the action of a link clicked: a fold, an address, the earlier messages.
    var perform: (ConversationTextAction) -> Void = { _ in }
    /// Called when the reader scrolls to the top of the page.
    var reachedTop: () -> Void = {}
    /// Called when the reader reaches the end of a page that stops before the conversation's.
    var reachedEnd: () -> Void = {}
    /// The overview, once the shell gives it (#903).
    private(set) var band: WinUIOverviewBand?
    private weak var driver: ConversationOverviewDriver?
    /// Sets a bookmark on the message under the pointer: one for the page, left of it.
    private let offer: WinUI.Button
    private let offerGlyph = NativeLook.glyph(.bookmark, size: 14)
    private var offered: (blockID: String, passage: Int)?
    private var litBlock: String?
    /// Back to the end of the conversation (#913), over its bottom while the reader is above.
    private let wayToEnd = WinUI.Button()
    private let wayToEndWords = WinUI.TextBlock()
    private let wayToEndGlyph = NativeLook.glyph(.down, size: 12)
    /// Under the pointer. WinUI looks its resources up once: their colours follow the theme.
    private let wayToEndFill = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    private let wayToEndStroke = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    /// The messages it says came meanwhile; `nil` while it is hidden.
    private(set) var unseen: Int?

    private let stack: WinUI.StackPanel
    private let elements: ConversationElements
    private(set) var blocks: [ConversationTextBlock] = []
    private var isLoadingEarlier = false
    private var contrast: ModelWatch<Bool>?

    init() {
      elements = ConversationElements(theme: .desktop(isDark: false))
      stack = WinUI.StackPanel()
      scrollViewer = WinUI.ScrollViewer()
      NativeAccessibility.setLabel(ComposerWords.conversation, of: scrollViewer)
      scrollViewer.horizontalScrollBarVisibility = .disabled
      scrollViewer.verticalScrollBarVisibility = .auto
      stack.horizontalAlignment = .center
      scrollViewer.content = stack
      backdrop = WinUI.Image()
      backdrop.stretch = .uniformToFill
      backdrop.isHitTestVisible = false
      veil = WinUI.Border()
      veil.isHitTestVisible = false
      page = WinUI.Grid()
      page.children.append(backdrop)
      page.children.append(veil)
      page.children.append(scrollViewer)
      offer = WinUI.Button()
      page.children.append(offer)
      page.children.append(wayToEnd)
      elements.perform = { [weak self] in self?.perform($0) }
      elements.keepingPlace = { [weak self] images, change in
        guard let self else { return change() }
        self.keepPlace(of: images, during: change)
      }
      // The first theme applied is often the one it starts with, which `applyTheme` skips.
      dressPage()
      // A theme of the user's is the same in high contrast: the grounds are not.
      contrast = ModelWatch({ DesktopDisplay.shared.increasedContrast }) { [weak self] _ in
        self?.drawAgain()
      }
      scrollViewer.sizeChanged.addHandler { [weak self] _, args in
        let lost = args.map { Double($0.previousSize.height - $0.newSize.height) } ?? 0
        MainActor.assumeIsolated { self?.sizeChanged(heightLost: max(lost, 0)) }
      }
      stack.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.driver?.rowsChanged() }
      }
      // The reader takes the page from where it was being sent: before the scroll viewer, which
      // keeps the wheel for itself.
      stack.pointerWheelChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.sent = nil }
      }
      page.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.paneChanged() }
      }
      dressOffer()
      prepareWayToEnd()
      scrollViewer.viewChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.viewChanged() }
      }
    }

    /// What a screen reader calls it, when it is not the session's.
    func setName(_ name: String) { NativeAccessibility.setLabel(name, of: scrollViewer) }

    // MARK: - Changes

    func apply(_ change: ConversationTextChange) {
      if change.kind == .middle || change.kind == .end, change.keepsText(of: blocks),
        zip(blocks[change.range], change.blocks).allSatisfy({
          $0.mark == $1.mark && $0.marked == $1.marked
        })
      {
        // Only whether commands can be run: drawn again, the blocks would lose the text selected
        // in them, and the button the keyboard.
        blocks.replaceSubrange(change.range, with: change.blocks)
        for block in change.blocks { elements.showWhetherRuns(block) }
        return
      }
      // Not the end of a page that stops before the conversation's: nobody follows that one.
      // The whole page: what stood for a conversation being read, or an earlier part of it.
      let opens = change.range == 0..<blocks.count
      let wasAtEnd = staysAtEnd && change.kind != .later && change.kind != .jumped
      if change.kind == .jumped || change.kind == .later {
        // The page is somewhere else until it is told where to go: neither end is a request.
        isLoadingEarlier = true
      }
      let offset = currentOffset
      let extent = scrollViewer.extentHeight
      let clicked = elements.takeClicked()
      let held = clicked == nil ? keyboardTitle(in: change.range) : nil
      replace(change.range, with: change.blocks)
      try? scrollViewer.updateLayout()
      // Another conversation opens on its end, wherever the reader was in the one before. A title
      // unfolded stays under the pointer.
      if change.kind == .replaced || (wasAtEnd && opens && clicked == nil) {
        send(to: .end)
      } else if wasAtEnd, change.kind != .start, clicked == nil {
        // Not held there: the reader may go up between two changes of an answer.
        go(to: Double(Int32.max))
      } else if change.kind == .start {
        sent = nil
        // What was added above the reader moves what they read down by as much.
        go(to: offset + scrollViewer.extentHeight - extent)
      } else if clicked != nil {
        sent = nil
        if wasAtEnd { driver?.leftEnd() }
      }
      if let clicked, let button = elements.title(of: clicked.target) {
        _ = try? button.focus(clicked.focus == .unfocused ? .programmatic : clicked.focus)
      } else if let held, let button = elements.title(of: held) {
        _ = try? button.focus(.keyboard)
      }
      moveOffer(to: nil)
      driver?.rowsChanged()
      if change.kind == .start || change.kind == .later || change.kind == .jumped {
        NativeHooks.afterIdle { [weak self] in self?.isLoadingEarlier = false }
      }
    }

    /// The session's theme, light or dark as the system is: its page, its picture under a veil of
    /// the page's colour, and the blocks drawn again in its colours and families.
    func applyTheme(_ theme: ConversationTheme) {
      guard theme != elements.theme else { return }
      elements.theme = theme
      band?.applyTheme(theme)
      dressPage()
      drawAgain()
    }

    private func dressPage() {
      let theme = elements.theme
      let color = theme.background
      page.requestedTheme = theme.isDark ? .dark : .light
      page.background = elements.brush(color)
      stack.spacing = theme.layout.blockSpacing
      stack.margin = WinUI.Thickness(
        left: theme.layout.sideMargin, top: theme.layout.topPadding,
        right: theme.layout.sideMargin, bottom: 20)
      offerGlyph.foreground = elements.brush(theme.secondaryText)
      dressWayToEnd()
      dressOverview()
      fitColumn()
      if let image = theme.backdrop.localImage {
        backdrop.source = WinUI.BitmapImage(WindowsFoundation.Uri(image.absoluteString))
        veil.background = elements.brush(
          ThemeColor(
            red: color.red, green: color.green, blue: color.blue,
            opacity: theme.backdrop.shownVeil))
      } else {
        backdrop.source = nil
        veil.background = nil
      }
    }

    /// A page read to its end stays there once its lines have wrapped again, or once the message
    /// typed under it has taken some of its height.
    private func sizeChanged(heightLost: Double) {
      let end =
        scrollViewer.scrollableHeight - heightLost - ConversationScrollState.bottomTolerance
      let (wasAtEnd, width) = (
        destination.map { $0 == .end } ?? (scrollViewer.verticalOffset >= end), stack.width
      )
      fitColumn()
      if sent != nil { settle() }
      guard wasAtEnd, stack.width != width || heightLost > 0 else { return }
      NativeHooks.afterIdle { [weak self] in
        guard let self else { return }
        try? self.scrollViewer.updateLayout()
        self.scrollToEnd()
      }
    }

    /// The column's width is given, not only bounded: a scroll viewer centres what it holds by the
    /// width that asks for, its longest line's, and the column went off the page on its right.
    private func fitColumn() {
      let layout = elements.theme.layout
      let room = scrollViewer.actualWidth - 2 * layout.sideMargin
      guard room > 0 else { return }
      let width = min(room, layout.contentWidth)
      if stack.width != width { stack.width = width }
    }

    /// The title of these blocks the keyboard is on, if it is in sight: the focus given back to one
    /// that is not would scroll the page to it.
    private func keyboardTitle(in range: Range<Int>) -> ConversationElements.Target? {
      guard let title = elements.titleWithKeyboard(in: blocks[range]),
        let place = try? title.button.transformToVisual(scrollViewer)
          .transformPoint(WindowsFoundation.Point(x: 0, y: 0)),
        place.y >= 0, Double(place.y) < scrollViewer.viewportHeight
      else { return nil }
      return title.target
    }

    private func drawAgain() {
      let shown = blocks
      guard !shown.isEmpty else { return }
      let held = keyboardTitle(in: 0..<shown.count)
      let (wasAtEnd, offset) = (staysAtEnd, currentOffset)
      replace(0..<shown.count, with: shown)
      try? scrollViewer.updateLayout()
      if wasAtEnd { send(to: .end) } else { go(to: offset) }
      if let held { _ = try? elements.title(of: held)?.focus(.keyboard) }
      driver?.rowsChanged()
    }

    private func replace(_ range: Range<Int>, with replacement: [ConversationTextBlock]) {
      guard let children = stack.children else { return }
      elements.forget(blocks[range])
      for _ in range { children.removeAt(UInt32(range.lowerBound)) }
      for (index, block) in replacement.enumerated() {
        children.insertAt(UInt32(range.lowerBound + index), elements.element(of: block))
      }
      blocks.replaceSubrange(range, with: replacement)
      elements.pictures?.keep(blocks.flatMap(\.pictures))
      if replacement.contains(where: { $0.id == litBlock }) { paintLight() }
    }

    // MARK: - Scrolling

    /// Where the page was last sent: the scroll viewer moves later, and until then gives the place
    /// it leaves.
    private var pending: Double?
    private var currentOffset: Double { pending ?? scrollViewer.verticalOffset }

    /// Where the page is sent: a point of a block, or its end.
    private enum Destination: Equatable {
      case block(String, offset: Double)
      case passage(String, Int)
      case end
    }
    /// Where the page was just sent, brought there again until it has stayed. The scroll viewer
    /// forgets where it was asked to go when it is laid out before it went: as a conversation
    /// opens, the overview takes its place beside the page then. Counted in looks at the page, not
    /// in time: a page not shown yet, or a window held by its first messages, would use it up.
    private var sent: (to: Destination, looks: Int, inPlace: Int)?
    private var settles = false
    /// Half a second in place, and a page that never gets there let go after a dozen.
    private static let looksInPlace = 16
    private static let looks = 400

    private var destination: Destination? { sent?.to }

    /// Whether what is written, or laid out again, keeps the page at its end: it is there, or on
    /// its way.
    private var staysAtEnd: Bool { destination.map { $0 == .end } ?? isAtEnd }

    private func send(to destination: Destination) {
      sent = (destination, 0, 0)
      if let wanted = place(of: destination) { go(to: wanted) }
      settle()
    }

    private func settle() {
      guard !settles else { return }
      settles = true
      Task { [weak self] in
        while self?.bringsBack() == true { try? await Task.sleep(for: .milliseconds(30)) }
        self?.settles = false
      }
    }

    /// Asks again for the place the page was sent to, unless it is there; `false` once it is over,
    /// or until the page has a height (`sizeChanged`).
    private func bringsBack() -> Bool {
      guard let sent, sent.inPlace < Self.looksInPlace, sent.looks < Self.looks,
        let wanted = place(of: sent.to)
      else {
        self.sent = nil
        pending = nil
        return false
      }
      guard scrollViewer.viewportHeight > 0 else { return false }
      self.sent?.looks += 1
      let reachable = min(max(wanted, 0), scrollViewer.scrollableHeight)
      if abs(reachable - scrollViewer.verticalOffset) > 0.5 {
        try? scrollViewer.updateLayout()
        go(to: wanted)
      } else {
        self.sent?.inPlace += 1
      }
      return true
    }

    private func place(of destination: Destination) -> Double? {
      switch destination {
      case .end: return Double(Int32.max)
      case .block(let id, let offset):
        guard let element = element(ofBlock: id) as? WinUI.FrameworkElement else { return nil }
        let inside = min(offset, max(element.actualHeight - 1, 0))
        return stack.margin.top + Double(element.actualOffset.y) + inside
      case .passage(let id, let passage):
        let top = elements.places(of: id).first { $0.passage == passage }?.top ?? 0
        return place(of: .block(id, offset: max(top - 8, 0)))
      }
    }

    /// As near as the model takes for the end: it counts the messages that come from there on.
    private var isAtEnd: Bool { distanceToEnd <= ConversationScrollState.bottomTolerance }

    private func viewChanged() {
      pending = nil
      driver?.scrolled()
      moveOffer(to: nil)
      // On its way somewhere, it may pass by an end: nobody asked for what is past it.
      guard !isLoadingEarlier, destination == nil, scrollViewer.scrollableHeight > 0 else { return }
      if scrollViewer.verticalOffset <= 1, blocks.first?.id == ConversationTextBlock.earlierID {
        isLoadingEarlier = true
        reachedTop()
      } else if isAtEnd, blocks.last?.id == ConversationTextBlock.laterID {
        isLoadingEarlier = true
        reachedEnd()
      }
    }

    // MARK: - The overview

    func connect(_ driver: ConversationOverviewDriver) {
      self.driver = driver
      let band = WinUIOverviewBand(driver: driver)
      self.band = band
      band.applyTheme(elements.theme)
      band.placed = { [weak self] in self?.placed($0) }
      page.children.append(band.element)
      page.children.append(band.preview)
      dressOverview()
      driver.connect(page: self, band: band)
      paneChanged()
    }

    private func dressOverview() {
      let layout = elements.theme.layout
      driver?.dress(
        elements.theme, margins: (layout.sideMargin, layout.sideMargin),
        spacing: layout.blockSpacing)
    }

    /// The overview takes the place of the scroll bar, which comes back without it.
    private func placed(_ placement: ConversationOverviewLayout.Placement?) {
      scrollViewer.verticalScrollBarVisibility = placement == nil ? .auto : .hidden
      let reserved = placement?.reserved ?? 0
      wayToEnd.margin = WinUI.Thickness(left: 0, top: 0, right: reserved, bottom: 10)
      guard scrollViewer.margin.right != reserved else { return }
      scrollViewer.margin = WinUI.Thickness(left: 0, top: 0, right: reserved, bottom: 0)
    }

    var showsLight: Bool {
      litBlock != nil && (element(ofBlock: litBlock) as? WinUI.Panel)?.background != nil
    }
    var hasScrollBar: Bool { scrollViewer.verticalScrollBarVisibility == .auto }

    private func paneChanged() {
      driver?.resized(width: page.actualWidth, height: page.actualHeight)
    }

    private func element(ofBlock id: String?) -> WinUI.UIElement? {
      guard let id, let index = blocks.firstIndex(where: { $0.id == id }),
        let children = stack.children, index < Int(children.count)
      else { return nil }
      return children.getAt(UInt32(index))
    }

    // MARK: - Back to the end

    private func prepareWayToEnd() {
      let row = WinUI.StackPanel()
      row.orientation = .horizontal
      row.spacing = 5
      row.horizontalAlignment = .center
      wayToEndWords.fontSize = 12.5
      wayToEndWords.fontWeight = UWP.FontWeight(weight: 600)
      row.children.append(wayToEndGlyph)
      row.children.append(wayToEndWords)
      wayToEnd.content = row
      wayToEnd.minWidth = 28
      wayToEnd.minHeight = 28
      wayToEnd.height = 28
      wayToEnd.cornerRadius = WinUI.CornerRadius(
        topLeft: 14, topRight: 14, bottomRight: 14, bottomLeft: 14)
      wayToEnd.horizontalAlignment = .center
      wayToEnd.verticalAlignment = .bottom
      wayToEnd.margin = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 10)
      // What is being typed keeps the keyboard.
      wayToEnd.allowFocusOnInteraction = false
      wayToEnd.visibility = .collapsed
      wayToEnd.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.driver?.goToEnd() }
      }
      // WinUI's own, under the pointer, would let the lines read through.
      if let resources = wayToEnd.resources {
        for state in ["PointerOver", "Pressed"] {
          _ = resources.insert("ButtonBackground\(state)", wayToEndFill)
          _ = resources.insert("ButtonBorderBrush\(state)", wayToEndStroke)
        }
      }
      dressWayToEnd()
    }

    private func dressWayToEnd() {
      let theme = elements.theme
      // Opaque, over the lines read.
      wayToEnd.background = elements.brush(theme.raised)
      wayToEnd.borderBrush = elements.brush(theme.border)
      wayToEnd.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      wayToEndGlyph.foreground = elements.brush(theme.text)
      wayToEndWords.foreground = elements.brush(theme.text)
      wayToEndFill.color = NativeLook.color(theme.raised)
      wayToEndStroke.color = NativeLook.color(theme.accent)
    }

    func showWayToEnd(_ unseen: Int?) {
      self.unseen = unseen
      guard let unseen else {
        if wayToEnd.focusState != .unfocused { _ = try? scrollViewer.focus(.programmatic) }
        wayToEnd.visibility = .collapsed
        return
      }
      let words = MomentLook.wayToEnd(unseen)
      wayToEndWords.text = words
      wayToEndWords.visibility = unseen > 0 ? .visible : .collapsed
      // The arrow alone is a circle as tall as the pill with words.
      let side = unseen > 0 ? 12.0 : 0
      wayToEnd.padding = WinUI.Thickness(left: side, top: 0, right: side, bottom: 0)
      WinUI.AutomationProperties.setName(wayToEnd, words)
      WinUI.ToolTipService.setToolTip(wayToEnd, unseen > 0 ? nil : words)
      wayToEnd.visibility = .visible
    }

    /// The buttons a script presses: for the interface's proof.
    var wayToEndButton: WinUI.FrameworkElement? { unseen == nil ? nil : wayToEnd }
    var runButton: WinUI.FrameworkElement? { elements.drawnRunButton }
    var drawnPictures: Int { elements.drawnPictures }

    /// The images of the messages (#913).
    var pictures: ConversationPictures? {
      get { elements.pictures }
      set { elements.pictures = newValue }
    }

    /// Beside the last passage a bookmark can be set on, in the window: for the proof too.
    var passagePoint: (x: Double, y: Double)? {
      guard let block = blocks.last(where: { $0.mark != nil }),
        let row = rows().last(where: { $0.id == block.id }),
        let place = elements.places(of: block.id).max(by: { $0.passage < $1.passage }),
        page.actualWidth > 0, page.actualHeight > 0
      else { return nil }
      let x = columnLeft - ConversationElements.markWidth / 2
      let y = row.top + place.top - scrollViewer.verticalOffset + 10
      return NativeDrawerTab.point(of: page, x: x / page.actualWidth, y: y / page.actualHeight)
    }

    /// An image over the reader takes another height than the room kept for it: the first message
    /// that starts in what is shown stays where it is. One lower moves nothing read, and a page at
    /// its end stays there by itself.
    private func keepPlace(of images: [WinUI.FrameworkElement], during change: () -> Void) {
      let offset = currentOffset
      let isOver = images.contains { image in
        guard
          let place = try? image.transformToVisual(scrollViewer)
            .transformPoint(WindowsFoundation.Point(x: 0, y: 0))
        else { return false }
        return Double(place.y) + scrollViewer.verticalOffset < offset
      }
      let first = staysAtEnd || !isOver ? nil : rows().first { $0.top >= offset }
      change()
      guard let first else { return }
      try? scrollViewer.updateLayout()
      guard let now = rows().first(where: { $0.id == first.id }) else { return }
      go(to: offset + now.top - first.top)
    }

    // MARK: - Bookmarks

    private func dressOffer() {
      NativeLook.makeSubtle(offer)
      offer.content = offerGlyph
      offer.padding = WinUI.Thickness(left: 4, top: 3, right: 4, bottom: 3)
      offer.minWidth = 0
      offer.minHeight = 0
      offer.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      offer.horizontalAlignment = .left
      offer.verticalAlignment = .top
      offer.visibility = .collapsed
      // The pointer's alone: the keyboard has the menu's command, and each message its own menu.
      offer.isTabStop = false
      WinUI.AutomationProperties.setAccessibilityView(offer, .raw)
      WinUI.ToolTipService.setToolTip(offer, MomentLook.addBookmark)
      offer.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, let offered = self.offered else { return }
          self.moveOffer(to: nil)
          self.perform(.toggleBookmark(offered.blockID, passage: offered.passage))
        }
      }
      page.pointerMoved.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args, let point = try? args.getCurrentPoint(self.page) else { return }
          self.pointed(x: Double(point.position.x), y: Double(point.position.y))
        }
      }
      page.pointerExited.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.elements.pointed = nil
          self?.moveOffer(to: nil)
        }
      }
    }

    /// Where the messages start.
    private var columnLeft: Double {
      (scrollViewer.actualWidth - stack.actualWidth) / 2
    }

    private func pointed(x: Double, y: Double) {
      elements.pointed = nil
      guard x < columnLeft + stack.actualWidth, x > columnLeft - 40 else {
        return moveOffer(to: nil)
      }
      let position = y + scrollViewer.verticalOffset
      // Read from the page at each move, never kept: a few dozen blocks.
      let row = rows().last { $0.top <= position }
      guard let row, position <= row.top + row.height,
        let block = blocks.first(where: { $0.id == row.id }), block.mark != nil
      else { return moveOffer(to: nil) }
      let passage = elements.passage(at: position - row.top, of: row.id)
      elements.pointed = (row.id, passage)
      guard block.bookmark(beside: passage) == nil else { return moveOffer(to: nil) }
      moveOffer(to: row, passage: passage)
    }

    private func moveOffer(
      to row: (id: String, top: Double, height: Double)?, passage: Int = 0
    ) {
      guard row?.id != offered?.blockID || (row != nil && passage != offered?.passage) else {
        return
      }
      offered = row.map { ($0.id, passage) }
      guard let row else {
        offer.visibility = .collapsed
        return
      }
      offer.margin = WinUI.Thickness(
        left: max(columnLeft - ConversationElements.markWidth, 0),
        top: max(
          row.top
            + (elements.places(of: row.id).first { $0.passage == passage }?.top
              ?? elements.messageTop(of: row.id)) - scrollViewer.verticalOffset, 0),
        right: 0, bottom: 0)
      offer.visibility = .visible
    }
  }

  extension WinUIConversationView: ConversationOverviewPage {
    func rows() -> [(id: String, top: Double, height: Double)] {
      guard let children = stack.children, Int(children.count) == blocks.count else { return [] }
      let top = stack.margin.top
      return blocks.enumerated().compactMap { index, block in
        guard let element = children.getAt(UInt32(index)) as? WinUI.FrameworkElement,
          element.actualHeight > 0
        else { return nil }
        return (block.id, top + Double(element.actualOffset.y), element.actualHeight)
      }
    }

    var visible: (top: Double, height: Double) {
      (scrollViewer.verticalOffset, scrollViewer.viewportHeight)
    }

    func scroll(to blockID: String, offset: Double) {
      scroll(to: .block(blockID, offset: offset))
    }

    func scroll(to blockID: String, passage: Int) { scroll(to: .passage(blockID, passage)) }

    func place(ofPassage passage: Int, in blockID: String) -> (top: Double, height: Double)? {
      elements.places(of: blockID).first { $0.passage == passage }.map { ($0.top, $0.height) }
    }

    func selectedPassage() -> (blockID: String, passage: Int)? { elements.selectedPassage() }

    private func scroll(to destination: Destination) {
      guard let wanted = place(of: destination) else { return }
      // The page was sized by estimated heights: too short under this line, it takes some more.
      for _ in 0..<3
      where wanted > scrollViewer.scrollableHeight
        && blocks.last?.id == ConversationTextBlock.laterID
      {
        reachedEnd()
      }
      send(to: destination)
    }

    func scroll(by distance: Double) {
      sent = nil
      go(to: currentOffset + distance)
    }

    func scrollToEnd() { send(to: .end) }

    var distanceToEnd: Double { max(scrollViewer.scrollableHeight - currentOffset, 0) }
    var isSentToEnd: Bool { destination == .end }

    private func go(to offset: Double) {
      let offset = min(max(offset, 0), scrollViewer.scrollableHeight)
      // Nothing says it has moved when it is there already.
      pending = nil
      guard abs(offset - scrollViewer.verticalOffset) > 0.5 else { return }
      if (try? scrollViewer.changeView(nil, offset, nil, true)) == true { pending = offset }
    }

    func selectedBlockID() -> String? {
      elements.selectedBlockID.flatMap { id in
        blocks.first { $0.id == id }?.mark == nil ? nil : id
      }
    }

    func light(_ blockID: String?) {
      guard blockID != litBlock else { return }
      (element(ofBlock: litBlock) as? WinUI.Panel)?.background = nil
      litBlock = blockID
      paintLight()
    }

    /// Also once its block is written again.
    private func paintLight() {
      (element(ofBlock: litBlock) as? WinUI.Panel)?.background = elements.brush(
        elements.theme.accent.faded(0.16))
    }
  }
#endif
