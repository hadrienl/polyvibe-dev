#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Glibc
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeApplication

  typealias NativeWindow = Gtk.ApplicationWindow
  typealias NativeScrollView = Gtk.ScrolledWindow
  typealias NativeTextField = Gtk.Entry

  /// What the proof window asks of GTK 4 directly, where SwiftCrossUI has no API for it.
  @MainActor
  enum NativeHooks {
    /// GTK's own header bar as the window's title bar, as GNOME draws one: SwiftCrossUI has no
    /// toolbar, and its views cannot be put in it. It holds no button: the proof's buttons are in
    /// the window's toolbar row, where they do something.
    static func decorate(window: NativeWindow) {
      guard gtk_window_get_titlebar(windowPointer(window)) == nil,
        let header = gtk_header_bar_new()
      else { return }
      gtk_window_set_titlebar(windowPointer(window), header)
    }

    /// Nothing in the window has the keyboard any more: for the interface proof (#960).
    static func dropFocus(in window: NativeWindow) {
      gtk_window_set_focus(windowPointer(window), nil)
    }

    private static var hasLeftSearch = false

    /// GTK gives the keyboard to the first field of a window it opens, the sidebar's search: nothing
    /// was asked of it, and its ring drew the eye. Tab starts from the window's top all the same.
    static func leaveSearchAtLaunch(in window: NativeWindow) {
      let target = windowPointer(window)
      func leave() {
        afterIdle {
          guard let focused = gtk_window_get_focus(target) else { return }
          let isField = focused.withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
            g_type_check_instance_is_a($0, gtk_text_get_type()) != 0
          }
          if isField { gtk_window_set_focus(target, nil) }
        }
      }
      if gtk_widget_get_mapped(window.widgetPointer) != 0 { return leave() }
      GtkSignals.onVoid(UnsafeMutableRawPointer(window.widgetPointer), "map") {
        guard !hasLeftSearch else { return }
        hasLeftSearch = true
        leave()
      }
    }

    /// Gives the window the room of its title bar and border, each time SwiftCrossUI has laid it out
    /// (#848). It hands GTK the size of the content for the window's own, the least one as the one
    /// it sets when the content is wider than the window: the content then got less than it asked
    /// for, and SwiftCrossUI set the size again, without end, 56 points lower each time.
    static func fitContent(of window: NativeWindow) {
      guard let root = window.getChild() as? Gtk.CustomRootWidget else { return }
      let widget = window.widgetPointer
      let content = root.widgetPointer
      if gtk_widget_has_css_class(content, "polyvibe-root") == 0 {
        // Cut to the window's round corners, which its own views would fill.
        gtk_widget_add_css_class(content, "polyvibe-root")
        gtk_widget_set_overflow(content, GTK_OVERFLOW_HIDDEN)
      }
      let key = ObjectIdentifier(window)
      var fit = fits[key].flatMap { $0.window === window ? $0 : nil } ?? ContentFit(window: window)
      defer { fits[key] = fit }
      let given = WindowSize(
        width: Int(gtk_widget_get_width(content)), height: Int(gtk_widget_get_height(content)))
      if given != fit.given {
        fit.refusals = 0
        fit.isCut = false
      }

      // The least size is the content's: GTK adds the rest to it by itself. -1 when there is none.
      var width: gint = 0
      var height: gint = 0
      gtk_widget_get_size_request(widget, &width, &height)
      let least = WindowSize(width: max(Int(width), 0), height: max(Int(height), 0))
      if least != fit.least {
        let previous = fit.least ?? least
        fit.least = least
        gtk_widget_set_size_request(content, gint(least.width), gint(least.height))
        if fit.isCut, least.width < previous.width || least.height < previous.height {
          // It needs less than when it was cut: SwiftCrossUI, for which its size is not the one it
          // noted, is told the one it has and lays it out again.
          fit.isCut = false
          fit.refusals = 0
          root.preemptAllocatedSize(allocatedWidth: given.width + 1, allocatedHeight: given.height)
          gtk_widget_queue_allocate(content)
        }
      }

      // SwiftCrossUI has just set a size when it noted the same for the content. Not before the
      // window is drawn: the size it opens at is the window's.
      let noted = root.getSize()
      let size = window.size
      guard given.width > 0, given.height > 0, size.width == noted.width,
        size.height == noted.height
      else { return }
      gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &width, nil, nil, nil)
      gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, &height, nil, nil, nil)

      // Asked again while the content still gets the same: X11's GTK does not ask twice for a size
      // it has asked for, so one a point wider is. Still refused, the window is held under its
      // least size, by a tiling window manager for one: the content is cut rather than laid out
      // again without end. Wayland's GTK never gives less than the least size: the compositor cuts.
      let asked = WindowSize(width: size.width, height: size.height)
      fit.refusals = fit.asked == asked && fit.given == given ? fit.refusals + 1 : 0
      fit.asked = asked
      fit.given = given
      window.size = Gtk.Size(
        width: size.width + max(Int(width) - least.width, 0) + fit.refusals % 2,
        height: size.height + max(Int(height) - least.height, 0))
      fit.isCut = fit.refusals >= 3
      if fit.isCut {
        root.preemptAllocatedSize(allocatedWidth: given.width, allocatedHeight: given.height)
      }
    }

    private struct ContentFit {
      weak var window: NativeWindow?
      /// The least size of the content, as last given to GTK.
      var least: WindowSize?
      /// The content's size SwiftCrossUI last set, and the one it had then.
      var asked: WindowSize?
      var given: WindowSize?
      var refusals = 0
      /// Laid out larger than the window, which is held.
      var isCut = false
    }

    /// By window: they are few.
    private static var fits: [ObjectIdentifier: ContentFit] = [:]

    /// GTK's main loop is the process's: nothing to keep, but it is told to serve the main actor
    /// at once, which GtkBackend does every 50 ms. Its tooltips wait for the pointer to be
    /// over a window of the application.
    static func prepare(window _: NativeWindow) {
      polyvibe_main_queue_serve()
      polyvibe_tooltips_follow_pointer()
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

    /// Nothing on GTK: its resizes are timed by the automatic run only, from the size asked to the
    /// size reached.
    static func observeResizes(
      of _: NativeWindow, began _: @escaping @MainActor () -> Void,
      ended _: @escaping @MainActor () -> Void
    ) {
      // GtkBackend lays the window out from a size allocation it defers to the main loop.
    }

    /// Sets the entry's text as typing does: GTK emits `changed`, which SwiftCrossUI hands to the
    /// field's binding.
    static func setText(of field: NativeTextField, to text: String) {
      gtk_editable_set_text(OpaquePointer(field.widgetPointer), text)
    }

    /// Runs `work` on GTK's main loop once it has nothing more urgent to do.
    nonisolated static func afterIdle(_ work: @escaping @MainActor @Sendable () -> Void) {
      postToMain(work)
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

    /// To the end of the content, as the adjustment knows it when the main loop is idle.
    static func scrollToEnd(_ scrollView: NativeScrollView) {
      scroll(scrollView, to: 1)
    }

    /// Calls `action` when the window is destroyed, as it closes: the measures' last write.
    static func observeClose(of window: NativeWindow, _ action: @escaping @MainActor () -> Void) {
      let box = Unmanaged.passRetained(FrameHandler(action)).toOpaque()
      let destroyed: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void =
        { _, data in
          guard let data else { return }
          let handler = Unmanaged<FrameHandler>.fromOpaque(data).takeUnretainedValue()
          MainActor.assumeIsolated { handler.call() }
        }
      g_signal_connect_data(
        UnsafeMutableRawPointer(window.widgetPointer), "destroy",
        unsafeBitCast(destroyed, to: GCallback.self), box,
        { data, _ in
          if let data { Unmanaged<FrameHandler>.fromOpaque(data).release() }
        },
        GConnectFlags(0))
    }

    static func verticalOffset(of scrollView: NativeScrollView) -> Double {
      verticalAdjustment(scrollView).map(gtk_adjustment_get_value) ?? 0
    }

    static func scroll(_ scrollView: NativeScrollView, toOffset offset: Double) {
      guard let adjustment = verticalAdjustment(scrollView) else { return }
      let range = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
      gtk_adjustment_set_value(adjustment, min(max(offset, 0), max(range, 0)))
    }

    /// Calls `action` each time the scroll view arrives at its top, moved there by a person.
    static func observeScrolledToTop(
      _ scrollView: NativeScrollView, _ action: @escaping @MainActor () -> Void
    ) {
      guard let adjustment = verticalAdjustment(scrollView) else { return }
      let watch = TopWatch { value in
        if value > 1 {
          return false
        }
        return !ProofRun.shared.scrolledByProgramRecently
      } action: {
        action()
      }
      let box = Unmanaged.passRetained(watch).toOpaque()
      let changed: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void =
        { adjustment, data in
          guard let adjustment, let data else { return }
          let watch = Unmanaged<TopWatch>.fromOpaque(data).takeUnretainedValue()
          let value = gtk_adjustment_get_value(
            adjustment.assumingMemoryBound(to: GtkAdjustment.self))
          MainActor.assumeIsolated { watch.changed(to: value) }
        }
      g_signal_connect_data(
        UnsafeMutableRawPointer(adjustment), "value-changed",
        unsafeBitCast(changed, to: GCallback.self), box,
        { data, _ in
          if let data { Unmanaged<TopWatch>.fromOpaque(data).release() }
        },
        GConnectFlags(0))
    }

    /// GtkBackend's paned takes the sidebar's width before the first layout, but gives it part of
    /// every resize (`resize-start-child` is true by default): the sidebar keeps its width, as on
    /// the Mac and on WinUI, and a resize no longer lays its rows out again (#491).
    static func prepareSplitView(_ element: Gtk.Widget, sidebarWidth _: Int = 0) {
      guard let paned = firstPaned(in: element.widgetPointer, depth: 4) else {
        splitViewPreparation = "no GtkPaned found"
        return
      }
      gtk_paned_set_resize_start_child(OpaquePointer(paned), 0)
      splitViewPreparation = "GtkPaned resize-start-child set to false"
      forgetStaleFocus(around: paned)
    }

    /// The main window's columns (#881), which stand in for a split view.
    static func prepareColumns(_ element: Gtk.Widget) {
      forgetStaleFocus(around: element.widgetPointer)
    }

    /// When what has the keyboard goes away, GTK keeps the way to it in the widgets that held it:
    /// Tab, coming back from the header bar, goes on after it and skips the sidebar (#881). It moves
    /// the keyboard only after the next drawing: the way is forgotten then, not when the view goes.
    private static func forgetStaleFocus(around paned: UnsafeMutablePointer<GtkWidget>) {
      let moved:
        @convention(c) (
          UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
        ) -> Void = { window, _, paned in
          guard let window, let paned else { return }
          // None while Tab goes around the window: the split view can only forget then, since it
          // refuses when the keyboard is out of it (`gtk_paned_set_focus_child`).
          let focused = gtk_window_get_focus(window.assumingMemoryBound(to: GtkWindow.self))
          let split = paned.assumingMemoryBound(to: GtkWidget.self)
          // The window's content first, then each side of the split.
          var outermost = split
          while let parent = gtk_widget_get_parent(outermost), gtk_widget_get_parent(parent) != nil
          {
            outermost = parent
          }
          var sides = [outermost]
          var child = gtk_widget_get_first_child(split)
          while let side = child {
            sides.append(side)
            child = gtk_widget_get_next_sibling(side)
          }
          for side in sides {
            if let focused, focused == side || gtk_widget_is_ancestor(focused, side) != 0 {
              continue
            }
            var held: UnsafeMutablePointer<GtkWidget>? = side
            while let current = held {
              held = gtk_widget_get_focus_child(current)
              if held != nil { gtk_widget_set_focus_child(current, nil) }
            }
          }
        }
      let realized: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void =
        { paned, moved in
          guard let paned, let moved,
            let window = gtk_widget_get_root(paned.assumingMemoryBound(to: GtkWidget.self))
          else { return }
          // Goes with the split view.
          g_signal_connect_object(
            UnsafeMutableRawPointer(window), "notify::focus-widget",
            unsafeBitCast(moved, to: GCallback.self), paned, GConnectFlags(0))
        }
      g_signal_connect_data(
        UnsafeMutableRawPointer(paned), "realize", unsafeBitCast(realized, to: GCallback.self),
        unsafeBitCast(moved, to: UnsafeMutableRawPointer.self), nil, GConnectFlags(0))
    }

    private(set) static var splitViewPreparation = "not tried"

    private static func firstPaned(
      in widget: UnsafeMutablePointer<GtkWidget>, depth: Int
    ) -> UnsafeMutablePointer<GtkWidget>? {
      let isPaned = widget.withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
        g_type_check_instance_is_a($0, gtk_paned_get_type()) != 0
      }
      if isPaned { return widget }
      guard depth > 0 else { return nil }
      var child = gtk_widget_get_first_child(widget)
      while let current = child {
        if let found = firstPaned(in: current, depth: depth - 1) { return found }
        child = gtk_widget_get_next_sibling(current)
      }
      return nil
    }

    /// Opens the folder of a file in the file manager, through GIO: the application starts no
    /// process of its own (`ProcessLaunchInventoryTests`). Only a folder that is one: the URI of a
    /// file would open it in its application (`/a/report.pdf/x` names `report.pdf`'s "folder").
    static func reveal(path: String) {
      var isDirectory: ObjCBool = false
      let url = URL(fileURLWithPath: path)
      // A folder is opened itself: GIO cannot select it in its parent.
      let folder =
        FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
          && isDirectory.boolValue ? url : url.deletingLastPathComponent()
      guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { return }
      _ = g_app_info_launch_default_for_uri(folder.absoluteString, nil, nil)
    }

    /// GTK and the window manager fit a window to the screen themselves.
    nonisolated static func workAreaInPoints() -> (width: Int, height: Int)? {
      nil
    }

    /// Nothing of the kind on Linux: GTK 4 comes with the system.
    nonisolated static func requireWindowsAppRuntime() -> [String: Any]? {
      nil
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

    /// The machine the measures were taken on: its name, processor, display and renderer, so that
    /// a runner drawing in software is never taken for a person's computer.
    static func machineDescription(window: NativeWindow?) -> [String: Any] {
      var description: [String: Any] = [
        "processorCount": ProcessInfo.processInfo.activeProcessorCount,
        "memoryGiB": Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824,
        "backend": "GtkBackend",
        "splitView": splitViewPreparation,
        "swiftCrossUI": ProofBuild.swiftCrossUICommit,
        "os": osRelease() ?? ProcessInfo.processInfo.operatingSystemVersionString,
        "gtk": "\(gtk_get_major_version()).\(gtk_get_minor_version()).\(gtk_get_micro_version())",
      ]
      if let cpu = ProcFile.text(of: "/proc/cpuinfo"),
        let line = cpu.split(separator: "\n").first(where: { $0.hasPrefix("model name") }),
        let colon = line.firstIndex(of: ":")
      {
        description["processor"] = line[line.index(after: colon)...].trimmingCharacters(
          in: .whitespaces)
      }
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

    /// The wheel over `content`, in a view that scrolls sideways within a page that scrolls down:
    /// up to GTK 4.20, a view that can scroll one way keeps what goes the other way, and the page
    /// would not move. What `content` itself scrolls, such as a text, comes first.
    static func scrollsPageVertically(from content: Gtk.Widget) {
      guard let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES)
      else { return }
      // Not kept: the controller goes with the widget.
      let widget = content.widgetPointer
      GtkSignals.onScroll(UnsafeMutableRawPointer(scroll), "scroll") { dx, dy in
        let type = gtk_scrolled_window_get_type()
        guard abs(dy) > abs(dx),
          let sideways = gtk_widget_get_ancestor(widget, type),
          let across = gtk_scrolled_window_get_hadjustment(OpaquePointer(sideways)),
          gtk_adjustment_get_upper(across) > gtk_adjustment_get_page_size(across),
          let parent = gtk_widget_get_parent(sideways),
          let page = gtk_widget_get_ancestor(parent, type),
          let down = gtk_scrolled_window_get_vadjustment(OpaquePointer(page))
        else { return false }
        // Shift turns the wheel sideways.
        let state = gtk_event_controller_get_current_event_state(scroll)
        guard state.rawValue & GDK_SHIFT_MASK.rawValue == 0 else { return false }
        // GTK's own step for a notch of the wheel; a touchpad gives points.
        let isWheel = gtk_event_controller_scroll_get_unit(scroll) == GDK_SCROLL_UNIT_WHEEL
        let step = isWheel ? pow(gtk_adjustment_get_page_size(down), 2.0 / 3.0) : 1
        gtk_adjustment_set_value(down, gtk_adjustment_get_value(down) + dy * step)
        return true
      }
      gtk_widget_add_controller(widget, scroll)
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

  /// Whether a scroll view has left its top since it last arrived there; only called on the main
  /// thread, from GTK's signals.
  private final class TopWatch: @unchecked Sendable {
    private var wasAway = false
    private let arrivedByPerson: @MainActor (Double) -> Bool
    private let action: @MainActor () -> Void

    init(
      arrivedByPerson: @escaping @MainActor (Double) -> Bool,
      action: @escaping @MainActor () -> Void
    ) {
      self.arrivedByPerson = arrivedByPerson
      self.action = action
    }

    @MainActor func changed(to value: Double) {
      if value > 1 {
        wasAway = true
      } else if wasAway && arrivedByPerson(value) {
        wasAway = false
        action()
      }
    }
  }

  /// Only called on the main thread, from GTK's frame clock and signals.
  private final class FrameHandler: @unchecked Sendable {
    let call: @MainActor () -> Void
    init(_ call: @escaping @MainActor () -> Void) { self.call = call }
  }

  extension NativeHooks {
    /// Runs `work` on GTK's main loop in `seconds` (#503).
    static func afterDelay(seconds: Double, _ work: @escaping @MainActor () -> Void) {
      every(milliseconds: UInt32(max(0, seconds * 1000))) {
        work()
        return false
      }
    }

    /// Runs `work` on GTK's main loop every `milliseconds`, at the default priority, while it
    /// returns true (#503).
    static func every(milliseconds: UInt32, _ work: @escaping @MainActor () -> Bool) {
      let box = Unmanaged.passRetained(RepeatingWork(work)).toOpaque()
      g_timeout_add_full(
        G_PRIORITY_DEFAULT, milliseconds,
        { data in
          guard let data else { return 0 }
          let work = Unmanaged<RepeatingWork>.fromOpaque(data).takeUnretainedValue()
          return MainActor.assumeIsolated { work.call() } ? 1 : 0
        },
        box,
        { data in
          guard let data else { return }
          Unmanaged<RepeatingWork>.fromOpaque(data).release()
        })
    }
  }

  private final class RepeatingWork {
    let call: @MainActor () -> Bool
    init(_ call: @escaping @MainActor () -> Bool) { self.call = call }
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
