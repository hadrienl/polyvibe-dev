import AppKit
import Observation
import SwiftUI
import VibeApplication
import VibePresentation

/// What a segment of a message holds, which decides how it is copied.
enum SegmentKind {
  case prose
  case code
  case table
}

/// A segment of a message — a run of prose, a code block's text, a table, what the user sent —,
/// selectable, and part of its message's selection.
struct SegmentView: NSViewRepresentable {
  enum Content: Equatable {
    case prose([MarkdownBlock], secondary: Bool)
    case code(String, language: String?)
    case table(header: [[InlineRun]], rows: [[[InlineRun]]])
    case plain(String, color: ThemeColor)

    var kind: SegmentKind {
      switch self {
      case .prose, .plain: .prose
      case .code: .code
      case .table: .table
      }
    }
  }

  let content: Content
  /// The whole message, for Copy Message and the Edit menu's Copy as Markdown.
  var markdown: String?
  /// As wide as its text when that is narrower than what it is offered: a bubble hugs its words.
  var hugsText = false
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance
  @Environment(\.openURL) private var openURL
  @Environment(\.conversationSelection) private var selection
  @Environment(\.selectionBlock) private var block
  @Environment(\.conversationLinks) private var links
  @Environment(\.replyToPassage) private var replyToPassage
  @Environment(\.litPassage) private var litPassage
  @Environment(\.conversationIsLive) private var isLive
  @Environment(\.paragraphBookmarkLayout) private var bookmarkLayout

  struct Input: Equatable {
    var content: Content
    var theme: ConversationTheme
    var size: Double
    var spacing: Double
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var input: Input?
    var openURL: OpenURLAction?
    var links: ConversationLinks?

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else {
        return false
      }
      // Only what the parser let through is a link. The session's rule when there is one (#186),
      // else `openURL`, which is what SwiftUI's links used.
      guard
        MarkdownDocument.safeLink(url.absoluteString) != nil
          || MarkdownDocument.localLink(url.absoluteString) != nil
      else { return true }
      if let links {
        links.click(url)
      } else if MarkdownDocument.safeLink(url.absoluteString) != nil {
        openURL?(url)
      }
      return true
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> SegmentTextView {
    let view = SegmentTextView()
    view.kind = content.kind
    view.delegate = context.coordinator
    return view
  }

  func updateNSView(_ view: SegmentTextView, context: Context) {
    context.coordinator.openURL = openURL
    context.coordinator.links = links
    view.bookmarkLayout = bookmarkLayout
    bookmarkLayout?.register(view)
    view.isLive = isLive
    view.links = links
    view.markdown = markdown
    view.selectionBlock = block ?? ""
    if view.selection !== selection { view.selection = selection }
    view.replyAction = replyToPassage?.action
    view.asideAction = replyToPassage?.aside
    if case .prose = content {
      view.offersParagraphReply = true
    } else {
      view.offersParagraphReply = false
    }
    view.replyTint = theme.accent.nsColor
    view.replyFill = theme.raised.nsColor
    view.replyBorder = theme.border.nsColor
    // Looked for once the text is shown: a message brought into view is laid out just now.
    defer { view.light(litPassage, color: theme.warning.nsColor) }
    let size = appearance.textSize.pointSize
    let input = Input(
      content: content, theme: theme, size: size,
      spacing: theme.layout.at(appearance.density).paragraphSpacing)
    // Rebuilt only when what it shows changed: rebuilding would drop the reader's selection.
    guard context.coordinator.input != input else { return }
    context.coordinator.input = input
    view.kind = content.kind
    view.quoteBarColor = theme.border.nsColor
    view.linkTextAttributes = [
      .foregroundColor: theme.accent.nsColor,
      .underlineStyle: NSUnderlineStyle.single.rawValue,
      .cursor: NSCursor.pointingHand,
    ]
    view.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
    view.show(Self.text(of: content, theme: theme, size: size, spacing: input.spacing))
  }

