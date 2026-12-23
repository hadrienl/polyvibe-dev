#if os(Linux)
  import CGtk
  import Foundation
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeDomain
  import VibePresentation

  /// What Open Quickly found, on Linux: ten rows made once, whose words are changed at each letter.
  /// Laid out by SwiftCrossUI, they took more than 100 ms a letter (#497).
  @MainActor
  final class QuickOpenList {
    @MainActor private final class Row {
      let button: WidgetPointer = gtk_button_new()
      let name = QuickOpenList.label()
      let detail = QuickOpenList.label("caption", "dim-label")
      var line: QuickOpenForm.Row?
    }

    nonisolated(unsafe) let widget: WidgetPointer = gtk_scrolled_window_new()
    private(set) var shown: QuickOpenForm?
    private let position = QuickOpenList.label("caption", "dim-label")
    private let header = QuickOpenList.label("caption", "dim-label")
    private let rows = (0..<QuickOpenForm.visibleRows).map { _ in Row() }
    private let notice = QuickOpenList.label()
    private let indexing = QuickOpenList.label("caption", "dim-label")
    private let help = QuickOpenList.label("caption", "dim-label")

    init(choose: @escaping @MainActor (SessionID) -> Void) {
      let column: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)
      let box = UnsafeMutableRawPointer(column).assumingMemoryBound(to: GtkBox.self)
      gtk_box_append(box, position)
      gtk_box_append(box, header)
      for row in rows {
        let texts: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)
        let textBox = UnsafeMutableRawPointer(texts).assumingMemoryBound(to: GtkBox.self)
        gtk_box_append(textBox, row.name)
        gtk_box_append(textBox, row.detail)
        gtk_button_set_child(
          UnsafeMutableRawPointer(row.button).assumingMemoryBound(to: GtkButton.self), texts)
        gtk_widget_add_css_class(row.button, "flat")
        // The keyboard stays in the field.
        gtk_widget_set_focus_on_click(row.button, 0)
        Signal.on(UnsafeMutableRawPointer(row.button), "clicked") { [weak row] in
          if let line = row?.line { choose(line.sessionID) }
        }
        // A widget of GTK 4 is born visible, and `show` skips a row that stays empty.
        gtk_widget_set_visible(row.button, 0)
        gtk_box_append(box, row.button)
      }
      for label in [notice, indexing, help] {
        gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_NONE)
        gtk_label_set_wrap(OpaquePointer(label), 1)
        gtk_box_append(box, label)
      }
      let scroller = OpaquePointer(widget)
      gtk_scrolled_window_set_policy(scroller, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
      gtk_scrolled_window_set_child(scroller, column)
      g_object_ref_sink(UnsafeMutableRawPointer(widget))
    }

    deinit { g_object_unref(UnsafeMutableRawPointer(widget)) }

    func show(_ form: QuickOpenForm) {
      guard form != shown else { return }
      shown = form
      Self.set(position, to: form.position)
      Self.set(header, to: form.header)
      for (index, row) in rows.enumerated() {
        show(index < form.rows.count ? form.rows[index] : nil, in: row)
      }
      Self.set(notice, to: form.notice)
      Self.set(indexing, to: form.indexing)
      Self.set(help, to: form.help)
    }

    private func show(_ line: QuickOpenForm.Row?, in row: Row) {
      guard line != row.line else { return }
      row.line = line
      gtk_widget_set_visible(row.button, line == nil ? 0 : 1)
      guard let line else { return }
      Self.set(row.name, to: line.title)
      Self.set(row.detail, to: line.detail)
      if line.isSelected {
        gtk_widget_remove_css_class(row.button, "flat")
        gtk_widget_add_css_class(row.button, "suggested-action")
      } else {
        gtk_widget_remove_css_class(row.button, "suggested-action")
        gtk_widget_add_css_class(row.button, "flat")
      }
      NativeAccessibility.setLabel(line.accessibilityLabel, of: row.button)
    }

    /// For the interface proof: a frame, even when the letter typed changed no row.
    func requestFrame() { gtk_widget_queue_draw(widget) }

    /// Whether `observeFrameStarts` tells anything.
    static let tellsFrameStarts = false

    /// Nothing here: a frame asked for always comes, and is told once painted.
    static func observeFrameStarts(_: @escaping @MainActor () -> Void) {
      // `requestFrame` is enough on GTK.
    }

    private static func set(_ label: WidgetPointer, to text: String?) {
      gtk_widget_set_visible(label, text == nil ? 0 : 1)
      if let text { gtk_label_set_text(OpaquePointer(label), text) }
    }

    private static func label(_ styles: String...) -> WidgetPointer {
      let widget: WidgetPointer = gtk_label_new("")
      gtk_label_set_xalign(OpaquePointer(widget), 0)
      gtk_label_set_ellipsize(OpaquePointer(widget), PANGO_ELLIPSIZE_END)
      for style in styles { gtk_widget_add_css_class(widget, style) }
      return widget
    }
  }

  /// The list, as large as the stage leaves it: a letter typed changes nothing here.
  struct QuickOpenListView: GtkWidgetRepresentable {
    let screen: CreationScreen

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      Gtk.Widget(screen.makeQuickOpenList().widget)
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {
      // Its words are given by the screen, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 400)
    }
  }
#endif
