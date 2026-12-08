#if os(Linux)
  import CGtk
  import Foundation
  import Glibc
  import Gtk
  import GtkBackend
  import SwiftCrossUI

  typealias NativeWindow = Gtk.ApplicationWindow
  typealias NativeScrollView = Gtk.ScrolledWindow

  /// What the proof window asks of GTK 4 directly, where SwiftCrossUI has no API for it.
  @MainActor
  enum NativeHooks {
    /// The header bar the mock-up asks for: SwiftCrossUI has no toolbar, so it is GTK's own,
    /// with GTK's own button, outside SwiftCrossUI's views.
    static func decorate(window: NativeWindow) {
      guard let header = gtk_header_bar_new(), let button = gtk_button_new_with_label("New session")
      else { return }
      gtk_widget_add_css_class(button, "suggested-action")
      gtk_header_bar_pack_end(OpaquePointer(header), button)
      gtk_window_set_titlebar(windowPointer(window), header)
    }

    /// Nothing to keep: GTK's main loop is the process's.
    static func prepare(window _: NativeWindow) {
      // GLib's default main context needs no handle.
    }

    /// Calls `handler` each time the window's frame clock has painted a frame (`after-paint`),
    /// layout and drawing done. The frame clock is reached from a tick callback, run once at the
    /// first frame, before its paint; the clock then runs only when there is something to draw.
    static func observeFrames(of window: NativeWindow, _ handler: @escaping @MainActor () -> Void) {
      let box = Unmanaged.passRetained(FrameHandler(handler)).toOpaque()
      gtk_widget_add_tick_callback(
        window.widgetPointer,
        { _, clock, data in
          guard let clock, let data else { return 0 }
          connectAfterPaint(clock: UnsafeMutableRawPointer(clock), handler: data)
          return 0
        },
        box,
        nil
      )
    }

    /// Runs `work` on GTK's main loop once it has nothing more urgent, drawing included.
    nonisolated static func postToMain(_ work: @escaping @MainActor @Sendable () -> Void) {
      let box = Unmanaged.passRetained(MainWork(work)).toOpaque()
      g_idle_add_full(
        G_PRIORITY_DEFAULT_IDLE,
        { data in
          guard let data else { return 0 }
          let work = Unmanaged<MainWork>.fromOpaque(data).takeRetainedValue()
          MainActor.assumeIsolated { work.call() }
          return 0
        },
        box,
        nil
      )
    }

    static func scroll(_ scrollView: NativeScrollView, to fraction: Double) {
      guard let adjustment = verticalAdjustment(scrollView) else { return }
      let range = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
      gtk_adjustment_set_value(adjustment, max(range, 0) * fraction)
    }

    static func contentHeight(of scrollView: NativeScrollView) -> Double {
      verticalAdjustment(scrollView).map(gtk_adjustment_get_upper) ?? 0
    }

    static func resize(_ window: NativeWindow, width: Int, height: Int) {
      gtk_window_set_default_size(windowPointer(window), gint(width), gint(height))
    }

    static func size(of window: NativeWindow) -> WindowSize {
      WindowSize(
        width: Int(gtk_widget_get_width(window.widgetPointer)),
        height: Int(gtk_widget_get_height(window.widgetPointer)))
    }

    /// The process's age, from its start time in `/proc/self/stat`, counted since boot as
    /// `CLOCK_BOOTTIME` counts.
    nonisolated static func processAgeSeconds() -> Double? {
      guard let stat = try? String(contentsOfFile: "/proc/self/stat", encoding: .utf8),
        let end = stat.lastIndex(of: ")")
      else { return nil }
      // Fields after the command's name start at the third; the start time is the 22nd.
      let fields = stat[stat.index(after: end)...].split(separator: " ")
      guard fields.count > 19, let ticks = Double(fields[19]) else { return nil }
      var now = timespec()
      clock_gettime(CLOCK_BOOTTIME, &now)
      let boot = Double(now.tv_sec) + Double(now.tv_nsec) / 1e9
      return boot - ticks / Double(sysconf(Int32(_SC_CLK_TCK)))
    }

    static func systemDescription(window: NativeWindow?) -> [String: Any] {
      var description: [String: Any] = [
        "backend": "GtkBackend",
        "swiftCrossUI": ProofBuild.swiftCrossUICommit,
        "os": osRelease() ?? ProcessInfo.processInfo.operatingSystemVersionString,
        "gtk": "\(gtk_get_major_version()).\(gtk_get_minor_version()).\(gtk_get_micro_version())",
      ]
      if let display = gdk_display_get_default() {
        description["display"] = typeName(UnsafeMutableRawPointer(display))
        description["displayName"] = gdk_display_get_name(display).map { String(cString: $0) }
      }
      if let window {
        description["scaleFactor"] = Int(gtk_widget_get_scale_factor(window.widgetPointer))
        if let renderer = gtk_native_get_renderer(OpaquePointer(window.widgetPointer)) {
          description["renderer"] = typeName(UnsafeMutableRawPointer(renderer))
        }
      }
      return description
    }

    private static func windowPointer(_ window: NativeWindow) -> UnsafeMutablePointer<GtkWindow> {
      UnsafeMutableRawPointer(window.widgetPointer).assumingMemoryBound(to: GtkWindow.self)
    }

    private static func verticalAdjustment(_ scrollView: NativeScrollView)
      -> UnsafeMutablePointer<GtkAdjustment>?
    {
      gtk_scrolled_window_get_vadjustment(OpaquePointer(scrollView.widgetPointer))
    }

    private static func typeName(_ instance: UnsafeMutableRawPointer) -> String {
      let name = g_type_name_from_instance(instance.assumingMemoryBound(to: GTypeInstance.self))
      return name.map { String(cString: $0) } ?? "unknown"
    }

    private static func osRelease() -> String? {
      guard let release = try? String(contentsOfFile: "/etc/os-release", encoding: .utf8) else {
        return nil
      }
      let line = release.split(separator: "\n").first { $0.hasPrefix("PRETTY_NAME=") }
      return line.map { $0.dropFirst("PRETTY_NAME=".count).trimmingCharacters(in: ["\""]) }
    }
  }

  /// Hands `handler`, retained once by `observeFrames`, to the clock's `after-paint` signal,
  /// which releases it with itself.
  private func connectAfterPaint(
    clock: UnsafeMutableRawPointer, handler: UnsafeMutableRawPointer
  ) {
    let afterPaint: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void =
      { _, data in
        guard let data else { return }
        let handler = Unmanaged<FrameHandler>.fromOpaque(data).takeUnretainedValue()
        MainActor.assumeIsolated { handler.call() }
      }
    g_signal_connect_data(
      clock, "after-paint", unsafeBitCast(afterPaint, to: GCallback.self), handler,
      { data, _ in
        if let data { Unmanaged<FrameHandler>.fromOpaque(data).release() }
      },
      GConnectFlags(0))
  }

  /// Only called on the main thread, from GTK's frame clock.
  private final class FrameHandler: @unchecked Sendable {
    let call: @MainActor () -> Void
    init(_ call: @escaping @MainActor () -> Void) { self.call = call }
  }

  private final class MainWork: Sendable {
    let call: @MainActor @Sendable () -> Void
    init(_ call: @escaping @MainActor @Sendable () -> Void) { self.call = call }
  }

  extension View {
    /// Adwaita's `card`: the raised, rounded box GNOME draws a message in.
    func proofCard() -> some View {
      inspect(.afterUpdate) { widget in gtk_widget_add_css_class(widget.widgetPointer, "card") }
    }
  }

  extension SwiftCrossUI.Button {
    /// Adwaita's `suggested-action`: the accent-coloured button of the main action.
    func proofSuggestedAction() -> some View {
      inspect(.afterUpdate) { button in
        gtk_widget_add_css_class(button.widgetPointer, "suggested-action")
      }
    }
  }
#endif
