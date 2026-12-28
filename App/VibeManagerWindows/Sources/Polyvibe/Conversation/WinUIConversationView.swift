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

    private let stack: WinUI.StackPanel
    private let elements: ConversationElements
    private var blocks: [ConversationTextBlock] = []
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
      elements.perform = { [weak self] in self?.perform($0) }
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
      scrollViewer.viewChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.viewChanged() }
      }
    }

    // MARK: - Changes

    func apply(_ change: ConversationTextChange) {
      let wasAtEnd = isAtEnd
      let offset = scrollViewer.verticalOffset
      let extent = scrollViewer.extentHeight
      let clicked = elements.takeClicked()
      let held = clicked == nil ? keyboardTitle(in: change.range) : nil
      replace(change.range, with: change.blocks)
      try? scrollViewer.updateLayout()
      // Another conversation opens on its end, wherever the reader was in the one before. A title
      // unfolded stays under the pointer.
      if change.kind == .replaced || (wasAtEnd && change.kind != .start && clicked == nil) {
        _ = try? scrollViewer.changeView(nil, Double(Int32.max), nil, true)
      } else if change.kind == .start {
        // What was added above the reader moves what they read down by as much.
        _ = try? scrollViewer.changeView(
          nil, max(offset + scrollViewer.extentHeight - extent, 0), nil, true)
      }
      if let clicked, let button = elements.title(of: clicked.target) {
        _ = try? button.focus(clicked.focus == .unfocused ? .programmatic : clicked.focus)
      } else if let held, let button = elements.title(of: held) {
        _ = try? button.focus(.keyboard)
      }
      if change.kind == .start {
        NativeHooks.afterIdle { [weak self] in self?.isLoadingEarlier = false }
      }
    }

    /// The session's theme, light or dark as the system is: its page, its picture under a veil of
    /// the page's colour, and the blocks drawn again in its colours and families.
    func applyTheme(_ theme: ConversationTheme) {
      guard theme != elements.theme else { return }
      elements.theme = theme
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
      let end = scrollViewer.scrollableHeight - heightLost - 8
      let (wasAtEnd, width) = (scrollViewer.verticalOffset >= end, stack.width)
      fitColumn()
      guard wasAtEnd, stack.width != width || heightLost > 0 else { return }
      NativeHooks.afterIdle { [weak self] in
        guard let self else { return }
        try? self.scrollViewer.updateLayout()
        _ = try? self.scrollViewer.changeView(nil, Double(Int32.max), nil, true)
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
      let (wasAtEnd, offset) = (isAtEnd, scrollViewer.verticalOffset)
      replace(0..<shown.count, with: shown)
      try? scrollViewer.updateLayout()
      _ = try? scrollViewer.changeView(nil, wasAtEnd ? Double(Int32.max) : offset, nil, true)
      if let held { _ = try? elements.title(of: held)?.focus(.keyboard) }
    }

    private func replace(_ range: Range<Int>, with replacement: [ConversationTextBlock]) {
      guard let children = stack.children else { return }
      elements.forget(blocks[range])
      for _ in range { children.removeAt(UInt32(range.lowerBound)) }
      for (index, block) in replacement.enumerated() {
        children.insertAt(UInt32(range.lowerBound + index), elements.element(of: block))
      }
      blocks.replaceSubrange(range, with: replacement)
    }

    // MARK: - Scrolling

    private var isAtEnd: Bool {
      scrollViewer.verticalOffset >= scrollViewer.scrollableHeight - 8
    }

    private func viewChanged() {
      guard !isLoadingEarlier, scrollViewer.verticalOffset <= 1,
        scrollViewer.scrollableHeight > 0, blocks.first?.id == "earlier"
      else { return }
      isLoadingEarlier = true
      reachedTop()
    }
  }
#endif
