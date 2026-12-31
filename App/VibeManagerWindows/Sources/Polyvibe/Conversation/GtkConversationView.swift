#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation

  /// The conversation on Linux (#495): one `GtkTextView`, read-only, in a scrolled window. One
  /// view for the whole page, so that a selection runs across messages and copies as GTK copies
  /// any text; its paragraphs styled by tags: weight, slant, monospaced family, colour, the indent
  /// of lists, tools and sub-agents. The bubbles, the cards of tools and the grounds of code are
  /// drawn behind them (#881), as wide as the column the text is read in.
  ///
  /// Only what changed is written again (`ConversationTextChange`): the reader at the end stays
  /// there as a message grows, one who scrolled up keeps the line they read when earlier messages
  /// come in above it.
  @MainActor
  final class GtkConversationView: ConversationTextView {
    /// The page and, over its right side, the overview (#903).
    let root: Gtk.Widget
    let scrolled: Gtk.ScrolledWindow
    /// Called with the action of the text clicked: a fold, a link, the earlier messages.
    var perform: (ConversationTextAction) -> Void = { _ in }
    /// Called when the reader reaches the top of the page.
    var reachedTop: () -> Void = {}
    /// Called when the reader reaches the end of a page that stops before the conversation's.
    var reachedEnd: () -> Void = {}
    /// The overview, once the shell gives it (#903).
    private(set) var band: GtkOverviewBand?
    private weak var driver: ConversationOverviewDriver?
    /// What the messages give up on their right for it.
    private var reserved = 0
    /// The block a moment brought up, and the one under the pointer.
    private var litBlock: String?
    private var pointed: Passage?

    /// A passage of a message, which a bookmark is set on (#913).
    private struct Passage: Equatable {
      var block: String
      var index: Int
    }
    /// Where the page is sent: a point of a block, or its end.
    private enum Destination: Equatable {
      case block(String, offset: Double)
      case passage(String, Int)
      case end
    }
    /// Where the page was just sent, and until when it is brought there again: GTK lays the lines
    /// out after, and the page's height follows at the next frame only. Asked before, the place is
    /// short of the one wanted.
    private var sent: (to: Destination, until: ContinuousClock.Instant)?
    private static let settlingTime = Duration.milliseconds(500)
    /// Until when a page scrolled to its end may still be on its way there, without being held.
    private var nearsEnd: ContinuousClock.Instant?
    private var tellsRows = false

    private let text: Gtk.TextView
    private let view: UnsafeMutablePointer<GtkTextView>
    private let buffer: UnsafeMutablePointer<GtkTextBuffer>
    private let table: OpaquePointer
    private let adjustment: UnsafeMutablePointer<GtkAdjustment>
    private let endMark: UnsafeMutablePointer<GtkTextMark>
    /// The blocks shown, and their length in characters — Unicode scalars, as GTK counts them.
    private(set) var blocks: [ConversationTextBlock] = []
    private var lengths: [Int] = []
    private var tags: [String: UnsafeMutablePointer<GtkTextTag>] = [:]
    private var paragraphTags: [ParagraphLayout: UnsafeMutablePointer<GtkTextTag>] = [:]
    private var paragraphTagsMade = 0
    /// The buttons that copy a block of code: where each block starts, how far its right edge is from
    /// the view's, and what it says.
    private var copies: [CodeButton] = []
    /// The images of the messages (#913); none in the settings' preview.
    var pictures: ConversationPictures? {
      didSet { pictures?.changed = { [weak self] in self?.pictureChanged($0) } }
    }
    /// Those drawn, by their key, and where: the line each is over.
    private var textures: [String: UnsafeMutableRawPointer] = [:]
    private var picturesShown: [(place: PolyvibeTextPicture, attachment: MessageAttachment)] = []
    /// The words of the cells drawn apart, in the order they were given to C.
    private var cells: [[ConversationSpan]] = []

    /// A button beside a block of code: the one at its edge copies it, the one before it runs it.
    private struct CodeButton {
      var start: Int
      var right: Double
      var code: String
      /// The command it runs, and whether the agent would take it now (#548).
      var command: String?
      var canRun = false
    }
    /// Back to the end of the conversation (#913), over its bottom while the reader is above.
    private var wayToEnd: Gtk.Widget?
    /// The messages it says came meanwhile; `nil` while it is hidden.
    private(set) var unseen: Int?
    /// The code just copied, whose button says so for a moment: its place can change meanwhile.
    private var copied: String?
    private var shownTooltip: String?
    /// The button of a block of code the pointer was pressed on, until it is released.
    private var pressedButton: (button: CodeButton, runs: Bool)?
    /// The layout of the paragraphs of each block, and what is behind them.
    private var layouts: [BlockLayout] = []
    /// The width the margins were computed for.
    private var width = 0
    private var pageHeight = 0.0
    private var theme: ConversationTheme = .desktop(isDark: false)
    private let monospace: String
    private var isLoadingEarlier = false

    init() {
      text = Gtk.TextView()
      view = UnsafeMutableRawPointer(text.widgetPointer).assumingMemoryBound(to: GtkTextView.self)
      buffer = gtk_text_view_get_buffer(view)
      table = gtk_text_buffer_get_tag_table(buffer)
      gtk_text_view_set_editable(view, 0)
      // The caret shows where the arrows are: Enter opens the link or the fold under it.
      gtk_text_view_set_cursor_visible(view, 1)
      gtk_text_view_set_accepts_tab(view, 0)
      NativeAccessibility.setLabel(ComposerWords.conversation, of: text)
      gtk_text_view_set_wrap_mode(view, GTK_WRAP_WORD_CHAR)
      gtk_text_view_set_top_margin(view, 16)
      gtk_text_view_set_bottom_margin(view, 16)
      gtk_text_view_set_pixels_inside_wrap(view, 3)
      var end = GtkTextIter()
      gtk_text_buffer_get_end_iter(buffer, &end)
      // Right gravity: text written at the end goes before it, the mark stays last.
      endMark = gtk_text_buffer_create_mark(buffer, "conversation-end", &end, 0)

      scrolled = Gtk.ScrolledWindow()
      scrolled.setScrollBarPresence(hasVerticalScrollBar: true, hasHorizontalScrollBar: false)
      scrolled.setChild(text)
      gtk_widget_set_hexpand(scrolled.widgetPointer, 1)
      gtk_widget_set_vexpand(scrolled.widgetPointer, 1)
      root = Gtk.Widget(gtk_overlay_new())
      gtk_overlay_set_child(OpaquePointer(root.widgetPointer), scrolled.widgetPointer)
      adjustment = gtk_scrolled_window_get_vadjustment(scrolled.opaquePointer)

      // The desktop's monospaced font (Adwaita Mono on GNOME), fontconfig's otherwise.
      if let family = polyvibe_monospace_family() {
        monospace = String(cString: family)
        g_free(family)
      } else {
        monospace = "Monospace"
      }
      connectSignals()
    }

    /// The step of an indent, and the room between a ground and its text, in pixels.
    private static let indentStep = 18
    private static let inset = 12
    /// Beside a block of code, for the button that copies it.
    private static let copyRoom = 26
    /// Between two cells of a table, half on each side of where a line would be.
    private static let cellSpacing = 32

    /// What a screen reader calls it, when it is not the session's.
    func setName(_ name: String) { NativeAccessibility.setLabel(name, of: text) }

    // MARK: - Changes

    func apply(_ change: ConversationTextChange) {
      if change.kind == .middle || change.kind == .end, change.keepsText(of: blocks) {
        // Drawn beside the text: written again, it would lose the reader's place.
        blocks.replaceSubrange(change.range, with: change.blocks)
        showBands()
        // Where a new bookmark is.
        tellRows()
        return
      }
      // Not the end of a page that stops before the conversation's: nobody follows that one.
      // Nor while the overview's place is still being reached, by the first heights GTK gives.
      // The whole page: what stood for a conversation being read, or an earlier part of it.
      let opens = change.range == 0..<blocks.count
      let wasAtEnd =
        staysAtEnd && change.kind != .later && change.kind != .jumped
      if change.kind == .jumped || change.kind == .later {
        // The page is somewhere else until it is told where to go: neither end is a request.
        isLoadingEarlier = true
      }
      // The line at the top, kept there when blocks above it or around it are written again. Not
      // for a change at the end: GTK keeps the text above as it is, and the reader with it.
      let anchor =
        change.kind == .start || (change.kind == .middle && !wasAtEnd) ? topAnchor() : nil
      // Another conversation has a caret of its own, at its end.
      let caret =
        change.kind == .replaced || change.kind == .jumped ? nil : caretAnchors()
      replace(change.range, with: change.blocks)
      showBands()
      if let caret {
        select(
          caret.insert?.moved(by: change, lengths: lengths),
          caret.bound?.moved(by: change, lengths: lengths))
      }
      if change.kind == .replaced || (wasAtEnd && opens) {
        send(to: .end)
      } else if wasAtEnd, change.kind != .start {
        if change.blocks.contains(where: { !$0.pictures.isEmpty }) {
          // Held there: an image read before the page has scrolled lays its message out again.
          send(to: .end)
        } else {
          // Not held there: the reader may go up between two changes of an answer.
          showEndMark()
        }
      } else if let anchor {
        scroll(to: anchor.moved(by: change, lengths: lengths))
      }
      // What is written after the place the page was sent to leaves it there.
      switch change.kind {
      case .jumped, .later, .end, .replaced: break
      case .middle where destination == .end: break
      default: sent = nil
      }
      tellRows()
      if change.kind == .start || change.kind == .later || change.kind == .jumped {
        // Let the view settle on the anchor before a new top is taken as a new request.
        NativeHooks.afterIdle { [weak self] in self?.isLoadingEarlier = false }
      }
    }

    /// The session's theme, light or dark as the system is: the page written again in its colours
    /// and families, over its picture.
    func applyTheme(_ theme: ConversationTheme) {
      guard theme != self.theme else { return }
      self.theme = theme
      // Taken while the text is still laid out with its tags: without them the lines wrap
      // otherwise, and the line at the top would be another.
      let anchor = blocks.isEmpty || destination != nil || isAtEnd ? nil : topAnchor()
      for tag in tags.values { gtk_text_tag_table_remove(table, tag) }
      for tag in paragraphTags.values { gtk_text_tag_table_remove(table, tag) }
      tags.removeAll()
      paragraphTags.removeAll()
      let image = theme.backdrop.localImage?.absoluteString
      let color = theme.background
      let veil =
        "rgba(\(Int(color.red * 255)),\(Int(color.green * 255)),\(Int(color.blue * 255)),\(theme.backdrop.shownVeil))"
      polyvibe_text_backdrop(UnsafeMutableRawPointer(view), color.hex, image, veil)
      band?.applyTheme(theme)
      dressOverview()

      let shown = blocks
      guard !shown.isEmpty else { return }
      let caret = caretAnchors()
      replace(0..<shown.count, with: shown)
      showBands()
      select(caret.insert, caret.bound)
      // The same blocks, of the same lengths: the line at the top is where it was.
      if let anchor { scroll(to: anchor) }
      tellRows()
    }

    /// `Swift.Range`: the Gtk module's own `Range` (GtkRange, a widget) hides the standard one.
    private func replace(_ range: Swift.Range<Int>, with replacement: [ConversationTextBlock]) {
      let start = lengths[..<range.lowerBound].reduce(0, +)
      let removed = lengths[range].reduce(0, +)
      var from = GtkTextIter()
      var to = GtkTextIter()
      gtk_text_buffer_get_iter_at_offset(buffer, &from, Int32(start))
      gtk_text_buffer_get_iter_at_offset(buffer, &to, Int32(start + removed))
      gtk_text_buffer_delete(buffer, &from, &to)
      var offset = start
      var written: [Int] = []
      var laidOut: [BlockLayout] = []
      for block in replacement {
        let layout = self.layout(of: block)
        laidOut.append(layout)
        let length = insert(block, layout, at: offset)
        written.append(length)
        offset += length
      }
      lengths.replaceSubrange(range, with: written)
      blocks.replaceSubrange(range, with: replacement)
      layouts.replaceSubrange(range, with: laidOut)
      dropUnusedTags()
      forgetPictures()
    }

    /// Each width of a bubble has a tag of its own: a message that grows leaves one at each step.
    private func dropUnusedTags() {
      guard paragraphTags.count > 200 else { return }
      let used = Set(layouts.flatMap(\.paragraphs))
      guard used.count < paragraphTags.count / 2 else { return }
      for (layout, tag) in paragraphTags where !used.contains(layout) {
        gtk_text_tag_table_remove(table, tag)
        paragraphTags[layout] = nil
      }
    }

    /// Writes a block at `offset`, each paragraph ended by a line break; its length.
    ///
    /// All its text before its tags: a tag that ends where the text after the block starts with
    /// the same one becomes one with it, and what is inserted between them then takes it.
    private func insert(_ block: ConversationTextBlock, _ layout: BlockLayout, at offset: Int)
      -> Int
    {
      let text = block.paragraphs.map { paragraph in
        paragraph.spans.map { Self.writable($0.text) }.joined() + "\n"
      }.joined()
      var iter = GtkTextIter()
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(offset))
      gtk_text_buffer_insert(buffer, &iter, text, -1)
      // Those of the block before it and of the text after it, when they were the same.
      var from = GtkTextIter()
      var to = GtkTextIter()
      gtk_text_buffer_get_iter_at_offset(buffer, &from, Int32(offset))
      gtk_text_buffer_get_iter_at_offset(
        buffer, &to, Int32(offset + text.unicodeScalars.count))
      gtk_text_buffer_remove_all_tags(buffer, &from, &to)
      var position = offset
      for (paragraph, place) in zip(block.paragraphs, layout.paragraphs) {
        let paragraphStart = position
        for (index, span) in paragraph.spans.enumerated() {
          let length = Self.writable(span.text).unicodeScalars.count
          guard length > 0 else { continue }
          let sign = Self.sign(index, of: paragraph)
          if sign < length, !place.isVeiled {
            apply(tag(for: span.style), from: position, to: position + length)
          }
          if sign > 0 { apply(hiddenTag, from: position, to: position + sign) }
          position += length
        }
        position += 1
        apply(tag(for: place), from: paragraphStart, to: position)
      }
      return position - offset
    }

    /// The chevron and the check written in a title, which icons are drawn for.
    /// It is a span of its own, or starts the title's.
    private static func sign(_ index: Int, of paragraph: ConversationParagraph) -> Int {
      guard case .title(let title) = paragraph.kind else { return 0 }
      let text = paragraph.spans[index].text
      if index == 0, !title.prefix.isEmpty, text.hasPrefix(title.prefix) {
        return title.prefix.unicodeScalars.count
      }
      let isLast = index == paragraph.spans.count - 1
      return isLast && !title.suffix.isEmpty && text == title.suffix
        ? writable(text).unicodeScalars.count : 0
    }

    /// The text as GTK takes it: a C string, which a NUL would cut short.
    private static func writable(_ text: String) -> String {
      text.contains("\0") ? text.replacingOccurrences(of: "\0", with: "\u{FFFD}") : text
    }

    private func apply(_ tag: UnsafeMutablePointer<GtkTextTag>, from start: Int, to end: Int) {
      var from = GtkTextIter()
      var to = GtkTextIter()
      gtk_text_buffer_get_iter_at_offset(buffer, &from, Int32(start))
      gtk_text_buffer_get_iter_at_offset(buffer, &to, Int32(end))
      gtk_text_buffer_apply_tag(buffer, tag, &from, &to)
    }

    // MARK: - Tags

    /// The spans in another style than their own, as the page is, then once its messages are
    /// written again, as a setting that changes them all does: for the interface's proof.
    func misstyledOnceRewritten() -> Int {
      let before = misstyled
      let messages = blocks.indices.filter { !blocks[$0].isPageLine }
      if let first = messages.first, let last = messages.last {
        let anchor = topAnchor()
        replace(first..<last + 1, with: Array(blocks[first...last]))
        showBands()
        scroll(to: anchor)
        tellRows()
      }
      return before + misstyled
    }

    private var misstyled: Int {
      var count = 0
      var start = 0
      for (blockIndex, (block, length)) in zip(blocks, lengths).enumerated() {
        var position = start
        start += length
        for (place, paragraph) in zip(layouts[blockIndex].paragraphs, block.paragraphs) {
          for (index, span) in paragraph.spans.enumerated() {
            let written = Self.writable(span.text).unicodeScalars.count
            defer { position += written }
            guard written > 0, !place.isVeiled, Self.sign(index, of: paragraph) == 0 else {
              continue
            }
            let own = tag(for: span.style)
            var iter = GtkTextIter()
            for offset in Set([position, position + written - 1]) {
              gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(offset))
              let worn = tags.filter { gtk_text_iter_has_tag(&iter, $0.value) != 0 }
              guard worn.count != 1 || worn.first?.value != own else { continue }
              count += 1
              if count <= 3 {
                let names = worn.keys.sorted().joined(separator: ", ")
                FileHandle.standardError.write(
                  Data("Misstyled in \(block.id), span \(index): \(names)\n".utf8))
              }
            }
          }
          position += 1
        }
      }
      return count
    }

    private func tag(for style: ConversationSpanStyle) -> UnsafeMutablePointer<GtkTextTag> {
      let name =
        "span-\(theme.isDark ? "d" : "l")-\(style.isBold)-\(style.isItalic)-\(style.isMonospaced)"
        + "-\(style.isStrikethrough)-\(style.isUnderlined)-\(style.color)-\(style.scale)"
        + "-\(style.isCode)"
      if let tag = tags[name] { return tag }
      let tag = polyvibe_text_tag_new(
        UnsafeMutableRawPointer(table), name, style.isBold ? 1 : 0, style.isItalic ? 1 : 0,
        style.isStrikethrough ? 1 : 0, style.isUnderlined ? 1 : 0, style.scale,
        style.isMonospaced ? (theme.codeFontFamily ?? monospace) : theme.messageFontFamily,
        theme.color(style.color).hex
      ).assumingMemoryBound(to: GtkTextTag.self)
      if style.isCode, !DesktopDisplay.shared.increasedContrast {
        polyvibe_text_tag_background(UnsafeMutableRawPointer(tag), theme.codeBackground.hex)
      }
      tags[name] = tag
      return tag
    }

    private var hiddenTag: UnsafeMutablePointer<GtkTextTag> {
      if let tag = tags["hidden"] { return tag }
      let tag = polyvibe_hidden_tag_new(UnsafeMutableRawPointer(table), "hidden")
        .assumingMemoryBound(to: GtkTextTag.self)
      tags["hidden"] = tag
      return tag
    }

    private func tag(for layout: ParagraphLayout) -> UnsafeMutablePointer<GtkTextTag> {
      if let tag = paragraphTags[layout] { return tag }
      paragraphTagsMade += 1
      let name = "paragraph-\(paragraphTagsMade)"
      let tag = polyvibe_paragraph_tag_new(
        UnsafeMutableRawPointer(table), name, Int32(layout.above),
        Int32(layout.below + layout.cells)
      ).assumingMemoryBound(to: GtkTextTag.self)
      if !layout.tabs.isEmpty {
        polyvibe_paragraph_tag_tabs(
          UnsafeMutableRawPointer(tag), layout.tabs, Int32(layout.tabs.count))
      }
      if layout.isCentered { polyvibe_paragraph_tag_center(UnsafeMutableRawPointer(tag)) }
      if layout.isTrailing { polyvibe_paragraph_tag_trail(UnsafeMutableRawPointer(tag)) }
      if layout.isFlat { polyvibe_paragraph_tag_flatten(UnsafeMutableRawPointer(tag)) }
      if layout.isVeiled { polyvibe_paragraph_tag_veil(UnsafeMutableRawPointer(tag)) }
      paragraphTags[layout] = tag
      setMargins(of: tag, layout)
      return tag
    }

    // MARK: - Layout

    /// Where a paragraph is written: from the sides of the column, in pixels.
    private struct ParagraphLayout: Hashable {
      var left = 0
      var right = 0
      var above = 0
      var below = 0
      /// How far the lines after the first are from it: a list's, aligned past its marker.
      var hanging = 0
      /// The width of the bubble it is in, which stands on the right.
      var hugged: Int?
      /// Where the cells of a table's row start, after the first.
      var tabs: [Int32] = []
      var isCentered = false
      var isTrailing = false
      /// The empty line that ends a block: the space under it is its own, whatever the font.
      var isFlat = false
      /// A row whose cells are drawn apart, their words wrapped.
      var isVeiled = false
      /// The height of those cells, under the line of the row and inside its frame.
      var cells = 0
    }

    /// A cell of a table too wide for the column: from the left of its row, and from its top.
    private struct CellLayout {
      var paragraph: Int
      var x: Int
      var width: Int
      var spans: [ConversationSpan]
      var markup: String
    }

    /// An icon beside a title, from an edge of the column.
    private struct IconLayout {
      enum Edge { case left(Int), right(Int) }
      var symbol: Symbol
      var paragraph: Int
      var edge: Edge
      var color: ThemeColor
    }

    private struct BandLayout {
      var band: ConversationBand
      var left = 0
      var right = 0
      var top = 0
      var bottom = 0
      var hugged: Int?
      /// Code with a button that copies it.
      var isCopied = false
      /// A table is as wide as its words.
      var width: Int?
      var height = 0
    }

    private struct BlockLayout {
      var paragraphs: [ParagraphLayout]
      var bands: [BandLayout]
      var icons: [IconLayout] = []
      var cells: [CellLayout] = []
      /// Whether it holds a table, whose rows are laid out for the width of the column.
      var hasTable = false
    }

    private func layout(of block: ConversationTextBlock) -> BlockLayout {
      var places = block.paragraphs.map { paragraph in
        var place = ParagraphLayout()
        place.left = Self.indentStep * paragraph.style.indent
        place.above = Int(paragraph.style.spaceAbove.rounded())
        place.below = 2
        if paragraph.kind == .item, let marker = paragraph.spans.first {
          place.hanging = measure(marker)
          place.left += place.hanging
        }
        return place
      }
      for (index, paragraph) in block.paragraphs.enumerated() {
        if paragraph.style.isTrailing { places[index].isTrailing = true }
        guard paragraph.kind == .day else { continue }
        places[index].isCentered = true
        places[index].above = 6
        places[index].below = 12
      }
      // Over its name.
      for (index, paragraph) in block.paragraphs.enumerated() {
        guard let room = pictureRoom(of: paragraph) else { continue }
        places[index].above += Int(room.height.rounded(.up)) + Self.pictureGap
      }
      let isStatus = block.id == "status"
      if isStatus {
        places[0].isCentered = true
        places[0].above = 72
      }
      let isCard = block.paragraphs[0].style.background != nil && block.paragraphs[0].isTitle
      if let last = block.paragraphs.last, last.spans.isEmpty, last.style.background == nil {
        // Cards follow one another closely; the rest of the page breathes.
        places[places.count - 1].isFlat = true
        places[places.count - 1].above =
          Int(theme.layout.blockSpacing * (isCard ? 0.45 : 0.6))
      }
      var tables: [Int: Int] = [:]
      var cells: [CellLayout] = []
      let column = width - side - rightSide
      for (index, paragraph) in block.paragraphs.enumerated() {
        guard case .row(_, isHeader: true) = paragraph.kind else { continue }
        let end =
          block.paragraphs[(index + 1)...].firstIndex { paragraph in
            if case .row(_, isHeader: false) = paragraph.kind { false } else { true }
          } ?? block.paragraphs.count
        let rows = (index..<end).map { row -> [Int] in
          guard case .row(let cells, _) = block.paragraphs[row].kind else { return [] }
          return cells.map { cell in cell.reduce(0) { $0 + measure($1) } }
        }
        let natural = (0..<(rows[0].count)).map { column in rows.map { $0[column] }.max() ?? 0 }
        // A bubble leaves some of the column on its left.
        let around =
          places[index].left + 2 * Self.inset + 4
          + (paragraph.style.background == .bubble ? 80 + 2 * Self.inset + 8 : 0)
        let widths =
          column > 0
          ? ConversationTableColumns.widths(
            natural: natural, available: column - around, spacing: Self.cellSpacing) : natural
        let wraps = widths != natural
        var stop = 0
        let tabs = widths.dropLast().map { width -> Int32 in
          stop += width + Self.cellSpacing
          return Int32(stop)
        }
        tables[index] = stop + (widths.last ?? 0) + 2 * Self.inset + 4
        for row in index..<end {
          places[row].tabs = wraps ? [] : tabs
          // Its frame gives the first and the last their own.
          if row > index { places[row].above = 6 }
          if row < end - 1 { places[row].below = 8 }
          guard wraps, case .row(let words, _) = block.paragraphs[row].kind else { continue }
          places[row].isVeiled = true
          var x = 0
          var height = 0
          for (spans, width) in zip(words, widths) {
            let markup = spans.map(self.markup).joined()
            cells.append(
              CellLayout(paragraph: row, x: x, width: width, spans: spans, markup: markup))
            height = max(
              height,
              Int(
                polyvibe_text_cell_height(UnsafeMutableRawPointer(view), markup, Int32(width))))
            x += width + Self.cellSpacing
          }
          places[row].cells = height
        }
      }
      var bands: [BandLayout] = []
      var table: BandLayout?
      let all = ConversationBand.bands(of: block)
      // What a tool printed is copied from its card, not from here: as on Windows.
      let copied = all.filter { band in
        band.kind == .code
          && !all.contains {
            if case .card = $0.kind {
              $0.paragraphs.contains(band.paragraphs.lowerBound)
            } else {
              false
            }
          }
      }
      func copyRoom(at paragraph: Int) -> Int {
        guard let band = copied.first(where: { $0.paragraphs.contains(paragraph) }) else {
          return 0
        }
        let runs =
          block.canRun != nil && block.paragraphs[band.paragraphs.lowerBound].command != nil
        return runs ? 2 * Self.copyRoom : Self.copyRoom
      }
      // Each ground before those over it: the inner ones are inset by the outer ones.
      for band in all {
        guard let first = band.paragraphs.first, let last = band.paragraphs.last else { continue }
        var layout = BandLayout(band: band)
        // In a bubble already, or not.
        layout.hugged = places[first].hugged
        var (gap, room, side) = (0, 0, 0)
        switch band.kind {
        case .message: (gap, room, side) = (0, 8, Self.inset)
        case .card: (gap, room, side) = (first > 0 ? 6 : 0, 6, Self.inset)
        case .code: (gap, room, side) = (first > 0 ? 6 : 0, 8, Self.inset)
        case .table: (gap, room, side) = (first > 0 ? 8 : 0, 6, Self.inset)
        case .lines, .quote: break
        case .tableHeader, .tableRow:
          // Inside the frame, whose place is known.
          guard let table else { continue }
          layout.left = table.left + 1
          layout.hugged = table.hugged
          layout.width = table.width.map { $0 - 2 }
          if band.kind == .tableHeader {
            layout.top = table.top + 1
          } else {
            layout.height = 1
          }
          bands.append(layout)
          continue
        }
        let hanging = places[first].hanging
        let indent = Self.indentStep * (block.paragraphs[first].style.indent - band.indent)
        layout.left = places[first].left - hanging - indent
        layout.right = places[first].right
        if band.kind == .lines {
          // As wide as the code it is in.
          layout.left -= Self.inset
          layout.right -= Self.inset + copyRoom(at: first)
        }
        // The space asked over the first line stays outside its ground.
        if side > 0 { gap = max(gap, first > 0 ? places[first].above : 0) }
        if side > 0 {
          let outside = bands.contains { $0.band.paragraphs.lowerBound == first }
          if !outside { places[first].above = 0 }
        }
        layout.top = places[first].above + gap
        layout.bottom = max(places[last].below - 2, 0)
        places[first].above += gap + room
        places[last].below += room
        if band.kind == .message, band.background == .bubble {
          let widest = band.paragraphs.map { index in
            // Code has the margins of its own ground, inside the bubble's.
            places[index].left + (block.paragraphs[index].isCode ? 2 * Self.inset : 0)
              + copyRoom(at: index)
              + block.paragraphs[index].spans.reduce(0) { $0 + measure($1) }
          }.max()
          layout.hugged = (widest ?? 0) + 2 * Self.inset + 8
        }
        for index in band.paragraphs {
          places[index].left += side
          places[index].right += side
          if band.kind == .code { places[index].right += copyRoom(at: index) }
          if let hugged = layout.hugged { places[index].hugged = hugged }
        }
        if band.kind == .table {
          layout.width = tables[first]
          table = layout
        }
        layout.isCopied = band.kind == .code && copyRoom(at: first) > 0
        bands.append(layout)
      }
      if !isCard, !isStatus {
        let above = Int(theme.layout.blockSpacing * 0.35)
        places[0].above += above
        for index in bands.indices where bands[index].band.paragraphs.lowerBound == 0 {
          bands[index].top += above
        }
      }
      let icons = self.icons(of: block, in: &places)
      return BlockLayout(
        paragraphs: places, bands: bands, icons: icons, cells: cells, hasTable: !tables.isEmpty)
    }

    private static let pictureGap = 6

    /// The size of the image an attachment's line shows, or will: `nil` for its name alone.
    private func pictureRoom(of paragraph: ConversationParagraph) -> (
      width: Double, height: Double
    )? {
      guard let attachment = paragraph.attachment, let pictures,
        case let state = pictures.state(of: attachment), state != .missing
      else { return nil }
      return ConversationPictures.shownSize(of: state)
    }

    /// An image was read, or is not there: the messages that show it are laid out again.
    private func pictureChanged(_ key: String) {
      let changed = blocks.indices.filter { index in
        blocks[index].pictures.contains { ConversationPictures.key(of: $0) == key }
      }
      guard !changed.isEmpty else { return }
      let isNearing = destination == nil && nearsEnd.map { ContinuousClock.now < $0 } == true
      let wasAtEnd = staysAtEnd || isNearing
      let anchor = wasAtEnd || destination != nil ? nil : topAnchor()
      let caret = caretAnchors()
      for index in changed { replace(index..<index + 1, with: [blocks[index]]) }
      select(caret.insert, caret.bound)
      showBands()
      if wasAtEnd {
        send(to: .end)
      } else if let anchor {
        scroll(to: anchor)
      }
      tellRows()
    }

    private func texture(of attachment: MessageAttachment) -> UnsafeMutableRawPointer? {
      let key = ConversationPictures.key(of: attachment)
      if let texture = textures[key] { return texture }
      guard case .shown(let picture)? = pictures?.state(of: attachment) else { return nil }
      let texture = picture.png.withUnsafeBytes {
        polyvibe_texture_new($0.baseAddress, UInt($0.count))
      }
      textures[key] = texture
      return texture
    }

    /// The images of messages no longer on the page are let go.
    private func forgetPictures() {
      let shown = blocks.flatMap(\.pictures)
      pictures?.keep(shown)
      let keys = Set(shown.map(ConversationPictures.key(of:)))
      for (key, texture) in textures where !keys.contains(key) {
        polyvibe_texture_free(texture)
        textures[key] = nil
      }
    }

    /// The image under a point of the widget.
    private func picture(atX x: Double, y: Double) -> MessageAttachment? {
      guard !picturesShown.isEmpty else { return nil }
      var (column, line): (Int32, Int32) = (0, 0)
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, Int32(x), Int32(y), &column, &line)
      return picturesShown.first { shown in
        guard Double(column) >= shown.place.x, Double(column) <= shown.place.x + shown.place.width
        else { return false }
        var iter = GtkTextIter()
        var (top, height): (Int32, Int32) = (0, 0)
        gtk_text_buffer_get_iter_at_offset(buffer, &iter, shown.place.at)
        gtk_text_view_get_line_yrange(view, &iter, &top, &height)
        let inside = Double(line - top) - shown.place.y
        return inside >= 0 && inside <= shown.place.height
      }?.attachment
    }

    /// For the interface's proof: the images drawn, and the tables whose words wrap.
    var drawnPictures: Int { picturesShown.count(where: { $0.place.texture != nil }) }
    var wrappedCells: Int { cells.count }

    /// A span as Pango reads it, for the cells drawn apart from the text.
    private func markup(_ span: ConversationSpan) -> String {
      func escaped(_ text: String) -> String {
        Self.writable(text).replacingOccurrences(of: "&", with: "&amp;")
          .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
          .replacingOccurrences(of: "\"", with: "&quot;")
          .replacingOccurrences(of: "'", with: "&#39;")
      }
      let style = span.style
      var attributes = "foreground=\"\(theme.color(style.color).hex)\""
      let family =
        style.isMonospaced ? (theme.codeFontFamily ?? monospace) : theme.messageFontFamily
      if let family { attributes += " font_family=\"\(escaped(family))\"" }
      if style.isBold { attributes += " weight=\"bold\"" }
      if style.isItalic { attributes += " style=\"italic\"" }
      if style.isStrikethrough { attributes += " strikethrough=\"true\"" }
      if style.isUnderlined { attributes += " underline=\"single\"" }
      if style.isCode, !DesktopDisplay.shared.increasedContrast {
        attributes += " background=\"\(theme.codeBackground.hex)\""
      }
      return "<span \(attributes)>\(escaped(span.text))</span>"
    }

    /// What a title shows beside its words: whether it is open, what the tool is, how it ended.
    private func icons(of block: ConversationTextBlock, in places: inout [ParagraphLayout])
      -> [IconLayout]
    {
      var icons: [IconLayout] = []
      for (index, paragraph) in block.paragraphs.enumerated() {
        guard case .title(let title) = paragraph.kind else { continue }
        func add(_ symbol: Symbol, _ edge: IconLayout.Edge, _ color: ThemeColor) {
          icons.append(
            IconLayout(symbol: symbol, paragraph: index, edge: edge, color: color))
        }
        let left = places[index].left
        if let isExpanded = title.isExpanded {
          add(isExpanded ? .open : .closed, .left(left - 4), theme.secondaryText)
          places[index].left += 18
        }
        if let name = title.symbolName, paragraph.style.background != nil {
          add(Symbol(tool: name), .left(places[index].left), theme.secondaryText)
          places[index].left += 24
        }
        let look: (Symbol, ThemeColor)? =
          switch title.state {
          case .succeeded: (.done, theme.success)
          case .failed: (.failed, theme.failure)
          case .awaitingPermission: (.privacy, theme.warning)
          case .refused: (.refused, theme.warning)
          case .interrupted: (.stop, theme.secondaryText)
          case .running, nil: nil
          }
        if let look {
          add(look.0, .right(places[index].right), look.1)
          places[index].right += 26
        }
      }
      return icons
    }

    private func measure(_ span: ConversationSpan) -> Int {
      Int(
        polyvibe_text_width(
          UnsafeMutableRawPointer(view), Self.writable(span.text),
          span.style.isMonospaced ? (theme.codeFontFamily ?? monospace) : theme.messageFontFamily,
          span.style.isBold ? 1 : 0, span.style.scale))
    }

    /// From an edge of the view to the column the conversation is read in.
    private var side: Int {
      max((width - reserved - Int(theme.layout.contentWidth)) / 2, sideMargin)
    }

    /// The least left on each side: less in the aside, a third as wide.
    var sideMargin = 24

    /// The same on the right, with what the overview takes.
    private var rightSide: Int { side + reserved }

    /// From the column's left edge to that of a bubble of this width.
    private func bubbleLeft(_ hugged: Int) -> Int {
      max(width - side - rightSide - hugged, 80)
    }

    private func setMargins(of tag: UnsafeMutablePointer<GtkTextTag>, _ layout: ParagraphLayout) {
      let left = side + layout.left + (layout.hugged.map(bubbleLeft) ?? 0)
      polyvibe_paragraph_tag_margins(
        UnsafeMutableRawPointer(tag), Int32(left), Int32(rightSide + layout.right),
        Int32(layout.hanging))
    }

    /// The view has another width: the column stays in its middle, the bubbles on its right.
    private func widthChanged() {
      let width = Int(gtk_widget_get_width(text.widgetPointer))
      guard width > 0, width != self.width else { return }
      let wasAtEnd = self.width == 0 || staysAtEnd
      self.width = width
      layOutColumn(staysAtEnd: wasAtEnd)
    }

    private func layOutColumn(staysAtEnd wasAtEnd: Bool) {
      let anchor = wasAtEnd || destination != nil || blocks.isEmpty ? nil : topAnchor()
      layOutTables()
      for (layout, tag) in paragraphTags { setMargins(of: tag, layout) }
      showBands()
      if wasAtEnd {
        send(to: .end)
      } else if let anchor {
        scroll(to: anchor)
      }
      tellRows()
    }

    /// The rows of a table wrap for the width of the column: those it changes are written again.
    private func layOutTables() {
      let changed = layouts.indices.filter { index in
        guard layouts[index].hasTable else { return false }
        let layout = self.layout(of: blocks[index])
        return layout.paragraphs != layouts[index].paragraphs
          || layout.cells.map(\.width) != layouts[index].cells.map(\.width)
      }
      guard !changed.isEmpty else { return }
      let caret = caretAnchors()
      for index in changed { replace(index..<index + 1, with: [blocks[index]]) }
      select(caret.insert, caret.bound)
    }

    /// The message typed under the page takes some of its height: read to its end, it stays there.
    private func heightChanged() {
      let page = gtk_adjustment_get_page_size(adjustment)
      let lost = pageHeight - page
      pageHeight = page
      guard lost > 0,
        gtk_adjustment_get_value(adjustment) + page + lost
          >= gtk_adjustment_get_upper(adjustment) - ConversationScrollState.bottomTolerance
      else { return }
      // After the layout under way.
      NativeHooks.afterIdle { [weak self] in
        guard let self else { return }
        self.showEndMark()
      }
    }

    /// Tells the view what to draw behind the text, where the blocks are now.
    private func showBands() {
      func packed(_ color: ThemeColor) -> UInt32 { color.packed }
      var shown: [PolyvibeTextBand] = []
      var icons: [PolyvibeTextIcon] = []
      copies = []
      cells = []
      picturesShown = []
      var cellsShown: [PolyvibeTextCell] = []
      /// The names given to C, until it has read them.
      var names: [UnsafeMutablePointer<CChar>?] = []
      defer { names.forEach { free($0) } }
      var blockStart = 0
      for (index, layout) in layouts.enumerated() {
        defer { blockStart += lengths[index] }
        let block = blocks[index]
        if block.id == litBlock {
          var light = PolyvibeTextBand()
          light.start = Int32(blockStart + headLength(of: block))
          light.end = Int32(blockStart + lengths[index])
          light.left = Double(side - 10)
          light.right = Double(rightSide - 10)
          light.radius = 8
          light.fill = packed(theme.accent.faded(0.16))
          shown.append(light)
        }
        for place in block.mark == .set ? block.bookmarks : [] {
          var icon = PolyvibeTextIcon()
          icon.at = Int32(markOffset(ofParagraph: place.paragraph, in: block, from: blockStart))
          icon.x = Double(side - Self.markWidth)
          names.append(strdup(NativeLook.name(of: .bookmark)))
          icon.name = names[names.count - 1].map { UnsafePointer($0) }
          icon.color = packed(theme.accent)
          icons.append(icon)
        }
        if block.headCount > 0, let words = block.paragraphs[0].spans.first {
          // A line on each side of the day, across the column.
          let room = Double(width - side - rightSide - measure(words)) / 2 - 10
          for isRight in [false, true] where room > 0 {
            var line = PolyvibeTextBand()
            line.start = Int32(blockStart)
            line.end = Int32(blockStart + 1)
            line.left = isRight ? Double(width - rightSide) - room : Double(side)
            line.right = Double(width) - line.left - room
            line.height = 1
            line.through = 1
            line.fill = packed(
              DesktopDisplay.shared.increasedContrast
                ? theme.border : theme.secondaryText.faded(0.2))
            shown.append(line)
          }
        }
        for (index, paragraph) in block.paragraphs.enumerated() {
          guard let attachment = paragraph.attachment, let room = pictureRoom(of: paragraph) else {
            continue
          }
          var place = PolyvibeTextPicture()
          place.at = Int32(offset(ofParagraph: index, in: block, from: blockStart))
          place.x =
            paragraph.style.isTrailing
            ? Double(width - rightSide) - room.width
            : Double(side + layout.paragraphs[index].left)
          place.y =
            Double(layout.paragraphs[index].above - Self.pictureGap) - room.height.rounded(.up)
          (place.width, place.height) = (room.width, room.height)
          place.texture = texture(of: attachment)
          picturesShown.append((place, attachment))
        }
        guard !layout.bands.isEmpty || !layout.icons.isEmpty else { continue }
        var starts = [blockStart]
        for paragraph in blocks[index].paragraphs {
          let length = paragraph.spans.reduce(0) {
            $0 + Self.writable($1.text).unicodeScalars.count
          }
          starts.append(starts[starts.count - 1] + length + 1)
        }
        for cell in layout.cells {
          let place = layout.paragraphs[cell.paragraph]
          var drawn = PolyvibeTextCell()
          drawn.start = Int32(starts[cell.paragraph])
          drawn.end = Int32(starts[cell.paragraph + 1])
          drawn.x = Double(side + place.left + (place.hugged.map(bubbleLeft) ?? 0) + cell.x)
          drawn.y = Double(place.above)
          drawn.width = Int32(cell.width)
          names.append(strdup(cell.markup))
          drawn.markup = names[names.count - 1].map { UnsafePointer($0) }
          cellsShown.append(drawn)
          cells.append(cell.spans)
        }
        for place in layout.icons {
          let paragraph = blocks[index].paragraphs[place.paragraph]
          let sign = paragraph.spans.isEmpty ? 0 : Self.sign(0, of: paragraph)
          var icon = PolyvibeTextIcon()
          // On its first word: the sign before it is hidden, and has no height.
          icon.at = Int32(starts[place.paragraph] + sign)
          switch place.edge {
          case .left(let left): icon.x = Double(side + left)
          case .right(let right): icon.x = -Double(rightSide + right)
          }
          names.append(strdup(NativeLook.name(of: place.symbol)))
          icon.name = names[names.count - 1].map { UnsafePointer($0) }
          icon.color = packed(place.color)
          icons.append(icon)
        }
        for place in layout.bands {
          var band = PolyvibeTextBand()
          band.start = Int32(starts[place.band.paragraphs.lowerBound])
          band.end = Int32(starts[place.band.paragraphs.upperBound])
          band.left = Double(side + place.left + (place.hugged.map(bubbleLeft) ?? 0))
          band.right = Double(rightSide + place.right)
          if let wide = place.width {
            band.right = max(Double(width) - band.left - Double(wide), band.right)
          }
          band.height = Double(place.height)
          band.top = Double(place.top)
          band.bottom = Double(place.bottom)
          if let background = place.band.background { band.fill = packed(theme.color(background)) }
          switch place.band.kind {
          case .message:
            band.radius = theme.layout.bubbleRadius
            if place.hugged == nil { band.radius = theme.layout.blockRadius }
            if let border = theme.bubbleBorder { band.border = packed(border) }
          case .card(let state):
            band.radius = theme.layout.blockRadius
            switch state {
            case .failed: band.border = packed(theme.failure)
            case .awaitingPermission: band.border = packed(theme.warning)
            default: band.border = packed(theme.border)
            }
          case .code:
            band.radius = theme.layout.innerRadius
            band.border = packed(theme.border)
            if place.isCopied {
              let code = blocks[index].paragraphs[place.band.paragraphs]
              let start = Int(band.start)
              let written = code.map(\.text).joined(separator: "\n")
              let command = block.canRun == nil ? nil : code.first?.command
              copies.append(
                CodeButton(
                  start: start, right: band.right, code: written, command: command,
                  canRun: block.canRun ?? false))
              if command != nil {
                var run = PolyvibeTextIcon()
                run.at = band.start
                run.x = -(band.right + 8 + Double(Self.copyRoom))
                names.append(strdup(NativeLook.name(of: .doing)))
                run.name = names[names.count - 1].map { UnsafePointer($0) }
                run.color = packed(
                  block.canRun == true ? theme.secondaryText : theme.secondaryText.faded(0.35))
                icons.append(run)
              }
              var icon = PolyvibeTextIcon()
              icon.at = band.start
              icon.x = -(band.right + 8)
              names.append(strdup(NativeLook.name(of: copied == written ? .done : .copy)))
              icon.name = names[names.count - 1].map { UnsafePointer($0) }
              icon.color = packed(theme.secondaryText)
              icons.append(icon)
            }
          case .lines: break
          case .table:
            band.radius = theme.layout.innerRadius
            band.border = packed(theme.border)
          case .tableHeader: band.radius = max(theme.layout.innerRadius - 1, 0)
          case .tableRow: band.fill = packed(theme.border)
          case .quote:
            band.fill = packed(theme.border)
            band.radius = 1.5
            band.right = Double(max(width, 0)) - band.left - 3
          }
          shown.append(band)
        }
      }
      shown.withUnsafeBufferPointer {
        polyvibe_text_bands(UnsafeMutableRawPointer(view), $0.baseAddress, UInt(shown.count))
      }
      picturesShown.map { $0.place }.withUnsafeBufferPointer {
        polyvibe_text_pictures(
          UnsafeMutableRawPointer(view), $0.baseAddress, UInt($0.count), packed(theme.surface))
      }
      cellsShown.withUnsafeBufferPointer {
        polyvibe_text_cells(
          UnsafeMutableRawPointer(view), $0.baseAddress, UInt($0.count), packed(theme.text),
          packed(theme.accent.faded(0.3)))
      }
      icons.withUnsafeBufferPointer {
        polyvibe_text_icons(UnsafeMutableRawPointer(view), $0.baseAddress, UInt(icons.count))
      }
      showOffer()
    }

    /// How long the day over a message is, in characters.
    private func headLength(of block: ConversationTextBlock) -> Int {
      block.paragraphs.prefix(block.headCount).reduce(0) { length, paragraph in
        paragraph.spans.reduce(length + 1) {
          $0 + Self.writable($1.text).unicodeScalars.count
        }
      }
    }

    // MARK: - Back to the end

    private func makeWayToEnd(over overlay: OpaquePointer) {
      let button: WidgetPointer = gtk_button_new()
      NativeLook.add("polyvibe-way-to-end", to: button)
      gtk_widget_set_halign(button, GTK_ALIGN_CENTER)
      gtk_widget_set_valign(button, GTK_ALIGN_END)
      gtk_widget_set_margin_bottom(button, 10)
      gtk_widget_set_margin_end(button, Int32(reserved))
      // What is being typed keeps the keyboard.
      gtk_widget_set_focus_on_click(button, 0)
      gtk_widget_set_visible(button, 0)
      GtkSignals.onVoid(UnsafeMutableRawPointer(button), "clicked") { [weak self] in
        self?.driver?.goToEnd()
      }
      gtk_overlay_add_overlay(overlay, button)
      wayToEnd = Gtk.Widget(button)
    }

    func showWayToEnd(_ unseen: Int?) {
      self.unseen = unseen
      guard let button = wayToEnd?.widgetPointer else { return }
      guard let unseen else {
        if gtk_widget_has_focus(button) != 0 { gtk_widget_grab_focus(text.widgetPointer) }
        return gtk_widget_set_visible(button, 0)
      }
      let words = MomentLook.wayToEnd(unseen)
      let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 5)
      gtk_widget_set_halign(row, GTK_ALIGN_CENTER)
      gtk_box_append(row.cast(GtkBox.self), NativeLook.image(.down, size: 14))
      if unseen > 0 { gtk_box_append(row.cast(GtkBox.self), gtk_label_new(words)) }
      gtk_button_set_child(button.cast(GtkButton.self), row)
      // The arrow alone is a circle as tall as the pill with words.
      if unseen > 0 {
        NativeLook.add("words", to: button)
      } else {
        gtk_widget_remove_css_class(button, "words")
      }
      gtk_widget_set_tooltip_text(button, unseen > 0 ? nil : words)
      NativeAccessibility.setLabel(words, of: button)
      gtk_widget_set_visible(button, 1)
    }

    /// The buttons a script presses: for the interface's proof.
    var wayToEndButton: Gtk.Widget? { unseen == nil ? nil : wayToEnd }
    /// Where the button that runs a command is, as parts of the text's width and height.
    /// Beside the last passage a bookmark can be set on, in the window.
    var passagePoint: (x: Double, y: Double)? {
      guard let index = blocks.lastIndex(where: { $0.mark != nil }),
        let passage = blocks[index].paragraphs.compactMap(\.passage).max()
      else { return nil }
      let start = markOffset(
        ofParagraph: blocks[index].paragraph(ofPassage: passage), in: blocks[index],
        from: lengths[..<index].reduce(0, +))
      var iter = GtkTextIter()
      var line = GdkRectangle()
      var (x, y): (Int32, Int32) = (0, 0)
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(start))
      gtk_text_view_get_iter_location(view, &iter, &line)
      gtk_text_view_buffer_to_window_coords(
        view, GTK_TEXT_WINDOW_WIDGET, Int32(side - Self.markWidth + 7), line.y + line.height / 2,
        &x, &y)
      let (width, height) = (
        Double(gtk_widget_get_width(text.widgetPointer)),
        Double(gtk_widget_get_height(text.widgetPointer))
      )
      guard width > 0, height > 0 else { return nil }
      return NativeDrawerTab.point(of: text, x: Double(x) / width, y: Double(y) / height)
    }

    var runPlace: (x: Double, y: Double)? {
      guard let run = copies.last(where: { $0.command != nil }) else { return nil }
      var iter = GtkTextIter()
      var line = GdkRectangle()
      var (x, y): (Int32, Int32) = (0, 0)
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(run.start))
      gtk_text_view_get_iter_location(view, &iter, &line)
      gtk_text_view_buffer_to_window_coords(
        view, GTK_TEXT_WINDOW_WIDGET, line.x, line.y + line.height / 2, &x, &y)
      let (width, height) = (
        Double(gtk_widget_get_width(text.widgetPointer)),
        Double(gtk_widget_get_height(text.widgetPointer))
      )
      guard width > 0, height > 0 else { return nil }
      let middle = width - run.right - 16 - Double(Self.copyRoom)
      return (middle / width, Double(y) / height)
    }
    var textWidget: Gtk.Widget { text }

    // MARK: - The overview

    /// How far left of the messages a bookmark's tag starts.
    private static let markWidth = 22

    func connect(_ driver: ConversationOverviewDriver) {
      self.driver = driver
      let band = GtkOverviewBand(driver: driver)
      self.band = band
      band.applyTheme(theme)
      band.placed = { [weak self] in self?.placed($0) }
      let overlay = OpaquePointer(root.widgetPointer)
      makeWayToEnd(over: overlay)
      gtk_overlay_add_overlay(overlay, band.widget)
      gtk_overlay_add_overlay(overlay, band.preview)
      dressOverview()
      driver.connect(page: self, band: band)
      paneChanged()
    }

    private func dressOverview() {
      let margin = Double(sideMargin)
      // The blocks follow one another: the space between two is in their height.
      driver?.dress(theme, margins: (margin, margin), spacing: 0)
    }

    /// The overview takes the place of the scroll bar, which comes back without it.
    private func placed(_ placement: ConversationOverviewLayout.Placement?) {
      gtk_scrolled_window_set_policy(
        scrolled.opaquePointer, GTK_POLICY_NEVER,
        placement == nil ? GTK_POLICY_AUTOMATIC : GTK_POLICY_EXTERNAL)
      let reserved = Int(placement?.reserved ?? 0)
      guard reserved != self.reserved else { return }
      let wasAtEnd = staysAtEnd
      self.reserved = reserved
      if let wayToEnd { gtk_widget_set_margin_end(wayToEnd.widgetPointer, Int32(reserved)) }
      if width > 0 { layOutColumn(staysAtEnd: wasAtEnd) }
    }

    var showsLight: Bool { blocks.contains { $0.id == litBlock } }
    var hasScrollBar: Bool {
      var policy = GTK_POLICY_NEVER
      gtk_scrolled_window_get_policy(scrolled.opaquePointer, nil, &policy)
      return policy == GTK_POLICY_AUTOMATIC
    }

    private func paneChanged() {
      driver?.resized(
        width: Double(gtk_widget_get_width(scrolled.widgetPointer)),
        height: Double(gtk_widget_get_height(scrolled.widgetPointer)))
    }

    /// Tells the overview where the blocks are, once GTK has laid them out: once for all the
    /// changes of a turn.
    private func tellRows() {
      guard driver != nil, !tellsRows else { return }
      tellsRows = true
      NativeHooks.afterIdle { [weak self] in
        guard let self else { return }
        self.tellsRows = false
        self.reachDestination()
        self.driver?.rowsChanged()
      }
    }

    /// Where a block's first line is, from the top of the text, and the height of its lines: 0
    /// while GTK has not laid them out.
    private func place(ofBlockAt start: Int, length: Int) -> (top: Double, height: Double) {
      var iter = GtkTextIter()
      var (top, height, last, lastHeight): (Int32, Int32, Int32, Int32) = (0, 0, 0, 0)
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(start))
      gtk_text_view_get_line_yrange(view, &iter, &top, &height)
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(start + max(length - 1, 0)))
      gtk_text_view_get_line_yrange(view, &iter, &last, &lastHeight)
      return (Double(top), height > 0 ? Double(last + lastHeight - top) : 0)
    }

    private var destination: Destination? {
      guard let sent, ContinuousClock.now < sent.until else { return nil }
      return sent.to
    }

    /// Whether what is written, or laid out again, keeps the page at its end: it is there, or on
    /// its way.
    private var staysAtEnd: Bool { destination.map { $0 == .end } ?? isAtEnd }

    private func send(to destination: Destination) {
      sent = (destination, ContinuousClock.now + Self.settlingTime)
      reachDestination()
      // Again once the lines are laid out, then each time the page's height changes.
      tellRows()
    }

    private func showEndMark() {
      nearsEnd = ContinuousClock.now + .milliseconds(300)
      gtk_text_view_scroll_to_mark(view, endMark, 0, 1, 0, 1)
    }

    /// The reader scrolls: the page is no longer sent anywhere.
    private func letGo() {
      sent = nil
      nearsEnd = nil
    }

    private func reachDestination() {
      switch destination {
      case nil: sent = nil
      case .end: showEndMark()
      case .passage(let id, let passage):
        let place = place(ofPassage: passage, in: id)
        go(to: id, offset: place.map { max($0.top - 8, 0) } ?? 0)
      case .block(let id, let offset): go(to: id, offset: offset)
      }
    }

    private func go(to id: String, offset: Double) {
      guard let index = blocks.firstIndex(where: { $0.id == id }) else {
        sent = nil
        return
      }
      let start = lengths[..<index].reduce(0, +)
      let place = place(ofBlockAt: start, length: lengths[index])
      let wanted = place.top + min(offset, max(place.height - 1, 0)) + topMargin
      let end = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
      gtk_adjustment_set_value(adjustment, min(wanted, max(end, 0)))
    }

    private var topMargin: Double { Double(gtk_text_view_get_top_margin(view)) }

    /// The block under a point of the widget, or level with it.
    private func block(atY y: Double) -> ConversationTextBlock? {
      var (bufferX, bufferY, top): (Int32, Int32, Int32) = (0, 0, 0)
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, 0, Int32(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      gtk_text_view_get_line_at_y(view, &iter, bufferY, &top)
      return ConversationAnchor(offset: Int(gtk_text_iter_get_offset(&iter)), lengths: lengths)
        .map { blocks[$0.block] }
    }

    /// The start of a paragraph of the block written from `start`, past the sign of a title, which
    /// is hidden.
    private func markOffset(
      ofParagraph index: Int, in block: ConversationTextBlock, from start: Int
    ) -> Int {
      let paragraph = block.paragraphs[index]
      return offset(ofParagraph: index, in: block, from: start)
        + (paragraph.spans.isEmpty ? 0 : Self.sign(0, of: paragraph))
    }

    private func offset(
      ofParagraph index: Int, in block: ConversationTextBlock, from start: Int
    ) -> Int {
      block.paragraphs.prefix(index).reduce(start) { offset, paragraph in
        paragraph.spans.reduce(offset + 1) {
          $0 + Self.writable($1.text).unicodeScalars.count
        }
      }
    }

    /// The passage at a character of the text, in a message a bookmark can be set on.
    private func passage(atOffset offset: Int) -> Passage? {
      guard let anchor = ConversationAnchor(offset: offset, lengths: lengths) else { return nil }
      let block = blocks[anchor.block]
      guard block.mark != nil else { return nil }
      var end = 0
      let paragraph =
        block.paragraphs.firstIndex { paragraph in
          end += paragraph.spans.reduce(1) { $0 + Self.writable($1.text).unicodeScalars.count }
          return anchor.offset < end
        } ?? block.paragraphs.count - 1
      return Passage(block: block.id, index: block.passage(atParagraph: paragraph))
    }

    /// The passage under a point of the widget, or level with it.
    private func passage(atY y: Double) -> Passage? {
      var (bufferX, bufferY, top): (Int32, Int32, Int32) = (0, 0, 0)
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, 0, Int32(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      gtk_text_view_get_line_at_y(view, &iter, bufferY, &top)
      return passage(atOffset: Int(gtk_text_iter_get_offset(&iter)))
    }

    /// Sets a bookmark on the passage, or takes the one beside it away.
    private func toggleBookmark(_ passage: Passage) {
      let marked = blocks.first { $0.id == passage.block }?.bookmark(beside: passage.index)
      perform(.toggleBookmark(passage.block, passage: marked ?? passage.index))
    }

    /// The bookmark offered beside the passage under the pointer: drawn apart, so that a pointer
    /// going down lines of code has nothing else made again.
    private func showOffer() {
      guard let pointed, let index = blocks.firstIndex(where: { $0.id == pointed.block }),
        blocks[index].bookmark(beside: pointed.index) == nil
      else { return polyvibe_text_pointed_icon(UnsafeMutableRawPointer(view), nil) }
      let start = lengths[..<index].reduce(0, +)
      var icon = PolyvibeTextIcon()
      icon.at = Int32(
        markOffset(
          ofParagraph: blocks[index].paragraph(ofPassage: pointed.index), in: blocks[index],
          from: start))
      icon.x = Double(side - Self.markWidth)
      icon.color = theme.secondaryText.faded(0.45).packed
      NativeLook.name(of: .bookmark).withCString { name in
        icon.name = name
        polyvibe_text_pointed_icon(UnsafeMutableRawPointer(view), &icon)
      }
    }

    /// The passage whose bookmark is under a point of the widget, beside its first line.
    private func markedPassage(atX x: Double, y: Double) -> Passage? {
      guard x >= Double(side - Self.markWidth - 2), x < Double(side - 2),
        let passage = passage(atY: y),
        let index = blocks.firstIndex(where: { $0.id == passage.block })
      else { return nil }
      let block = blocks[index]
      var (bufferX, bufferY): (Int32, Int32) = (0, 0)
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, Int32(x), Int32(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      let start = markOffset(
        ofParagraph: block.paragraph(ofPassage: passage.index), in: block,
        from: lengths[..<index].reduce(0, +))
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(start))
      var line = GdkRectangle()
      gtk_text_view_get_iter_location(view, &iter, &line)
      return bufferY >= line.y - 5 && bufferY <= line.y + line.height + 5 ? passage : nil
    }

    private func pointed(at passage: Passage?) {
      guard passage != pointed else { return }
      pointed = passage
      showOffer()
    }

    // MARK: - The menu

    /// What a click on each entry of the menu does, as it was offered.
    private var menuActions: [ConversationTextAction] = []

    /// The entries of the menu for the passage it opens on: its command, its bookmark.
    ///
    /// - Parameter offset: the character under the pointer, or at the caret.
    private func offerMenu(at offset: Int) {
      var entries: [(title: String, action: ConversationTextAction)] = []
      if let run = copies.last(where: { $0.start <= offset }), let command = run.command,
        run.canRun, offset <= run.start + run.code.unicodeScalars.count
      {
        entries.append((MomentLook.runCommand, .runCommand(command)))
      }
      if let passage = passage(atOffset: offset),
        let block = blocks.first(where: { $0.id == passage.block })
      {
        let marked = block.bookmark(beside: passage.index)
        entries.append(
          (
            marked == nil ? MomentLook.addBookmark : MomentLook.removeBookmark,
            .toggleBookmark(passage.block, passage: marked ?? passage.index)
          ))
      }
      if let aside = asideAction(at: offset) {
        entries.append(
          (String(localized: "Ask in an Aside", bundle: .target("VibeConversationUI")), aside))
      }
      menuActions = entries.map(\.action)
      // GMenu reads `_` as the mark of a mnemonic.
      let titles = entries.map { strdup($0.title.replacingOccurrences(of: "_", with: "__")) }
      defer { titles.forEach { free($0) } }
      titles.map { UnsafePointer<CChar>($0) }.withUnsafeBufferPointer {
        polyvibe_text_menu_entries(
          UnsafeMutableRawPointer(view), $0.baseAddress, Int32($0.count))
      }
    }

    /// Asks about the message there, or about the passage selected in it.
    private func asideAction(at offset: Int) -> ConversationTextAction? {
      func message(at offset: Int) -> ConversationTextBlock? {
        ConversationAnchor(offset: offset, lengths: lengths).map { blocks[$0.block] }
          .flatMap { $0.offersAside ? $0 : nil }
      }
      let asked = message(at: offset)
      if let selected = selectedRange, let message = message(at: selected.lowerBound),
        message.id == asked?.id || (selected.lowerBound...selected.upperBound).contains(offset)
      {
        let words = self.words(in: copiedParts(of: selected) ?? [selected])
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { return .aside(message.id, excerpt: words) }
      }
      return asked.map { .aside($0.id) }
    }

    private func menuChosen(_ index: Int) {
      guard menuActions.indices.contains(index) else { return }
      perform(menuActions[index])
    }

    private func connectMenu() {
      polyvibe_text_menu_connect(
        UnsafeMutableRawPointer(view),
        { context, offset in
          guard let context else { return }
          let page = Unmanaged<GtkConversationView>.fromOpaque(context).takeUnretainedValue()
          MainActor.assumeIsolated { page.offerMenu(at: Int(offset)) }
        },
        { context, index in
          guard let context else { return }
          let page = Unmanaged<GtkConversationView>.fromOpaque(context).takeUnretainedValue()
          MainActor.assumeIsolated { page.menuChosen(Int(index)) }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    // MARK: - The caret

    /// Where the caret and the other end of the selection are, in their blocks: GTK carries both to
    /// the end of a block written again, past the fold just opened with Return.
    private func caretAnchors() -> (insert: ConversationAnchor?, bound: ConversationAnchor?) {
      func anchor(_ mark: UnsafeMutablePointer<GtkTextMark>?) -> ConversationAnchor? {
        var iter = GtkTextIter()
        gtk_text_buffer_get_iter_at_mark(buffer, &iter, mark)
        return ConversationAnchor(offset: Int(gtk_text_iter_get_offset(&iter)), lengths: lengths)
      }
      return (
        anchor(gtk_text_buffer_get_insert(buffer)),
        anchor(gtk_text_buffer_get_selection_bound(buffer))
      )
    }

    private func select(_ insert: ConversationAnchor?, _ bound: ConversationAnchor?) {
      guard let insert, insert.block < lengths.count else { return }
      func iter(_ anchor: ConversationAnchor) -> GtkTextIter {
        var iter = GtkTextIter()
        let offset = lengths[..<anchor.block].reduce(0, +) + anchor.offset
        gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(offset))
        return iter
      }
      var caret = iter(insert)
      var other = bound.flatMap { $0.block < lengths.count ? iter($0) : nil } ?? caret
      gtk_text_buffer_select_range(buffer, &caret, &other)
    }

    // MARK: - Scrolling

    /// As near as the model takes for the end: it counts the messages that come from there on.
    private var isAtEnd: Bool { distanceToEnd <= ConversationScrollState.bottomTolerance }

    /// The line shown at the top — the line as laid out, not its whole paragraph — as its block
    /// and its offset in it: a mark would fall to the start of a block written again.
    private func topAnchor() -> ConversationAnchor? {
      var visible = GdkRectangle()
      gtk_text_view_get_visible_rect(view, &visible)
      var iter = GtkTextIter()
      guard gtk_text_view_get_iter_at_location(view, &iter, visible.x, visible.y) != 0 else {
        return nil
      }
      if gtk_text_view_starts_display_line(view, &iter) == 0 {
        _ = gtk_text_view_backward_display_line_start(view, &iter)
      }
      return ConversationAnchor(offset: Int(gtk_text_iter_get_offset(&iter)), lengths: lengths)
    }

    /// Puts the line of `anchor` at the top, once GTK has laid it out.
    private func scroll(to anchor: ConversationAnchor?) {
      guard let anchor, anchor.block < lengths.count else { return }
      let offset = lengths[..<anchor.block].reduce(0, +) + anchor.offset
      var iter = GtkTextIter()
      gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(offset))
      let mark = gtk_text_buffer_create_mark(buffer, nil, &iter, 1)
      gtk_text_view_scroll_to_mark(view, mark, 0, 1, 0, 0)
      gtk_text_buffer_delete_mark(buffer, mark)
    }

    // MARK: - Copying code

    /// The block of code whose buttons are on the line there, and whether it is the one that runs
    /// it, in the view's coordinates.
    private func codeButton(atX x: Double, y: Double) -> (button: CodeButton, runs: Bool)? {
      var (column, line): (gint, gint) = (0, 0)
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, gint(x), gint(y), &column, &line)
      func isLevel(_ copy: CodeButton) -> Bool {
        var iter = GtkTextIter()
        var place = GdkRectangle()
        gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(copy.start))
        gtk_text_view_get_iter_location(view, &iter, &place)
        return line >= place.y - 8 && line <= place.y + place.height + 8
      }
      for copy in copies {
        let end = Double(width) - copy.right
        if x >= end - 32, x <= end, isLevel(copy) { return (copy, false) }
        guard copy.command != nil else { continue }
        // Apart from the one that copies: a command is run in one click.
        let run = (end - 32 - Double(Self.copyRoom))..<(end - 34)
        if run.contains(x), isLevel(copy) { return (copy, true) }
      }
      return nil
    }

    /// The messages alone (#913): not the days between them, nor the times under them.
    private func copySelection() -> Bool {
      guard let selected = selectedRange, let kept = copiedParts(of: selected) else { return false }
      let words = self.words(in: kept)
      if !words.isEmpty { SystemActions.hooks.copy(words) }
      return true
    }

    private var selectedRange: Swift.Range<Int>? {
      var (start, end) = (GtkTextIter(), GtkTextIter())
      guard gtk_text_buffer_get_selection_bounds(buffer, &start, &end) != 0 else { return nil }
      return Int(gtk_text_iter_get_offset(&start))..<Int(gtk_text_iter_get_offset(&end))
    }

    /// What is copied of a selection; `nil` when it is the selection as it is.
    private func copiedParts(of selected: Swift.Range<Int>) -> [Swift.Range<Int>]? {
      let range = wholeRows(selected)
      let copied = ConversationTextLookup.copied(range, in: blocks, lengths: lengths) {
        Self.writable($0).unicodeScalars.count
      }
      return copied ?? (range == selected ? nil : [range])
    }

    private func words(in parts: [Swift.Range<Int>]) -> String {
      parts.map { part -> String in
        var (from, to) = (GtkTextIter(), GtkTextIter())
        gtk_text_buffer_get_iter_at_offset(buffer, &from, Int32(part.lowerBound))
        gtk_text_buffer_get_iter_at_offset(buffer, &to, Int32(part.upperBound))
        // Without the signs icons are drawn for.
        guard let text = gtk_text_buffer_get_text(buffer, &from, &to, 0) else { return "" }
        defer { g_free(text) }
        return String(cString: text)
      }.joined()
    }

    /// A selection, with the whole of the rows drawn as cells it touches: they are shown selected
    /// whole, whatever part of their hidden words the pointer took.
    private func wholeRows(_ range: Swift.Range<Int>) -> Swift.Range<Int> {
      var (lower, upper) = (range.lowerBound, range.upperBound)
      var start = 0
      for (index, length) in lengths.enumerated() {
        defer { start += length }
        guard !layouts[index].cells.isEmpty, start < range.upperBound,
          start + length > range.lowerBound
        else { continue }
        var position = start
        for (place, paragraph) in zip(layouts[index].paragraphs, blocks[index].paragraphs) {
          let end = paragraph.spans.reduce(position) {
            $0 + Self.writable($1.text).unicodeScalars.count
          }
          if place.isVeiled, position < range.upperBound, end > range.lowerBound {
            lower = min(lower, position)
            upper = max(upper, end)
          }
          position = end + 1
        }
      }
      return lower..<upper
    }

    private func copy(_ code: String) {
      SystemActions.hooks.copy(code)
      copied = code
      showBands()
      NativeHooks.afterDelay(seconds: 1.5) { [weak self] in
        guard let self, copied == code else { return }
        copied = nil
        showBands()
      }
    }

    // MARK: - Clicks and keys

    /// Its messages are all in sight, and stay there: drawn whole from the first frame.
    func showsWhole() {
      polyvibe_text_settles(text.widgetPointer)
      GtkSignals.onVoid(UnsafeMutableRawPointer(text.widgetPointer), POLYVIBE_TEXT_WIDENS) {
        [weak self] in self?.widthChanged()
      }
    }

    private func connectSignals() {
      let widget = text.widgetPointer
      if let click = gtk_gesture_click_new() {
        GtkSignals.onPress(UnsafeMutableRawPointer(click), "pressed") { [unowned self] _, x, y in
          pressedButton = codeButton(atX: x, y: y)
        }
        // As GTK's hypertext demo does: on release, unless the press selected text.
        GtkSignals.onPress(UnsafeMutableRawPointer(click), "released") {
          [unowned self] count, x, y in
          let pressed = pressedButton
          pressedButton = nil
          guard count == 1, gtk_text_buffer_get_has_selection(buffer) == 0 else { return }
          if let (code, runs) = codeButton(atX: x, y: y) {
            // Released on the button it was pressed on: the pointer may have slid from the one
            // beside it, or the page have moved under it.
            guard let pressed, pressed.runs == runs, pressed.button.code == code.code,
              pressed.button.command == code.command
            else { return }
            guard runs else { return copy(code.code) }
            // Greyed when pressed, it stays so until the next press.
            if pressed.button.canRun, code.canRun, let command = code.command {
              perform(.runCommand(command))
            }
            return
          }
          if let passage = markedPassage(atX: x, y: y) { return toggleBookmark(passage) }
          guard let action = action(atX: x, y: y)
          else { return }
          perform(action)
        }
        gtk_widget_add_controller(widget, click)
      }
      if let motion = gtk_event_controller_motion_new() {
        GtkSignals.onPoint(UnsafeMutableRawPointer(motion), "motion") { [unowned self] x, y in
          pointed(at: passage(atY: y))
          let code = codeButton(atX: x, y: y)
          let isLink =
            code.map { !$0.runs || $0.button.canRun }
            ?? (markedPassage(atX: x, y: y) != nil || action(atX: x, y: y) != nil)
          gtk_widget_set_cursor_from_name(widget, isLink ? "pointer" : "text")
          let tooltip =
            code.map {
              $0.runs
                ? MomentLook.runCommand
                : String(localized: "Copy the code", bundle: .target("VibeConversationUI"))
            } ?? self.tooltip(atX: x, y: y)
          if tooltip != shownTooltip {
            shownTooltip = tooltip
            gtk_widget_set_tooltip_text(widget, tooltip)
          }
        }
        GtkSignals.onVoid(UnsafeMutableRawPointer(motion), "leave") { [unowned self] in
          pointed(at: nil)
        }
        gtk_widget_add_controller(widget, motion)
      }
      connectMenu()
      GtkSignals.onVoid(UnsafeMutableRawPointer(widget), "copy-clipboard") { [unowned self] in
        // Before GTK's own, which copies all of it.
        if copySelection() { g_signal_stop_emission_by_name(widget, "copy-clipboard") }
      }
      // The reader takes the page from where it was being sent.
      if let wheel = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL) {
        gtk_event_controller_set_propagation_phase(wheel, GTK_PHASE_CAPTURE)
        GtkSignals.onScroll(UnsafeMutableRawPointer(wheel), "scroll") { [weak self] _, _ in
          self?.letGo()
          return false
        }
        gtk_widget_add_controller(scrolled.widgetPointer, wheel)
      }
      NativeInput.observeKeys(of: text) { [weak self] key in
        self?.letGo()
        guard let self, key.name == .enter, key.isPlain, let action = self.actionAtCaret() else {
          return false
        }
        self.perform(action)
        return true
      }
      if let across = gtk_scrolled_window_get_hadjustment(scrolled.opaquePointer) {
        // After the layout under way, which the margins would start again.
        GtkSignals.onVoid(UnsafeMutableRawPointer(across), "changed") { [weak self] in
          NativeHooks.afterIdle {
            self?.widthChanged()
            self?.paneChanged()
          }
        }
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(adjustment), "changed") { [weak self] in
        self?.heightChanged()
        self?.tellRows()
        NativeHooks.afterIdle { self?.paneChanged() }
      }
      polyvibe_text_keeps_page(text.widgetPointer)
      GtkSignals.onVoid(UnsafeMutableRawPointer(adjustment), "value-changed") { [unowned self] in
        driver?.scrolled()
        // On its way somewhere, it may pass by an end: nobody asked for what is past it.
        guard !isLoadingEarlier, destination == nil,
          gtk_adjustment_get_upper(adjustment) > gtk_adjustment_get_page_size(adjustment)
        else { return }
        if gtk_adjustment_get_value(adjustment) <= 0,
          blocks.first?.id == ConversationTextBlock.earlierID
        {
          isLoadingEarlier = true
          reachedTop()
        } else if isAtEnd, blocks.last?.id == ConversationTextBlock.laterID {
          isLoadingEarlier = true
          reachedEnd()
        }
      }
    }

    /// What the words under a point of the widget say more: the full date of a time.
    private func tooltip(atX x: Double, y: Double) -> String? {
      var (bufferX, bufferY): (Int32, Int32) = (0, 0)
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, Int32(x), Int32(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      guard gtk_text_view_get_iter_at_location(view, &iter, bufferX, bufferY) != 0 else {
        return nil
      }
      return ConversationTextLookup.tooltip(
        at: Int(gtk_text_iter_get_offset(&iter)), in: blocks, lengths: lengths
      ) { Self.writable($0).unicodeScalars.count }
    }

    /// The action of the span under a point of the widget.
    private func action(atX x: Double, y: Double) -> ConversationTextAction? {
      if let picture = picture(atX: x, y: y) { return .view(picture) }
      if let action = cellAction(atX: x, y: y) { return action }
      var bufferX: Int32 = 0
      var bufferY: Int32 = 0
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, Int32(x), Int32(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      let isOnText = gtk_text_view_get_iter_at_location(view, &iter, bufferX, bufferY) != 0
      if isOnText, let action = action(at: iter) { return action }
      guard x >= Double(side), x <= Double(width - rightSide) else { return nil }
      return titleAction(at: iter)
    }

    /// The link under a point, in a cell drawn apart from the text.
    private func cellAction(atX x: Double, y: Double) -> ConversationTextAction? {
      var byte: Int32 = 0
      let index = Int(polyvibe_text_cell_at(UnsafeMutableRawPointer(view), x, y, &byte))
      guard cells.indices.contains(index) else { return nil }
      var end = 0
      return cells[index].first { span in
        end += Self.writable(span.text).utf8.count
        return Int(byte) < end
      }?.action
    }

    private func titleAction(at iter: GtkTextIter) -> ConversationTextAction? {
      var iter = iter
      return ConversationTextLookup.titleAction(
        at: Int(gtk_text_iter_get_offset(&iter)), in: blocks, lengths: lengths
      ) { Self.writable($0).unicodeScalars.count }
    }

    /// The action of the span the caret is in, moved there with the arrows, or of its title: from
    /// a message on the right, the arrows land after the words of the titles.
    private func actionAtCaret() -> ConversationTextAction? {
      var iter = GtkTextIter()
      gtk_text_buffer_get_iter_at_mark(buffer, &iter, gtk_text_buffer_get_insert(buffer))
      return action(at: iter) ?? titleAction(at: iter)
    }

    private func action(at iter: GtkTextIter) -> ConversationTextAction? {
      var iter = iter
      return ConversationTextLookup.action(
        at: Int(gtk_text_iter_get_offset(&iter)), in: blocks, lengths: lengths
      ) { $0.unicodeScalars.count }
    }
  }

  extension GtkConversationView: ConversationOverviewPage {
    func rows() -> [(id: String, top: Double, height: Double)] {
      var start = 0
      return zip(blocks, lengths).compactMap { block, length in
        defer { start += length }
        let place = place(ofBlockAt: start, length: length)
        return place.height > 0 ? (block.id, place.top, place.height) : nil
      }
    }

    var visible: (top: Double, height: Double) {
      (
        gtk_adjustment_get_value(adjustment) - topMargin,
        gtk_adjustment_get_page_size(adjustment)
      )
    }

    func scroll(to blockID: String, offset: Double) {
      send(to: .block(blockID, offset: offset))
    }

    func scroll(by distance: Double) {
      letGo()
      gtk_adjustment_set_value(adjustment, gtk_adjustment_get_value(adjustment) + distance)
    }

    func scrollToEnd() {
      send(to: .end)
    }

    var distanceToEnd: Double {
      max(
        gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
          - gtk_adjustment_get_value(adjustment), 0)
    }
    var isSentToEnd: Bool { destination == .end }

    func selectedBlockID() -> String? {
      guard gtk_text_buffer_get_has_selection(buffer) != 0 else { return nil }
      return caretAnchors().insert.map { blocks[$0.block] }.flatMap { $0.mark == nil ? nil : $0.id }
    }

    func scroll(to blockID: String, passage: Int) {
      send(to: .passage(blockID, passage))
    }

    func place(ofPassage passage: Int, in blockID: String) -> (top: Double, height: Double)? {
      guard let index = blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
      let block = blocks[index]
      guard let first = block.paragraphs.firstIndex(where: { $0.passage == passage }),
        let last = block.paragraphs.lastIndex(where: { $0.passage == passage })
      else { return nil }
      let start = lengths[..<index].reduce(0, +)
      let from = offset(ofParagraph: first, in: block, from: start)
      let to = offset(ofParagraph: last + 1, in: block, from: start)
      let place = place(ofBlockAt: from, length: to - from)
      guard place.height > 0 else { return nil }
      return (place.top - self.place(ofBlockAt: start, length: 1).top, place.height)
    }

    func selectedPassage() -> (blockID: String, passage: Int)? {
      var (start, end) = (GtkTextIter(), GtkTextIter())
      guard gtk_text_buffer_get_selection_bounds(buffer, &start, &end) != 0 else { return nil }
      return passage(atOffset: Int(gtk_text_iter_get_offset(&start))).map { ($0.block, $0.index) }
    }

    func light(_ blockID: String?) {
      guard blockID != litBlock else { return }
      litBlock = blockID
      showBands()
    }
  }
#endif
