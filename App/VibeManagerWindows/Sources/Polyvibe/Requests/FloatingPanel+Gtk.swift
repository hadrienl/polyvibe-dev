#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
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
    let floats: Bool
    private let window: WidgetPointer
    private let content: WidgetPointer
    private var shown: FloatingPanelForm?
    private var firstAnswer: WidgetPointer?

    init(title: String) {
      window = gtk_window_new()
      content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)
      floats = polyvibe_panel_prepare(UnsafeMutableRawPointer(window)) != 0
      for set in [
        gtk_widget_set_margin_top, gtk_widget_set_margin_bottom, gtk_widget_set_margin_start,
        gtk_widget_set_margin_end,
      ] {
        set(content, 12)
      }
      let scrolled = gtk_scrolled_window_new()
      let scroller = OpaquePointer(scrolled)
      gtk_scrolled_window_set_policy(scroller, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
      gtk_scrolled_window_set_propagate_natural_height(scroller, 1)
      gtk_scrolled_window_set_max_content_height(scroller, 420)
      gtk_scrolled_window_set_child(scroller, content)
      gtk_window_set_title(native, title)
      gtk_window_set_default_size(native, 360, -1)
      gtk_window_set_child(native, scrolled)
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

    var answerPoint: (x: Double, y: Double)? {
      guard isOnScreen, let firstAnswer else { return nil }
      var middle = graphene_point_t(
        x: Float(gtk_widget_get_width(firstAnswer)) / 2,
        y: Float(gtk_widget_get_height(firstAnswer)) / 2)
      var point = graphene_point_t()
      guard gtk_widget_compute_point(firstAnswer, window, &middle, &point) != 0 else { return nil }
      return (Double(point.x), Double(point.y))
    }

    func show() { polyvibe_panel_show(UnsafeMutableRawPointer(window)) }

    func hide() { gtk_widget_set_visible(window, 0) }

    func update(_ form: FloatingPanelForm) {
      guard form != shown else { return }
      shown = form
      firstAnswer = nil
      while let child = gtk_widget_get_first_child(content) { gtk_box_remove(box, child) }
      if !form.header.isEmpty {
        let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
        let rowBox = UnsafeMutableRawPointer(row).assumingMemoryBound(to: GtkBox.self)
        for button in form.header {
          gtk_box_append(rowBox, make(button, for: form.request))
        }
        if let position = form.position { gtk_box_append(rowBox, gtk_label_new(position)) }
        gtk_box_append(box, row)
      }
      for element in form.elements {
        switch element {
        case .line(let line): gtk_box_append(box, make(line))
        case .button(let button): gtk_box_append(box, make(button, for: form.request))
        }
      }
    }

    private func make(_ line: FloatingPanelForm.Line) -> WidgetPointer {
      let widget: WidgetPointer = gtk_label_new(line.text)
      let label = OpaquePointer(widget)
      gtk_label_set_wrap(label, 1)
      gtk_label_set_wrap_mode(label, PANGO_WRAP_WORD_CHAR)
      gtk_label_set_xalign(label, 0)
      let style =
        switch line.style {
        case .title: "title-4"
        case .heading: "heading"
        case .body: "body"
        case .code: "monospace"
        case .caption: "caption"
        }
      gtk_widget_add_css_class(widget, style)
      if line.style == .caption { gtk_widget_add_css_class(widget, "dim-label") }
      return widget
    }

    private func make(
      _ button: FloatingPanelForm.Button, for request: AgentRequestID?
    ) -> WidgetPointer {
      let widget: WidgetPointer = gtk_button_new_with_label(button.title)
      gtk_widget_set_sensitive(widget, button.isEnabled ? 1 : 0)
      if let help = button.help {
        gtk_widget_set_tooltip_text(widget, help)
        if button.title.count == 1 { NativeAccessibility.setLabel(help, of: widget) }
      }
      let action = button.action
      if case .answer = action, firstAnswer == nil { firstAnswer = widget }
      Signal.on(UnsafeMutableRawPointer(widget), "clicked") { [weak self] in
        self?.onAction?(action, request)
      }
      return widget
    }
  }
#endif