  /// What a segment shows: also what a copy takes of a message no longer on screen (#381).
  static func text(of content: Content, theme: ConversationTheme, size: Double, spacing: Double)
    -> NSAttributedString
  {
    switch content {
    case .prose(let blocks, let secondary):
      MarkdownProse.attributedString(
        blocks, theme: theme, size: size, spacing: spacing, secondary: secondary)
    case .code(let code, let language):
      MarkdownProse.code(code, language: language, theme: theme, size: size * 0.88)
    case .table(let header, let rows):
      MarkdownProse.table(header: header, rows: rows, theme: theme, size: size * 0.92)
    case .plain(let text, let color):
      MarkdownProse.plain(text, theme: theme, size: size, color: color)
    }
  }

  static func dismantleNSView(_ view: SegmentTextView, coordinator: Coordinator) {
    view.selection = nil
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView view: SegmentTextView, context: Context)
    -> CGSize?
  {
    defer { view.bookmarkLayout?.refresh() }
    guard let proposed = proposal.width.flatMap({ $0.isFinite ? $0 : nil }) else {
      // Scrolled sideways: as wide as its longest line.
      let natural = view.naturalWidth
      return CGSize(width: natural, height: view.height(forWidth: max(natural, 1)))
    }
    let width = hugsText ? min(view.naturalWidth, proposed) : proposed
    return CGSize(width: width, height: view.height(forWidth: max(width, 1)))
  }
}

/// A text view that reads and selects, never edits, sized by SwiftUI rather than by a scroll view.
///
/// The conversation's selection (`ConversationSelection`) follows a click and a drag across the
/// segments; a double or triple click, the keyboard and the menus stay the text view's own.
final class SegmentTextView: NSTextView {
  nonisolated static let quoteBarWidth: CGFloat = 3

  weak var bookmarkLayout: ParagraphBookmarkLayout?
  var kind = SegmentKind.prose
  /// The message's Markdown, for Copy Message and Copy as Markdown.
  var markdown: String? {
    didSet { if FocusedMarkdown.shared.holder == ObjectIdentifier(self) { claimFocus() } }
  }
  var quoteBarColor = NSColor.separatorColor
  /// The session's rule for the menu of a link (#186).
  var links: ConversationLinks?
  /// Where Copy writes; a test gives its own, and leaves the user's clipboard alone.
  var pasteboard = NSPasteboard.general

  /// The block of the conversation it draws part of, for the selection; empty outside one.
  var selectionBlock = ""

  /// Replies to a passage of its message (#565): `nil` where it cannot be replied to.
  var replyAction: ((String) -> Void)? {
    didSet { if replyAction == nil { hideReplyButton() } }
  }
  /// Asks about a passage of its message in the aside (#677): `nil` where there is none.
  var asideAction: ((String) -> Void)? {
    didSet { if asideAction == nil { asideButton?.isHidden = true } }
  }
  /// « Aside », right after « Reply ».
  var asideButton: ReplyAccessoryButton?
  /// Whether « Reply » shows at the end of the paragraph under the pointer: in the agent's prose,
  /// not in a code block, a table or a bubble that hugs its words.
  var offersParagraphReply = false
  /// The button over the text, at the end of a paragraph or of the selection.
  var replyButton: ReplyAccessoryButton?
  /// The paragraph it follows, or `nil` when it follows the selection, or is hidden.
  var repliedParagraph: NSRange?
  /// Where the selection's button stands, while it shows: the paragraphs' then wait.
  var selectionReplyOffset: Int?
  var replyTrackingArea: NSTrackingArea?
  var replyTint = NSColor.controlAccentColor
  var replyFill = NSColor.windowBackgroundColor
  var replyBorder = NSColor.separatorColor
  /// The passage of a reply its message lights, looked for here.
  var pendingPassageLight: PassageLight?
  var litRequest: LitPassage?
  /// Where it is lit here: `nil` where it is not.
  var litRange: NSRange?
  var litColor = NSColor.systemYellow

