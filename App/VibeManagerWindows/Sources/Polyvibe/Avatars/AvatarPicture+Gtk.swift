#if os(Linux)
  import CGtk
  import Foundation
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeDesktopComposition

  /// GTK's texture of an avatar's expression, let go with it.
  private final class AvatarTexture {
    let pointer: OpaquePointer

    init?(side: Int, rgba: [UInt8]) {
      guard let bytes = rgba.withUnsafeBytes({ g_bytes_new($0.baseAddress, gsize($0.count)) })
      else { return nil }
      defer { g_bytes_unref(bytes) }
      guard
        let texture = gdk_memory_texture_new(
          Int32(side), Int32(side), GDK_MEMORY_R8G8B8A8, bytes, gsize(side * 4))
      else { return nil }
      pointer = texture
    }

    deinit { g_object_unref(UnsafeMutableRawPointer(pointer)) }
  }

  /// A `GtkImage` that shows an avatar (#510): in the floating panel and in the settings.
  @MainActor
  enum AvatarImageWidget {
    static func make(points: Int) -> WidgetPointer {
      let widget: WidgetPointer = gtk_image_new()
      gtk_image_set_pixel_size(OpaquePointer(widget), gint(points))
      return widget
    }

    /// Whether there was something to show.
    @discardableResult
    static func show(_ image: DesktopAvatarImage?, in widget: WidgetPointer, points: Int) -> Bool {
      let texture = image?.drawing(points: points) { AvatarTexture(side: $0, rgba: $1) }
      if let texture {
        gtk_image_set_from_paintable(OpaquePointer(widget), texture.pointer)
      } else {
        gtk_image_clear(OpaquePointer(widget))
      }
      return texture != nil
    }
  }

  /// Whether the desktop asks for less motion: GTK's `gtk-enable-animations`, off.
  @MainActor
  enum SystemMotion {
    static var isReduced: Bool {
      guard let settings = gtk_settings_get_default() else { return false }
      var value = GValue()
      g_value_init(&value, GType(5 << 2))  // G_TYPE_BOOLEAN
      defer { g_value_unset(&value) }
      g_object_get_property(
        UnsafeMutableRawPointer(settings).assumingMemoryBound(to: CGtk.GObject.self),
        "gtk-enable-animations", &value)
      return g_value_get_boolean(&value) == 0
    }
  }

  /// The `GtkImage` of an `AvatarSlot`, in a box: SwiftCrossUI places its own widgets only.
  struct AvatarSlotView: GtkWidgetRepresentable {
    let slot: AvatarSlot
    let points: Int
    let label: String?

    func makeGtkWidget(context _: Context) -> Gtk.Box {
      let box = Gtk.Box(orientation: .vertical)
      let image = AvatarImageWidget.make(points: points)
      box.add(Gtk.Widget(image))
      if let label { NativeAccessibility.setLabel(label, of: image) }
      slot.attach(box, points: points)
      return box
    }

    func updateGtkWidget(_: Gtk.Box, context _: Context) {}

    func sizeThatFits(
      _: ProposedViewSize, gtkWidget _: Gtk.Box, context _: Context
    ) -> ViewSize {
      ViewSize(Double(points), Double(points))
    }

    /// Whether there was something to show.
    static func draw(_ image: DesktopAvatarImage?, in box: Gtk.Box, points: Int) -> Bool {
      guard let widget = gtk_widget_get_first_child(box.widgetPointer) else { return false }
      return AvatarImageWidget.show(image, in: widget, points: points)
    }
  }
#endif
