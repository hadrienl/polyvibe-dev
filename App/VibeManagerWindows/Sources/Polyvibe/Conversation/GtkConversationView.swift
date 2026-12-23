#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
  import VibeConversationDocument

  /// The conversation on Linux (#495): one `GtkTextView`, read-only, in a scrolled window. One
  /// view for the whole page, so that a selection runs across messages and copies as GTK copies
  /// any text; its paragraphs styled by tags — weight, slant, monospaced family, colour, the band
  /// behind code, diffs and the user's messages, the indent of lists, tools and sub-agents.
  ///
  /// Only what changed is written again (`ConversationTextChange`): the reader at the end stays
  /// there as a message grows, one who scrolled up keeps the line they read when earlier messages
  /// come in above it.
  @MainActor
  final class GtkConversationView: ConversationTextView {
    let scrolled: Gtk.ScrolledWindow
    /// Called with the action of the text clicked: a fold, a link, the earlier messages.
    var perform: (ConversationTextAction) -> Void = { _ in }
    /// Called when the reader reaches the top of the page.
    var reachedTop: () -> Void = {}

    private let text: Gtk.TextView
    private let view: UnsafeMutablePointer<GtkTextView>
    private let buffer: UnsafeMutablePointer<GtkTextBuffer>
    private let table: OpaquePointer
    private let adjustment: UnsafeMutablePointer<GtkAdjustment>
    private let endMark: UnsafeMutablePointer<GtkTextMark>
    /// The blocks shown, and their length in characters — Unicode scalars, as GTK counts them.
    private var blocks: [ConversationTextBlock] = []
    private var lengths: [Int] = []
    private var tags: [String: UnsafeMutablePointer<GtkTextTag>] = [:]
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
      gtk_text_view_set_left_margin(view, Int32(Self.margin))
      gtk_text_view_set_right_margin(view, Int32(Self.margin))
      gtk_text_view_set_top_margin(view, Int32(Self.margin))
      gtk_text_view_set_bottom_margin(view, Int32(Self.margin))
      gtk_text_view_set_pixels_below_lines(view, 2)
      var end = GtkTextIter()
      gtk_text_buffer_get_end_iter(buffer, &end)
      // Right gravity: text written at the end goes before it, the mark stays last.
      endMark = gtk_text_buffer_create_mark(buffer, "conversation-end", &end, 0)

      scrolled = Gtk.ScrolledWindow()
      scrolled.setScrollBarPresence(hasVerticalScrollBar: true, hasHorizontalScrollBar: false)
      scrolled.setChild(text)
      gtk_widget_set_hexpand(scrolled.widgetPointer, 1)
      gtk_widget_set_vexpand(scrolled.widgetPointer, 1)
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

    /// The left and right margins of the text, and the step of an indent, in pixels.
    private static let margin = 16
    private static let indentStep = 18

    // MARK: - Changes

    func apply(_ change: ConversationTextChange) {
      let wasAtEnd = isAtEnd
      // The line at the top, kept there when blocks above it or around it are written again. Not
      // for a change at the end: GTK keeps the text above as it is, and the reader with it.
      let anchor =
        change.kind == .start || (change.kind == .middle && !wasAtEnd) ? topAnchor() : nil
      // Another conversation has a caret of its own, at its end.
      let caret = change.kind == .replaced ? nil : caretAnchors()
      replace(change.range, with: change.blocks)
      if let caret {
        select(
          caret.insert?.moved(by: change, lengths: lengths),
          caret.bound?.moved(by: change, lengths: lengths))
      }
      if change.kind == .replaced || (wasAtEnd && change.kind != .start) {
        gtk_text_view_scroll_to_mark(view, endMark, 0, 1, 0, 1)
      } else if let anchor {
        scroll(to: anchor.moved(by: change, lengths: lengths))
      }
      if change.kind == .start {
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
      let anchor = blocks.isEmpty || isAtEnd ? nil : topAnchor()
      for tag in tags.values { gtk_text_tag_table_remove(table, tag) }
      tags.removeAll()
      let image = theme.backdrop.localImage?.absoluteString
      let color = theme.background
      let veil =
        "rgba(\(Int(color.red * 255)),\(Int(color.green * 255)),\(Int(color.blue * 255)),\(theme.backdrop.shownVeil))"
      polyvibe_text_backdrop(UnsafeMutableRawPointer(view), color.hex, image, veil)

      let shown = blocks
      guard !shown.isEmpty else { return }
      let caret = caretAnchors()
      replace(0..<shown.count, with: shown)
      select(caret.insert, caret.bound)
      // The same blocks, of the same lengths: the line at the top is where it was.
      if let anchor { scroll(to: anchor) }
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
      for block in replacement {
        let length = insert(block, at: offset)
        written.append(length)
        offset += length
      }
      lengths.replaceSubrange(range, with: written)
      blocks.replaceSubrange(range, with: replacement)
    }

    /// Writes a block at `offset`, each paragraph ended by a line break; its length.
    private func insert(_ block: ConversationTextBlock, at offset: Int) -> Int {
      var position = offset
      var iter = GtkTextIter()
      for paragraph in block.paragraphs {
        let paragraphStart = position
        for span in paragraph.spans {
          let written = Self.writable(span.text)
          let length = written.unicodeScalars.count
          guard length > 0 else { continue }
          gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(position))
          gtk_text_buffer_insert(buffer, &iter, written, -1)
          apply(tag(for: span.style), from: position, to: position + length)
          position += length
        }
        gtk_text_buffer_get_iter_at_offset(buffer, &iter, Int32(position))
        gtk_text_buffer_insert(buffer, &iter, "\n", -1)
        position += 1
        apply(tag(for: paragraph.style), from: paragraphStart, to: position)
      }
      return position - offset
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

    private func tag(for style: ConversationSpanStyle) -> UnsafeMutablePointer<GtkTextTag> {
      let name =
        "span-\(theme.isDark ? "d" : "l")-\(style.isBold)-\(style.isItalic)-\(style.isMonospaced)"
        + "-\(style.isStrikethrough)-\(style.isUnderlined)-\(style.color)-\(style.scale)"
      if let tag = tags[name] { return tag }
      let tag = polyvibe_text_tag_new(
        UnsafeMutableRawPointer(table), name, style.isBold ? 1 : 0, style.isItalic ? 1 : 0,
        style.isStrikethrough ? 1 : 0, style.isUnderlined ? 1 : 0, style.scale,
        style.isMonospaced ? (theme.codeFontFamily ?? monospace) : theme.messageFontFamily,
        theme.color(style.color).hex, nil, 0, 0
      ).assumingMemoryBound(to: GtkTextTag.self)
      tags[name] = tag
      return tag
    }

    private func tag(for style: ConversationParagraphStyle) -> UnsafeMutablePointer<GtkTextTag> {
      let background = style.background.map { "\($0)" } ?? "none"
      let name =
        "paragraph-\(theme.isDark ? "d" : "l")-\(style.indent)-\(background)-\(style.spaceAbove)"
      if let tag = tags[name] { return tag }
      let band = style.background.map { Self.opaque(theme.color($0), over: theme.background).hex }
      let tag = polyvibe_text_tag_new(
        UnsafeMutableRawPointer(table), name, 0, 0, 0, 0, 1, nil, nil, band,
        Int32(Self.margin + Self.indentStep * style.indent), Int32(style.spaceAbove.rounded())
      ).assumingMemoryBound(to: GtkTextTag.self)
      tags[name] = tag
      return tag
    }

    /// A band's colour laid on the page's: GTK paints a paragraph's background without opacity.
    static func opaque(_ color: ThemeColor, over base: ThemeColor) -> ThemeColor {
      let alpha = color.opacity
      return ThemeColor(
        red: color.red * alpha + base.red * (1 - alpha),
        green: color.green * alpha + base.green * (1 - alpha),
        blue: color.blue * alpha + base.blue * (1 - alpha))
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

    private var isAtEnd: Bool {
      let value = gtk_adjustment_get_value(adjustment)
      let page = gtk_adjustment_get_page_size(adjustment)
      let upper = gtk_adjustment_get_upper(adjustment)
      return value + page >= upper - 8
    }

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

    // MARK: - Clicks and keys

    private func connectSignals() {
      let widget = text.widgetPointer
      if let click = gtk_gesture_click_new() {
        // As GTK's hypertext demo does: on release, unless the press selected text.
        GtkSignals.onPress(UnsafeMutableRawPointer(click), "released") {
          [unowned self] count, x, y in
          guard count == 1, gtk_text_buffer_get_has_selection(buffer) == 0,
            let action = action(atX: x, y: y)
          else { return }
          perform(action)
        }
        gtk_widget_add_controller(widget, click)
      }
      if let motion = gtk_event_controller_motion_new() {
        GtkSignals.onPoint(UnsafeMutableRawPointer(motion), "motion") { [unowned self] x, y in
          gtk_widget_set_cursor_from_name(widget, action(atX: x, y: y) == nil ? "text" : "pointer")
        }
        gtk_widget_add_controller(widget, motion)
      }
      NativeInput.observeKeys(of: text) { [weak self] key in
        guard let self, key.name == .enter, key.isPlain, let action = self.actionAtCaret() else {
          return false
        }
        self.perform(action)
        return true
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(adjustment), "value-changed") { [unowned self] in
        guard !isLoadingEarlier, gtk_adjustment_get_value(adjustment) <= 0,
          gtk_adjustment_get_upper(adjustment) > gtk_adjustment_get_page_size(adjustment),
          blocks.first?.id == "earlier"
        else { return }
        isLoadingEarlier = true
        reachedTop()
      }
    }

    /// The action of the span under a point of the widget.
    private func action(atX x: Double, y: Double) -> ConversationTextAction? {
      var bufferX: Int32 = 0
      var bufferY: Int32 = 0
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, Int32(x), Int32(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      guard gtk_text_view_get_iter_at_location(view, &iter, bufferX, bufferY) != 0 else {
        return nil
      }
      return action(at: iter)
    }

    /// The action of the span the caret is in, moved there with the arrows.
    private func actionAtCaret() -> ConversationTextAction? {
      var iter = GtkTextIter()
      gtk_text_buffer_get_iter_at_mark(buffer, &iter, gtk_text_buffer_get_insert(buffer))
      return action(at: iter)
    }

    private func action(at iter: GtkTextIter) -> ConversationTextAction? {
      var iter = iter
      return ConversationTextLookup.action(
        at: Int(gtk_text_iter_get_offset(&iter)), in: blocks, lengths: lengths
      ) { $0.unicodeScalars.count }
    }
  }
#endif