  weak var selection: ConversationSelection? {
    didSet {
      guard oldValue !== selection else { return }
      oldValue?.unregister(self)
      selection?.register(self)
    }
  }

  /// Whether its conversation is the one on screen. The conversations kept behind it are only
  /// at zero opacity: AppKit still sees their text, which put its I-beam over the buttons and
  /// the links of the one shown. Hidden, it has no say on the pointer.
  var isLive = true {
    didSet {
      guard oldValue != isLive else { return }
      // The paragraph's « Reply » goes; the selection's comes back with its conversation, as the
      // selection does.
      if !isLive {
        replyButton?.isHidden = true
        asideButton?.isHidden = true
        repliedParagraph = nil
      } else if selectionReplyOffset != nil {
        replyButton?.isHidden = false
        asideButton?.isHidden = asideAction == nil
      }
      window?.invalidateCursorRects(for: self)
      updateTrackingAreas()
    }
  }

  var textLength: Int { textStorage?.length ?? 0 }

  convenience init() {
    // TextKit 1: the quotes' bars are drawn from its layout manager, tables are its text blocks.
    let storage = NSTextStorage()
    let layout = SegmentLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(
      size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    layout.addTextContainer(container)
    self.init(frame: .zero, textContainer: container)
    isEditable = false
    isSelectable = true
    isRichText = true
    drawsBackground = false
    textContainerInset = .zero
    isVerticallyResizable = false
    isHorizontallyResizable = false
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    setAccessibilityRole(.staticText)
  }

  /// The sizes measured for the text shown, by width: SwiftUI asks for the same ones again.
  private var measured: [CGFloat: CGSize] = [:]

  func show(_ text: NSAttributedString) {
    showing = true
    defer { showing = false }
    hideReplyButton()
    textStorage?.setAttributedString(text)
    // Lit again on the new text, which the old's light does not fit.
    if let litRequest { applyLight(litRequest) }
    measured.removeAll()
    selection?.setNeedsRefresh()
  }

  /// While new text replaces the old — a streamed token, another theme —, which moves the
  /// selection without the reader asking.
  private var showing = false

  func height(forWidth width: CGFloat) -> CGFloat {
    size(forWidth: width).height
  }

  /// The width the text takes when nothing wraps it: a line of a code block may be very long.
  var naturalWidth: CGFloat {
    size(forWidth: 1_000_000).width
  }

  /// Measured apart from the view's own layout, which a text view resizes as it pleases.
  private func size(forWidth width: CGFloat) -> CGSize {
    if let size = measured[width] { return size }
    let storage = NSTextStorage(attributedString: attributedString())
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(
      size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    let size = CGSize(width: ceil(used.width), height: ceil(used.height))
    measured[width] = size
    return size
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if newSize.width > 0, let container = textContainer, container.size.width != newSize.width {
      container.size = CGSize(width: newSize.width, height: CGFloat.greatestFiniteMagnitude)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let storage = textStorage, let layout = layoutManager, let container = textContainer
    else { return }
    quoteBarColor.setFill()
    storage.enumerateAttribute(
      .quoteBars, in: NSRange(location: 0, length: storage.length)
    ) { value, range, _ in
      guard let bars = value as? [CGFloat] else { return }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      var extent = CGRect.null
      layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
        extent = extent.union(used)
      }
      let top = extent.minY
      let bottom = min(extent.maxY, layout.usedRect(for: container).maxY)
      guard !extent.isNull, bottom > top else { return }
      for x in bars {
        let bar = CGRect(
          x: x + textContainerOrigin.x, y: top + textContainerOrigin.y,
          width: Self.quoteBarWidth, height: bottom - top)
        if bar.intersects(dirtyRect) {
          NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
      }
    }
  }

  // MARK: Selecting

  override func mouseDown(with event: NSEvent) {
    guard let selection, !event.modifierFlags.contains(.control) else {
      return super.mouseDown(with: event)
    }
    if event.clickCount > 1 {
      // A word, a paragraph: the text view's own, in this segment only.
      super.mouseDown(with: event)
      selection.selectedWithin(self)
      selection.offerReply()
      return
    }
    selection.track(event, in: self)
    selection.offerReply()
  }

  /// The link under a point of the window, if the point is on its text, for a click to open it.
  func clickedLink(at point: NSPoint) -> (link: Any, index: Int)? {
    guard let layout = layoutManager, let container = textContainer, let storage = textStorage
    else { return nil }
    var local = convert(point, from: nil)
    local.x -= textContainerOrigin.x
    local.y -= textContainerOrigin.y
    let glyph = layout.glyphIndex(for: local, in: container)
    guard glyph < layout.numberOfGlyphs,
      layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        .contains(local)
    else { return nil }
    let index = layout.characterIndexForGlyph(at: glyph)
    guard index < storage.length,
      let link = storage.attribute(.link, at: index, effectiveRange: nil)
    else { return nil }
    return (link, index)
  }

  override func setSelectedRanges(
    _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
  ) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    // The selection gone, so is its « Reply » (#565).
    if selectionReplyOffset != nil, selectedRange().length == 0 { hideReplyButton() }
    // Moved by the keyboard — an arrow, ⇧-arrow —, the selection is this segment's alone now.
    if let selection, !selection.applying, !showing, !stillSelecting,
      window?.firstResponder === self
    {
      selection.selectedWithin(self)
    }
  }

  override func selectAll(_ sender: Any?) {
    guard let selection else { return super.selectAll(sender) }
    selection.selectAll(in: self)
    window?.makeFirstResponder(self)
  }

  override func copy(_ sender: Any?) {
    guard let selection else { return super.copy(sender) }
    selection.copy(to: pasteboard)
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    // Copy is the message's: its focused segment may hold none of the selection.
    if item.action == #selector(copy(_:)), let selection { return selection.hasSelection }
    return super.validateUserInterfaceItem(item)
  }

  // MARK: Focus

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      claimFocus()
      selection?.redisplay()
    }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned {
      FocusedMarkdown.shared.release(ObjectIdentifier(self))
      selection?.redisplay()
    }
    return resigned
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    NotificationCenter.default.removeObserver(
      self, name: NSWindow.didBecomeKeyNotification, object: nil)
    NotificationCenter.default.removeObserver(
      self, name: NSWindow.didResignKeyNotification, object: nil)
    guard let newWindow else {
      // Scrolled away with the keyboard: another segment on screen takes it, for Copy (#381).
      if window?.firstResponder === self { selection?.keyboardLeft() }
      return
    }
    // The segments without the keyboard turn grey, or back, with the window.
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(keyWindowChanged), name: name, object: newWindow)
    }
  }

  @objc private func keyWindowChanged() {
    if selectedRange().length > 0 { needsDisplay = true }
  }

  override func resetCursorRects() {
    guard isLive else { return }
    super.resetCursorRects()
    // « Reply » and « Aside » lie on the text: their pointing hand, not the I-beam under it.
    for button in [replyButton, asideButton].compactMap(\.self) where !button.isHidden {
      addCursorRect(button.frame, cursor: .pointingHand)
    }
  }

  override func cursorUpdate(with event: NSEvent) {
    guard isLive else { return }
    if replyButtonContains(event) { return NSCursor.pointingHand.set() }
    super.cursorUpdate(with: event)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.light(self.pendingPassageLight, color: self.litColor)
      }
    }
    if window == nil {
      FocusedMarkdown.shared.release(ObjectIdentifier(self))
    } else {
      // Back on screen: its part of the selection again (#381).
      selection?.setNeedsRefresh()
    }
  }

  private func claimFocus() {
    FocusedMarkdown.shared.hold(markdown, by: ObjectIdentifier(self))
  }

  // MARK: Menu

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu: NSMenu
    let link = link(at: convert(event.locationInWindow, from: nil))
    if let url = link {
      // Do not build NSTextView's link menu just to discard it: its Open With submenu
      // synchronously enumerates applications and loads their icons on the main thread.
      menu = NSMenu()
      for item in LinkMenuItems.items(for: url, links: links) { menu.addItem(item) }
      if selection?.hasSelection ?? (selectedRange().length > 0) {
        menu.addItem(.separator())
        let copy = NSMenuItem(
          title: String(localized: "Copy", bundle: .module),
          action: #selector(copy(_:)), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)
      }
    } else {
      menu = super.menu(for: event) ?? NSMenu()
    }
    guard let markdown else { return menu }
    let item = NSMenuItem(
      title: String(localized: "Copy Message", bundle: .module),
      action: #selector(copyMessage(_:)), keyEquivalent: "")
    item.target = self
    item.representedObject = markdown
    let copyIndex = menu.items.firstIndex { $0.action == #selector(copy(_:)) }
    if link != nil, copyIndex == nil, !menu.items.isEmpty { menu.addItem(.separator()) }
    menu.insertItem(item, at: copyIndex.map { $0 + 1 } ?? (link == nil ? 0 : menu.items.count))
    return menu
  }

  /// The link under a point of the view, if the parser let it through.
  func link(at point: NSPoint) -> URL? {
    guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else {
      return nil
    }
    let inContainer = NSPoint(
      x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
    let rect = layoutManager.boundingRect(
      forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
    guard rect.contains(inContainer) else { return nil }
    let index = layoutManager.characterIndexForGlyph(at: glyph)
    guard index < textStorage.length else { return nil }
    let value = textStorage.attribute(.link, at: index, effectiveRange: nil)
    let url = value as? URL ?? (value as? String).flatMap(URL.init(string:))
    return url.flatMap {
      MarkdownDocument.safeLink($0.absoluteString) ?? MarkdownDocument.localLink($0.absoluteString)
    }
  }

  @objc private func copyMessage(_ sender: NSMenuItem) {
    guard let markdown = sender.representedObject as? String else { return }
    pasteboard.clearContents()
    pasteboard.setString(markdown, forType: .string)
  }
}

/// Draws the selection of the segments without the keyboard in the active colour while their
/// message's selection is the active one: to the reader, a message is one text.
final class SegmentLayoutManager: NSLayoutManager {
  private static let inactive: [NSColor] = [
    .unemphasizedSelectedTextBackgroundColor, .unemphasizedSelectedContentBackgroundColor,
  ]

  override func fillBackgroundRectArray(
    _ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange,
    color: NSColor
  ) {
    var color = color
    let view = firstTextView as? SegmentTextView
    if Self.inactive.contains(color),
      MainActor.assumeIsolated({ view?.selection?.isActive == true })
    {
      // `color` only says what is set: the fill colour is the context's.
      color = .selectedTextBackgroundColor
      color.setFill()
    }
    super.fillBackgroundRectArray(
      rectArray, count: rectCount, forCharacterRange: charRange, color: color)
  }
}

/// The message whose text holds the keyboard — clicked into, or selected — for the Edit menu's
/// Copy as Markdown: a menu command reaches no view, so the view says what it would copy.
@MainActor
@Observable
public final class FocusedMarkdown {
  public static let shared = FocusedMarkdown()

  /// The Markdown of the message in focus, `nil` when no message text has the keyboard.
  public private(set) var markdown: String?
  @ObservationIgnored fileprivate var holder: ObjectIdentifier?

  public func copy() {
    guard let markdown else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(markdown, forType: .string)
  }

  func hold(_ markdown: String?, by view: ObjectIdentifier) {
    holder = view
    if self.markdown != markdown { self.markdown = markdown }
  }

  func release(_ view: ObjectIdentifier) {
    guard holder == view else { return }
    holder = nil
    markdown = nil
  }
}
