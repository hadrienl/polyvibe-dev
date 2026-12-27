#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
  import VibeDomain

  /// What GTK's button of a tab does besides showing it (#820).
  @MainActor
  enum NativeDrawerTab {
    private final class Handler {
      let call: @MainActor (Int, Double) -> Void
      init(_ call: @escaping @MainActor (Int, Double) -> Void) { self.call = call }
    }

    static func connect(
      _ tab: Gtk.Widget, screen: TerminalsScreen, id: TerminalID,
      startRenaming: @escaping @MainActor () -> Void
    ) {
      // Around SwiftCrossUI's button.
      NativeLook.add("polyvibe-tab", to: tab.widgetPointer)
      let drag = screen.tabDrag
      drag.place(id) { [weak tab] in tab.flatMap { middle(of: $0) } }
      NativeInput.observeFiles(of: tab, zone: { nil }) { [weak screen] files, _ in
        screen?.dropFiles(files, on: .side(id)) ?? false
      }
      let handler = Handler { [weak drag] kind, x in
        switch kind {
        case Int(PolyvibePointerPressed): drag?.press(id, at: x)
        case Int(PolyvibePointerMoved): drag?.drag(id, to: x)
        case Int(PolyvibePointerReleased): drag?.release(id, at: x)
        case Int(PolyvibePointerDoubleClicked):
          // Once the button is done with the click: the field is made with the next drawing.
          NativeHooks.afterIdle { startRenaming() }
        default: drag?.cancel()
        }
      }
      polyvibe_pointer_connect(
        UnsafeMutableRawPointer(tab.widgetPointer),
        { context, kind, x in
          guard let context else { return }
          let handler = Unmanaged<Handler>.fromOpaque(context).takeUnretainedValue()
          MainActor.assumeIsolated { handler.call(Int(kind), x) }
        },
        Unmanaged.passRetained(handler).toOpaque(),
        { context in
          if let context { Unmanaged<Handler>.fromOpaque(context).release() }
        })
    }

    static func windowHeight(of widget: Gtk.Widget) -> Double? {
      gtk_widget_get_root(widget.widgetPointer).map {
        Double(
          gtk_widget_get_height(
            UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWidget.self)))
      }
    }

    /// Where a script puts the pointer to be over a tab: in the X window's pixels, its shadow
    /// included.
    static func pointer(at place: (x: Double, y: Double), in window: Gtk.Widget) -> [Double] {
      var left = 0.0
      var top = 0.0
      gtk_native_get_surface_transform(
        gtk_widget_get_native(window.widgetPointer), &left, &top)
      return [place.x + left, place.y + top]
    }

    /// In the window's coordinates.
    static func middle(of widget: Gtk.Widget) -> (x: Double, y: Double)? {
      point(of: widget, x: 0.5, y: 0.5)
    }

    /// A point of the widget, as fractions of its size, in the window's coordinates.
    static func point(of widget: Gtk.Widget, x: Double, y: Double) -> (x: Double, y: Double)? {
      let pointer = widget.widgetPointer
      guard gtk_widget_get_mapped(pointer) != 0, let root = gtk_widget_get_root(pointer) else {
        return nil
      }
      var from = graphene_point_t(
        x: Float(Double(gtk_widget_get_width(pointer)) * x),
        y: Float(Double(gtk_widget_get_height(pointer)) * y))
      var to = graphene_point_t()
      let window = UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)
      guard gtk_widget_compute_point(pointer, window, &from, &to) != 0 else { return nil }
      return (Double(to.x), Double(to.y))
    }
  }
#endif
