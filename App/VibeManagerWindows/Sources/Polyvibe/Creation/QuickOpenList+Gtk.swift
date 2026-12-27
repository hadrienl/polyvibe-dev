#if os(Linux)
  import CGtk
  import CSidebarGtk
  import Foundation
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeDomain
  import VibePresentation

  /// Open Quickly's panel on Linux, and what it found: ten rows made once, whose words are changed at
  /// each letter. As tall as its rows, in a widget as tall as the main area.
  /// Laid out by SwiftCrossUI, they took more than 100 ms a letter (#497).
  @MainActor
  final class QuickOpenList {
    @MainActor private final class Row {
      let button: WidgetPointer = gtk_button_new()
      let image: WidgetPointer = gtk_image_new()
      let symbol: WidgetPointer = gtk_image_new()
      let letter: WidgetPointer = gtk_label_new("")
      let name = QuickOpenList.label()
      let reason = QuickOpenList.label("caption", "dim-label")
      let state = QuickOpenList.label("caption", "dim-label")
      var line: QuickOpenForm.Row?
    }

    nonisolated(unsafe) let widget: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
    private(set) var shown: QuickOpenForm?
    private let position = QuickOpenList.label("caption", "dim-label")
    private let header = QuickOpenList.label("caption", "dim-label")
    private let rows = (0..<QuickOpenForm.visibleRows).map { _ in Row() }
    private let notice = QuickOpenList.label()
    private let indexing = QuickOpenList.label("caption", "dim-label")
    private let help = QuickOpenList.label("caption", "dim-label")

    init(choose: @escaping @MainActor (SessionID) -> Void, close: @escaping @MainActor () -> Void) {
      let column: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)
      gtk_widget_set_margin_start(column, 6)
      gtk_widget_set_margin_end(column, 6)
      gtk_widget_set_margin_bottom(column, 6)
      let box = UnsafeMutableRawPointer(column).assumingMemoryBound(to: GtkBox.self)
      gtk_box_append(box, position)
      gtk_box_append(box, header)
      for row in rows {
        let texts: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 1)
        gtk_widget_set_hexpand(texts, 1)
        gtk_widget_set_valign(texts, GTK_ALIGN_CENTER)
        gtk_box_append(texts.cast(GtkBox.self), row.name)
        gtk_box_append(texts.cast(GtkBox.self), row.reason)
        // The state is short, and said whole: the name gives way to it.
        gtk_label_set_ellipsize(OpaquePointer(row.state), PANGO_ELLIPSIZE_NONE)
        let line: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10)
        gtk_image_set_pixel_size(OpaquePointer(row.image), 32)
        gtk_image_set_pixel_size(OpaquePointer(row.symbol), 16)
        for badge in [row.image, row.symbol, row.letter] {
          gtk_widget_set_valign(badge, GTK_ALIGN_CENTER)
          gtk_box_append(line.cast(GtkBox.self), badge)
        }
        gtk_box_append(line.cast(GtkBox.self), texts)
        gtk_box_append(line.cast(GtkBox.self), row.state)
        gtk_button_set_child(row.button.cast(GtkButton.self), line)
        gtk_widget_add_css_class(row.button, "flat")
        gtk_widget_add_css_class(row.button, "polyvibe-found")
        // The keyboard stays in the field.
        gtk_widget_set_focus_on_click(row.button, 0)
        Signal.on(UnsafeMutableRawPointer(row.button), "clicked") { [weak row] in
          if let line = row?.line { choose(line.sessionID) }
        }
        // A widget of GTK 4 is born visible, and `show` skips a row that stays empty.
        gtk_widget_set_visible(row.button, 0)
        gtk_box_append(box, row.button)
      }
      for label in [position, header, notice, indexing, help] {
        gtk_widget_set_margin_start(label, 8)
        gtk_widget_set_margin_end(label, 8)
        gtk_widget_set_margin_top(label, 4)
        gtk_widget_set_margin_bottom(label, 4)
      }
      for label in [notice, indexing, help] {
        gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_NONE)
        gtk_label_set_wrap(OpaquePointer(label), 1)
        gtk_box_append(box, label)
      }
      let scrolled: WidgetPointer = gtk_scrolled_window_new()
      let scroller = OpaquePointer(scrolled)
      gtk_scrolled_window_set_policy(scroller, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
      gtk_scrolled_window_set_propagate_natural_height(scroller, 1)
      gtk_scrolled_window_set_child(scroller, column)
      gtk_widget_set_margin_top(scrolled, gint(QuickOpenView.fieldHeight))
      let panel: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
      gtk_widget_add_css_class(panel, "polyvibe-palette")
      gtk_widget_set_margin_top(panel, gint(QuickOpenView.top))
      gtk_widget_set_margin_bottom(panel, 30)
      gtk_widget_set_margin_start(panel, gint(QuickOpenView.shade))
      gtk_widget_set_margin_end(panel, gint(QuickOpenView.shade))
      gtk_box_append(panel.cast(GtkBox.self), scrolled)
      gtk_box_append(widget.cast(GtkBox.self), panel)
      // Over and under the panel, a click closes it.
      if let click = gtk_gesture_click_new() {
        Signal.onRelease(UnsafeMutableRawPointer(click)) { [widget] _, x, y in
          let picked = gtk_widget_pick(widget, x, y, GTK_PICK_DEFAULT)
          if picked == nil || picked == widget { close() }
        }
        gtk_widget_add_controller(widget, click)
      }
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
      Self.set(row.name, to: line.name)
      Self.set(row.reason, to: line.reason)
      Self.set(row.state, to: line.state)
      showBadge(of: line, in: row)
      if line.isSelected {
        gtk_widget_add_css_class(row.button, "polyvibe-chosen")
      } else {
        gtk_widget_remove_css_class(row.button, "polyvibe-chosen")
      }
      NativeAccessibility.setLabel(line.accessibilityLabel, of: row.button)
    }

    /// Its picture, else its symbol, else its letter on its colour.
    private func showBadge(of line: QuickOpenForm.Row, in row: Row) {
      let file = line.iconID.flatMap { Shell.shared.sidebarDriver.file(of: $0) }
      let symbol = file == nil ? Symbol(session: line.symbolName) : nil
      gtk_widget_set_visible(row.image, file == nil ? 0 : 1)
      gtk_widget_set_visible(row.symbol, symbol == nil ? 0 : 1)
      gtk_widget_set_visible(row.letter, file == nil && symbol == nil ? 1 : 0)
      if let file { gtk_image_set_from_file(OpaquePointer(row.image), file.path) }
      if let symbol {
        gtk_image_set_from_icon_name(OpaquePointer(row.symbol), NativeLook.name(of: symbol))
        polyvibe_sidebar_paint_badge(row.symbol, line.colorHex)
      }
      gtk_label_set_text(OpaquePointer(row.letter), line.monogram)
      polyvibe_sidebar_paint_badge(row.letter, line.colorHex)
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
