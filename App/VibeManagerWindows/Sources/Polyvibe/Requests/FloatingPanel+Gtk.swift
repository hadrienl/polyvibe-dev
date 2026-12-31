#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  /// Whether a window of the application has the keyboard, the floating panel's left out.
  @MainActor
  enum ApplicationActivity {
    private static var changed: (@MainActor (Bool) -> Void)?

    static func observe(from _: NativeWindow, _ changed: @escaping @MainActor (Bool) -> Void) {
      self.changed = changed
      polyvibe_activity_observe(
        { _, active in
          MainActor.assumeIsolated { ApplicationActivity.changed?(active != 0) }
        }, nil)
    }
  }

  /// The floating panel's window on Linux: under X11, above the others and opened without the
  /// keyboard; under Wayland, an ordinary window.
  @MainActor
  final class GtkFloatingPanel {
    var onAction: (@MainActor (FloatingPanelForm.Action, AgentRequestID?) -> Void)?
    var onClosed: (@MainActor () -> Void)?
    var onAvatar: (@MainActor () -> Void)?
    let floats: Bool
    private static let width: Int32 = 360
    private let window: WidgetPointer
    private let content: WidgetPointer
    private let scroller: OpaquePointer
    private let bar: WidgetPointer
    private var shown: FloatingPanelForm?
    private var firstAnswer: WidgetPointer?
    private static let avatarPoints = 72
    /// The avatar, a button that folds the requests, and shows them again.
    private let avatar: WidgetPointer
    private let picture: WidgetPointer
    private var avatarLabel: String?

    init(title: String) {
      window = gtk_window_new()
      content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10)
      let scrolled: WidgetPointer = gtk_scrolled_window_new()
      avatar = gtk_button_new()
      picture = AvatarImageWidget.make(points: Self.avatarPoints)
      scroller = OpaquePointer(scrolled)
      bar = gtk_header_bar_new()
      floats = polyvibe_panel_prepare(UnsafeMutableRawPointer(window)) != 0
      for set in [
        gtk_widget_set_margin_top, gtk_widget_set_margin_bottom, gtk_widget_set_margin_start,
        gtk_widget_set_margin_end,
      ] {
        set(content, 16)
      }
      gtk_scrolled_window_set_policy(scroller, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
      gtk_scrolled_window_set_child(scroller, content)
      gtk_window_set_title(native, title)
      // GTK's own title bar, as the other windows': one drawn by the window manager would not follow
      // the application's theme.
      gtk_header_bar_set_decoration_layout(OpaquePointer(bar), ":close")
      gtk_widget_add_css_class(bar, "polyvibe-plain")
      gtk_window_set_titlebar(native, bar)
      gtk_button_set_child(
        UnsafeMutableRawPointer(avatar).assumingMemoryBound(to: GtkButton.self), picture)
      gtk_widget_add_css_class(avatar, "flat")
      gtk_widget_set_valign(avatar, GTK_ALIGN_END)
      gtk_widget_set_halign(avatar, GTK_ALIGN_END)
      gtk_widget_set_margin_bottom(avatar, 6)
      gtk_widget_set_margin_end(avatar, 6)
      gtk_widget_set_visible(avatar, 0)
      gtk_widget_set_hexpand(scrolled, 1)
      let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
      let rowBox = UnsafeMutableRawPointer(row).assumingMemoryBound(to: GtkBox.self)
      gtk_box_append(rowBox, scrolled)
      gtk_box_append(rowBox, avatar)
      gtk_window_set_child(native, row)
      Signal.on(UnsafeMutableRawPointer(avatar), "clicked") { [weak self] in self?.onAvatar?() }
      Signal.onRequest(UnsafeMutableRawPointer(window), "close-request") { [weak self] in
        self?.onClosed?()
        return true
      }
    }

    private var native: UnsafeMutablePointer<GtkWindow> {
      UnsafeMutableRawPointer(window).assumingMemoryBound(to: GtkWindow.self)
    }

    private var box: UnsafeMutablePointer<GtkBox> {
      UnsafeMutableRawPointer(content).assumingMemoryBound(to: GtkBox.self)
    }

    var isOnScreen: Bool { gtk_widget_get_mapped(window) != 0 }

    var answerPoint: (x: Double, y: Double)? { firstAnswer.flatMap(middle) }

    var avatarPoint: (x: Double, y: Double)? {
      gtk_widget_get_visible(avatar) != 0 ? middle(of: avatar) : nil
    }

    private func middle(of widget: WidgetPointer) -> (x: Double, y: Double)? {
      guard isOnScreen else { return nil }
      var middle = graphene_point_t(
        x: Float(gtk_widget_get_width(widget)) / 2, y: Float(gtk_widget_get_height(widget)) / 2)
      var point = graphene_point_t()
      guard gtk_widget_compute_point(widget, window, &middle, &point) != 0 else { return nil }
      // From the corner of what X11 calls the window: GTK draws its shadow in it.
      var (left, top) = (0.0, 0.0)
      gtk_native_get_surface_transform(gtk_widget_get_native(window), &left, &top)
      return (Double(point.x) + left, Double(point.y) + top)
    }

    func show() {
      guard !isOnScreen else { return }
      polyvibe_panel_show(UnsafeMutableRawPointer(window))
      // Its fonts are known once it is realized.
      fit()
    }

    func hide() { polyvibe_panel_hide(UnsafeMutableRawPointer(window)) }

    /// The avatar as it looks now, and what a click on it does; whether it could be drawn.
    func show(_ image: DesktopAvatarImage?, label: String) -> Bool {
      let isDrawn = AvatarImageWidget.show(image, in: picture, points: Self.avatarPoints)
      // Only when it changes: the picture does several times a second.
      if label != avatarLabel {
        avatarLabel = label
        gtk_widget_set_tooltip_text(avatar, label)
        NativeAccessibility.setLabel(label, of: avatar)
      }
      if (gtk_widget_get_visible(avatar) != 0) != isDrawn {
        gtk_widget_set_visible(avatar, isDrawn ? 1 : 0)
        fit()
      }
      return isDrawn
    }

    func update(_ form: FloatingPanelForm) {
      guard form != shown else { return }
      shown = form
      firstAnswer = nil
      while let child = gtk_widget_get_first_child(content) { gtk_box_remove(box, child) }
      if let header = header(of: form) { gtk_box_append(box, header) }
      for row in form.rows {
        switch row {
        case .line(let line): gtk_box_append(box, make(line))
        case .buttons(let buttons):
          let line: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)
          for (index, button) in buttons.enumerated() {
            let widget = make(button, for: form.request)
            // Its words under the others': it has no edge of its own to line up.
            if index == 0, button.role == .quiet, button.mark == nil {
              gtk_widget_add_css_class(widget, "polyvibe-leading")
            }
            gtk_box_append(line.cast(GtkBox.self), widget)
          }
          gtk_box_append(box, line)
        }
      }
      fit()
    }

    /// As tall as what it says, and scrolled past 520: the window alone would open at the least
    /// height a scrolled view accepts.
    private func fit() {
      let hasAvatar = gtk_widget_get_visible(avatar) != 0
      let isEmpty = shown.map { $0.header.isEmpty && $0.elements.isEmpty } ?? true
      let scrolled = UnsafeMutableRawPointer(scroller).assumingMemoryBound(to: GtkWidget.self)
      gtk_widget_set_visible(scrolled, isEmpty && hasAvatar ? 0 : 1)
      // Over the avatar alone, the title would make the window wider than it.
      gtk_header_bar_set_title_widget(
        OpaquePointer(bar), isEmpty && hasAvatar ? gtk_label_new(nil) : nil)
      var natural: Int32 = 0
      gtk_widget_measure(content, GTK_ORIENTATION_VERTICAL, Self.width, nil, &natural, nil, nil)
      gtk_scrolled_window_set_min_content_height(scroller, min(natural, 520))
      // Beside the avatar, its margin and the button's own; the avatar alone takes what it needs.
      let beside = hasAvatar ? Int32(Self.avatarPoints) + 28 : 0
      gtk_window_set_default_size(native, isEmpty && hasAvatar ? -1 : Self.width + beside, -1)
    }

    /// Whose request it is on the left; its place among the others and the icons on the right.
    private func header(of form: FloatingPanelForm) -> WidgetPointer? {
      guard !form.header.isEmpty else { return nil }
      let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2)
      let rowBox = row.cast(GtkBox.self)
      let title: WidgetPointer = gtk_label_new(form.headline ?? "")
      gtk_label_set_xalign(OpaquePointer(title), 0)
      gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
      gtk_widget_add_css_class(title, "title-4")
      let words = form.header.filter { Symbol($0.action) == nil }
      for button in words { gtk_box_append(rowBox, make(button, for: form.request)) }
      gtk_widget_set_hexpand(title, 1)
      gtk_box_append(rowBox, title)
      if let position = form.position {
        let label: WidgetPointer = gtk_label_new(position)
        gtk_widget_add_css_class(label, "caption")
        gtk_widget_add_css_class(label, "dim-label")
        gtk_widget_set_margin_start(label, 8)
        gtk_widget_set_margin_end(label, 6)
        gtk_box_append(rowBox, label)
      }
      for button in form.header where Symbol(button.action) != nil {
        gtk_box_append(rowBox, make(button, for: form.request))
      }
      return row
    }

    private func make(_ line: FloatingPanelForm.Line) -> WidgetPointer {
      let widget = label(line.text)
      let style =
        switch line.style {
        case .title: "title-4"
        case .heading: "heading"
        case .body: "body"
        case .code: "monospace"
        case .caption: "caption"
        }
      gtk_widget_add_css_class(widget, style)
      if line.style == .code { gtk_widget_add_css_class(widget, "polyvibe-code") }
      if line.style == .caption { gtk_widget_add_css_class(widget, "dim-label") }
      return widget
    }

    /// Wrapped: an option can be a sentence.
    private func label(_ text: String) -> WidgetPointer {
      let widget: WidgetPointer = gtk_label_new(text)
      let label = OpaquePointer(widget)
      gtk_label_set_wrap(label, 1)
      gtk_label_set_wrap_mode(label, PANGO_WRAP_WORD_CHAR)
      gtk_label_set_xalign(label, 0)
      return widget
    }

    private func make(
      _ button: FloatingPanelForm.Button, for request: AgentRequestID?
    ) -> WidgetPointer {
      let widget: WidgetPointer
      if let symbol = Symbol(button.action) {
        widget = gtk_button_new()
        gtk_button_set_child(widget.cast(GtkButton.self), NativeLook.image(symbol))
        gtk_widget_add_css_class(widget, "flat")
        gtk_widget_add_css_class(widget, "polyvibe-icon")
        gtk_widget_set_valign(widget, GTK_ALIGN_CENTER)
      } else if let mark = button.mark {
        widget = gtk_button_new()
        gtk_button_set_child(widget.cast(GtkButton.self), option(button, mark: mark))
        gtk_widget_add_css_class(widget, "flat")
        gtk_widget_add_css_class(widget, "polyvibe-option")
        gtk_widget_set_hexpand(widget, 1)
      } else {
        widget = gtk_button_new_with_label(button.title)
        switch button.role {
        case .main: gtk_widget_add_css_class(widget, "suggested-action")
        case .plain: break
        case .quiet: gtk_widget_add_css_class(widget, "flat")
        }
      }
      gtk_widget_set_sensitive(widget, button.isEnabled ? 1 : 0)
      if let mark = button.mark {
        NativeAccessibility.setLabel(
          SpokenState.selected(
            [button.title, button.help].compactMap { $0 }.joined(separator: ", "), mark.isChosen),
          of: widget)
      } else if let help = button.help {
        gtk_widget_set_tooltip_text(widget, help)
        if Symbol(button.action) != nil { NativeAccessibility.setLabel(help, of: widget) }
      }
      let action = button.action
      if case .answer = action, firstAnswer == nil { firstAnswer = widget }
      Signal.on(UnsafeMutableRawPointer(widget), "clicked") { [weak self] in
        self?.onAction?(action, request)
      }
      return widget
    }

    /// An option of a question: its mark, its words, and what is said of it under them.
    private func option(
      _ button: FloatingPanelForm.Button, mark: FloatingPanelForm.Button.Mark
    ) -> WidgetPointer {
      let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10)
      let sign = NativeLook.image(Symbol(mark: mark))
      if mark.isChosen { gtk_widget_add_css_class(sign, "polyvibe-accent") }
      gtk_box_append(row.cast(GtkBox.self), sign)
      let words: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)
      gtk_widget_set_valign(words, GTK_ALIGN_CENTER)
      gtk_box_append(words.cast(GtkBox.self), label(button.title))
      if let detail = button.help {
        let line = label(detail)
        gtk_widget_add_css_class(line, "caption")
        gtk_widget_add_css_class(line, "dim-label")
        gtk_box_append(words.cast(GtkBox.self), line)
      }
      gtk_box_append(row.cast(GtkBox.self), words)
      return row
    }
  }
#endif
