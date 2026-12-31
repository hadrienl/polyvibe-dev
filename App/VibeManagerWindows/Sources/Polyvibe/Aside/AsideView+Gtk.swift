#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
  import VibeDesktopComposition

  /// The session's theme around the aside's messages, which their own view paints: a sheet for the
  /// display, since one aside is on screen at a time.
  @MainActor
  private enum AsideStyle {
    private static var provider: UnsafeMutablePointer<GtkCssProvider>?

    static func apply(_ theme: ConversationTheme) {
      guard let display = gdk_display_get_default() else { return }
      if provider == nil, let made = gtk_css_provider_new() {
        provider = made
        // Over the application's own sheet (`DesktopAppearance`), which colours every icon.
        gtk_style_context_add_provider_for_display(
          display, OpaquePointer(made), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 2)
      }
      guard let provider else { return }
      let family = theme.messageFontFamily.map {
        "font-family: \"\($0.filter { $0 != "\"" && $0 != "\\" && !$0.isNewline })\";"
      }
      gtk_css_provider_load_from_data(
        provider,
        """
        .polyvibe-aside {
          background-color: \(theme.background.hex); color: \(theme.text.hex); border-radius: 9px;
        }
        .polyvibe-aside label.polyvibe-aside-quiet { color: \(theme.secondaryText.hex); }
        .polyvibe-aside label.polyvibe-aside-failure, .polyvibe-aside image.polyvibe-aside-failure {
          color: \(theme.warning.hex);
        }
        .polyvibe-aside-card {
          background-color: \(theme.raised.hex); border: 1px solid \(theme.border.hex);
          border-radius: \(Int(theme.layout.innerRadius))px; padding: 6px;
        }
        .polyvibe-aside-card:focus-within { border-color: \(theme.accent.hex); }
        .polyvibe-aside-card textview, .polyvibe-aside-card textview > text {
          background: none; border-color: transparent; color: \(theme.text.hex); \(family ?? "")
        }
        .polyvibe-aside-card image { color: \(theme.text.hex); }
        button.polyvibe-aside-send {
          background: \(theme.accent.hex); border: none; border-radius: 14px; box-shadow: none;
          min-width: 28px; min-height: 28px; padding: 0;
        }
        button.polyvibe-aside-send image { color: \(theme.onAccent.hex); }
        button.polyvibe-aside-send:disabled { opacity: 0.4; }
        """, -1)
    }
  }

  private func raw(_ widget: WidgetPointer) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(widget)
  }

  /// The aside: its name and its buttons, the messages, and the field under them (#921).
  @MainActor
  final class GtkAsideView {
    nonisolated(unsafe) let element: WidgetPointer
    /// What its window's title bar holds: its buttons.
    nonisolated(unsafe) let tools: WidgetPointer?
    private let editing: AsideEditing
    private let conversation: GtkConversationView
    private let title: WidgetPointer = gtk_label_new("")
    private let eraseButton: WidgetPointer
    private let empty: WidgetPointer
    private let waiting: WidgetPointer
    private let failure: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)
    private let reason: WidgetPointer = gtk_label_new("")
    private let retryButton: WidgetPointer
    private let unavailable: WidgetPointer
    private let card: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)
    private let quote: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
    private let quoteTitle: WidgetPointer
    private let quoteExcerpt: WidgetPointer
    private let text: WidgetPointer = gtk_text_view_new()
    private let buffer: UnsafeMutablePointer<GtkTextBuffer>
    private let sendButton: WidgetPointer = gtk_button_new()
    private var themes: DesktopConversationThemes?
    private var stops: Bool?
    /// The field is written by the model, or its view is going away: it is not the user's.
    private var applying = false

    init(
      editing: AsideEditing, conversation: GtkConversationView, isDetached: Bool,
      move: @escaping @MainActor () -> Void, leave: @escaping @MainActor () -> Void
    ) {
      self.editing = editing
      self.conversation = conversation
      buffer = gtk_text_view_get_buffer(text.cast(GtkTextView.self))
      element = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)
      g_object_ref_sink(raw(element))
      for margin in [
        gtk_widget_set_margin_start, gtk_widget_set_margin_end, gtk_widget_set_margin_top,
        gtk_widget_set_margin_bottom,
      ] { margin(element, 8) }

      gtk_label_set_xalign(OpaquePointer(title), 0)
      gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
      // A long name is cut: it does not widen the popover past the size the user keeps.
      gtk_label_set_max_width_chars(OpaquePointer(title), 1)
      gtk_widget_set_hexpand(title, 1)
      gtk_widget_add_css_class(title, "heading")
      eraseButton = Self.button(.erase, AsidePane.eraseTitle)
      let moveButton = Self.button(
        isDetached ? .reattach : .detach,
        isDetached ? AsidePane.attachTitle : AsidePane.detachTitle)
      let top: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)
      for widget in [title, eraseButton, moveButton] {
        gtk_box_append(top.cast(GtkBox.self), widget)
      }
      if isDetached {
        // In its window's title bar, which says the title.
        gtk_widget_set_visible(title, 0)
        g_object_ref_sink(raw(top))
        tools = top
      } else {
        gtk_box_append(element.cast(GtkBox.self), top)
        tools = nil
      }

      let page: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
      gtk_widget_add_css_class(page, "polyvibe-aside")
      gtk_widget_set_overflow(page, GTK_OVERFLOW_HIDDEN)
      gtk_widget_set_vexpand(page, 1)
      gtk_box_append(element.cast(GtkBox.self), page)

      // Kept for the next opening: it leaves the one before only now, which may still be fading.
      let messages = conversation.root.widgetPointer
      if let before = gtk_widget_get_parent(messages) {
        g_object_ref(raw(messages))
        gtk_box_remove(before.cast(GtkBox.self), messages)
        gtk_box_append(page.cast(GtkBox.self), messages)
        g_object_unref(raw(messages))
      } else {
        g_object_ref_sink(raw(messages))
        gtk_box_append(page.cast(GtkBox.self), messages)
      }
      empty = Self.words(AsidePane.emptyText, margin: 24)
      gtk_widget_set_vexpand(empty, 1)
      waiting = gtk_spinner_new()
      gtk_widget_set_halign(waiting, GTK_ALIGN_START)
      Self.setMargins(waiting, 12)
      NativeAccessibility.setLabel(AsidePane.waitingTitle, of: waiting)

      let warning = NativeLook.image(.warning)
      gtk_widget_set_valign(warning, GTK_ALIGN_START)
      gtk_widget_add_css_class(warning, "polyvibe-aside-failure")
      gtk_widget_add_css_class(reason, "polyvibe-aside-failure")
      Self.wrap(reason)
      gtk_label_set_xalign(OpaquePointer(reason), 0)
      gtk_label_set_selectable(OpaquePointer(reason), 1)
      gtk_widget_set_hexpand(reason, 1)
      retryButton = gtk_button_new_with_label(AsidePane.retryTitle)
      gtk_widget_set_valign(retryButton, GTK_ALIGN_START)
      for widget in [warning, reason, retryButton] {
        gtk_box_append(failure.cast(GtkBox.self), widget)
      }
      Self.setMargins(failure, 12)
      unavailable = Self.words("", margin: 12)

      quoteTitle = Self.line("polyvibe-aside-quiet")
      quoteExcerpt = Self.line("polyvibe-aside-quiet")
      gtk_widget_add_css_class(quoteTitle, "caption")
      gtk_widget_add_css_class(quoteExcerpt, "caption")
      let removeButton = Self.button(.dismiss, AsidePane.removeQuoteTitle)

      let quoted: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)
      gtk_widget_set_hexpand(quoted, 1)
      gtk_box_append(quoted.cast(GtkBox.self), quoteTitle)
      gtk_box_append(quoted.cast(GtkBox.self), quoteExcerpt)
      gtk_box_append(quote.cast(GtkBox.self), quoted)
      gtk_box_append(quote.cast(GtkBox.self), removeButton)

      let field = makeField()
      gtk_widget_add_css_class(sendButton, "polyvibe-aside-send")
      gtk_widget_set_valign(sendButton, GTK_ALIGN_END)
      let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
      gtk_box_append(row.cast(GtkBox.self), field)
      gtk_box_append(row.cast(GtkBox.self), sendButton)
      gtk_box_append(card.cast(GtkBox.self), quote)
      gtk_box_append(card.cast(GtkBox.self), row)
      gtk_widget_add_css_class(card, "polyvibe-aside-card")
      Self.setMargins(card, 10)
      for widget in [empty, waiting, failure, unavailable, card] {
        gtk_box_append(page.cast(GtkBox.self), widget)
      }

      Signal.on(raw(moveButton), "clicked") { NativeHooks.postToMain { move() } }
      Signal.on(raw(eraseButton), "clicked") { [weak self] in self?.act { $0.erase() } }
      Signal.on(raw(removeButton), "clicked") { [weak self] in self?.act { $0.removeQuote() } }
      Signal.on(raw(retryButton), "clicked") { [weak self] in self?.act { $0.retry() } }
      Signal.on(raw(sendButton), "clicked") { [weak self] in self?.act { $0.press() } }
      Signal.on(UnsafeMutableRawPointer(buffer), "changed") { [weak self] in
        guard let self, !self.applying else { return }
        self.keep(self.written)
      }
      NativeInput.observeKeys(of: Gtk.Widget(text)) { [weak self] key in
        switch key.name {
        case .enter where !key.shift && !key.alt:
          self?.act { $0.send() }
          return true
        case .escape where key.isPlain:
          NativeHooks.postToMain { leave() }
          return true
        default: return false
        }
      }
      DesktopAppearance.shared.onStyle { [weak self] isDark in
        guard let self, !self.applying else { return false }
        self.paint(isDark: isDark)
        return true
      }
      writeField()
    }

    deinit {
      if let tools { g_object_unref(UnsafeMutableRawPointer(tools)) }
      g_object_unref(UnsafeMutableRawPointer(element))
    }

    /// One line at first, six at most.
    private func makeField() -> WidgetPointer {
      let view = text.cast(GtkTextView.self)
      gtk_text_view_set_wrap_mode(view, GTK_WRAP_WORD_CHAR)
      gtk_text_buffer_set_enable_undo(buffer, 1)
      NativeLook.add("polyvibe-frameless", to: text)
      polyvibe_composer_state(text, AsidePane.placeholder, 1)
      NativeAccessibility.setLabel(AsidePane.fieldLabel, of: text)
      let scrolled: WidgetPointer = gtk_scrolled_window_new()
      let window = OpaquePointer(scrolled)
      gtk_scrolled_window_set_child(window, text)
      polyvibe_editor_slot(scrolled)
      gtk_scrolled_window_set_propagate_natural_height(window, 1)
      let line = 21 * DesktopDisplay.shared.textScale
      gtk_scrolled_window_set_min_content_height(window, gint(line + 14))
      gtk_scrolled_window_set_max_content_height(window, gint(6 * line + 14))
      gtk_widget_set_hexpand(scrolled, 1)
      return scrolled
    }

    // MARK: - Pieces

    private static func button(_ symbol: Symbol, _ title: String) -> WidgetPointer {
      let button: WidgetPointer = gtk_button_new()
      gtk_button_set_child(button.cast(GtkButton.self), NativeLook.image(symbol))
      gtk_widget_add_css_class(button, "flat")
      gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
      gtk_widget_set_tooltip_text(button, title)
      NativeAccessibility.setLabel(title, of: button)
      return button
    }

    private static func words(_ text: String, margin: gint) -> WidgetPointer {
      let label: WidgetPointer = gtk_label_new(text)
      wrap(label)
      gtk_label_set_justify(OpaquePointer(label), GTK_JUSTIFY_CENTER)
      gtk_widget_add_css_class(label, "polyvibe-aside-quiet")
      setMargins(label, margin)
      return label
    }

    private static func line(_ style: String) -> WidgetPointer {
      let label: WidgetPointer = gtk_label_new("")
      gtk_label_set_xalign(OpaquePointer(label), 0)
      gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_END)
      gtk_label_set_max_width_chars(OpaquePointer(label), 1)
      gtk_widget_set_hexpand(label, 1)
      gtk_widget_add_css_class(label, style)
      return label
    }

    /// In the width it is given, a path of an error too.
    private static func wrap(_ label: WidgetPointer) {
      gtk_label_set_wrap(OpaquePointer(label), 1)
      gtk_label_set_wrap_mode(OpaquePointer(label), PANGO_WRAP_WORD_CHAR)
      gtk_label_set_max_width_chars(OpaquePointer(label), 1)
      gtk_widget_set_hexpand(label, 1)
    }

    private static func setMargins(_ widget: WidgetPointer, _ margin: gint) {
      gtk_widget_set_margin_start(widget, margin)
      gtk_widget_set_margin_end(widget, margin)
      gtk_widget_set_margin_top(widget, margin)
      gtk_widget_set_margin_bottom(widget, margin)
    }

    // MARK: - What it shows

    func show(_ contents: AsideEditing.Contents) {
      gtk_label_set_text(OpaquePointer(title), contents.title)
      gtk_widget_set_sensitive(eraseButton, contents.canErase ? 1 : 0)
      Self.setShown(conversation.root.widgetPointer, !contents.isEmpty)
      Self.setShown(empty, contents.isEmpty)
      Self.setShown(waiting, contents.isWaiting)
      gtk_spinner_set_spinning(OpaquePointer(waiting), contents.isWaiting ? 1 : 0)
      Self.setShown(failure, contents.failure != nil)
      gtk_label_set_text(OpaquePointer(reason), contents.failure ?? "")
      gtk_widget_set_sensitive(retryButton, contents.unavailable == nil ? 1 : 0)
      Self.setShown(unavailable, contents.unavailable != nil)
      gtk_label_set_text(OpaquePointer(unavailable), contents.unavailable ?? "")
      Self.setShown(card, contents.unavailable == nil)
      Self.setShown(quote, contents.quote != nil)
      gtk_label_set_text(OpaquePointer(quoteTitle), contents.quote?.title ?? "")
      gtk_label_set_text(OpaquePointer(quoteExcerpt), contents.quote?.excerpt ?? "")
      if stops != contents.isAnswering {
        stops = contents.isAnswering
        let title = contents.isAnswering ? AsidePane.stopTitle : AsidePane.sendTitle
        gtk_button_set_child(
          sendButton.cast(GtkButton.self),
          NativeLook.image(contents.isAnswering ? .stop : .send, size: 14))
        gtk_widget_set_tooltip_text(sendButton, title)
        NativeAccessibility.setLabel(title, of: sendButton)
      }
      gtk_widget_set_sensitive(sendButton, contents.canPress ? 1 : 0)
    }

    private static func setShown(_ widget: WidgetPointer, _ isShown: Bool) {
      gtk_widget_set_visible(widget, isShown ? 1 : 0)
    }

    func applyThemes(_ themes: DesktopConversationThemes) {
      self.themes = themes
      paint(isDark: DesktopAppearance.shared.scheme == .dark)
    }

    private func paint(isDark: Bool) {
      guard let theme = themes.map({ isDark ? $0.dark : $0.light }) else { return }
      AsideStyle.apply(theme)
      conversation.applyTheme(theme)
    }

    // MARK: - The field

    /// A button's work, or the field's Return: the keyboard goes back to the field.
    private func act(_ work: (AsideEditing) -> Void) {
      guard !applying else { return }
      work(editing)
      writeField()
      focus()
    }

    private var written: String {
      var (start, end) = (GtkTextIter(), GtkTextIter())
      gtk_text_buffer_get_bounds(buffer, &start, &end)
      guard let text = gtk_text_buffer_get_text(buffer, &start, &end, 0) else { return "" }
      defer { g_free(text) }
      return String(cString: text)
    }

    /// What was typed, unless the draft changed meanwhile without the field: that is what is kept.
    private func keep(_ text: String) {
      guard editing.draft == lastDraft else { return writeField() }
      lastDraft = text
      editing.draft = text
    }

    /// The draft as the field last had it.
    private lazy var lastDraft = editing.draft

    /// The draft changed: written in the field, unless it came from there.
    func followDraft() {
      if !applying, editing.draft != lastDraft { writeField() }
    }

    private func writeField() {
      let wanted = editing.draft
      lastDraft = wanted
      guard wanted != written else { return }
      applying = true
      gtk_text_buffer_set_text(buffer, wanted, gint(wanted.utf8.count))
      applying = false
    }

    func focus() { gtk_widget_grab_focus(text) }

    func setSize(_ size: (width: Double, height: Double)) {
      gtk_widget_set_size_request(element, gint(size.width), gint(size.height))
    }

    /// The widget may live until its popover has closed.
    func end() { applying = true }

    var fieldForProof: String { written }
    var blocksForProof: Int { conversation.blocks.count }
    var hasKeyboardForProof: Bool { gtk_widget_has_focus(text) != 0 }
  }
#endif
