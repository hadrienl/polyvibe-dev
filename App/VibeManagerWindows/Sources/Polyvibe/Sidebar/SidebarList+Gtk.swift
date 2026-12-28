#if os(Linux)
  import CGtk
  import CSidebarGtk
  import Foundation
  import Gtk
  import GtkBackend
  import SwiftCrossUI

  /// The sidebar's list on Linux (#494): `CSidebarGtk`'s `GtkListView`, in the `navigation-sidebar`
  /// style GNOME's sidebars have, given its lines by the driver.
  @MainActor
  final class GtkSidebarList: SidebarNativeList {
    /// What the C callbacks reach: the driver, weakly.
    @MainActor private final class Target {
      weak var driver: SidebarListDriver?
      init(_ driver: SidebarListDriver) { self.driver = driver }
    }

    let widget: Gtk.Widget
    private let handle: UnsafeMutableRawPointer

    init(driver: SidebarListDriver, name: String) {
      var callbacks = PolyvibeSidebarCallbacks()
      // Kept for the life of the process, as the list is.
      callbacks.context = Unmanaged.passRetained(Target(driver)).toOpaque()
      callbacks.selection_changed = { context, tokens, count, byKeyboard in
        guard let context else { return }
        let names = (0..<count).compactMap { index in tokens?[index].map { String(cString: $0) } }
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated {
          target.driver?.userSelected(names, byKeyboard: byKeyboard != 0)
        }
      }
      callbacks.activated = { context, token in
        guard let context, let token else { return }
        let name = String(cString: token)
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { target.driver?.activated(name) }
      }
      callbacks.children_toggled = { context, token in
        guard let context, let token else { return }
        let name = String(cString: token)
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { target.driver?.childrenToggled(name) }
      }
      callbacks.show_children = { context, token, isShown in
        guard let context, let token else { return 0 }
        let name = String(cString: token)
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        return MainActor.assumeIsolated {
          target.driver?.showChildren(isShown != 0, of: name) == true ? 1 : 0
        }
      }
      callbacks.menu_requested = { context, token, x, y, byKeyboard in
        guard let context else { return }
        let name = token.map { String(cString: $0) }
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated {
          target.driver?.menuRequested(on: name, at: byKeyboard != 0 ? nil : (x, y))
        }
      }
      callbacks.key = { context, key in
        guard let context else { return }
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        let listKey: SidebarListKey? =
          switch key {
          case 0: .rename
          case 1: .collapse
          case 2: .moveUp
          case 3: .moveDown
          default: nil
          }
        guard let listKey else { return }
        MainActor.assumeIsolated { target.driver?.key(listKey) }
      }
      callbacks.menu_chosen = { context, identifier in
        guard let context else { return }
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { target.driver?.menuChosen(Int(identifier)) }
      }
      callbacks.can_drag = { context, token in
        guard let context, let token else { return 0 }
        let name = String(cString: token)
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        return MainActor.assumeIsolated { target.driver?.canDrag(name) == true ? 1 : 0 }
      }
      callbacks.can_drop = { context, token, over, after in
        guard let context, let token, let over else { return 0 }
        let (name, row) = (String(cString: token), String(cString: over))
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        return MainActor.assumeIsolated {
          target.driver?.canDrop(name, on: row, after: after != 0) == true ? 1 : 0
        }
      }
      callbacks.dropped = { context, token, over, after in
        guard let context, let token, let over else { return }
        let (name, row) = (String(cString: token), String(cString: over))
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { target.driver?.dropped(name, on: row, after: after != 0) }
      }
      handle = polyvibe_sidebar_new(name, callbacks)
      widget = Gtk.Widget(
        polyvibe_sidebar_widget(handle).assumingMemoryBound(to: GtkWidget.self))
    }

    func setRows(_ rows: [String: SidebarNativeRow]) {
      for (token, row) in rows {
        polyvibe_sidebar_set_row(
          handle, token, row.kind.rawValue, row.title, row.detail, row.status, row.tone,
          row.needsAttention ? 1 : 0, row.colorHex, row.monogram,
          row.symbol.map(NativeLook.name(of:)), row.icon?.path, row.trailing,
          row.indent,
          row.isExpanded ? 1 : 0, row.accessibilityLabel)
        let children = row.children
        polyvibe_sidebar_set_children(
          handle, token, children?.words, children?.action, children?.tooltip,
          children?.needsAttention == true ? 1 : 0, children?.isExpanded == true ? 1 : 0,
          NativeLook.name(of: .people),
          NativeLook.name(of: children?.isExpanded == true ? .open : .closed))
      }
    }

    /// Where a script clicks to fold the children of a line, in the coordinates of the list's widget.
    func childrenPoint(of token: String) -> (x: Double, y: Double)? {
      var (x, y) = (0.0, 0.0)
      guard polyvibe_sidebar_children_point(handle, token, &x, &y) != 0 else { return nil }
      return (x, y)
    }

    func setOrder(_ tokens: [String]) {
      Self.withCStrings(tokens) { polyvibe_sidebar_set_tokens(handle, $0, $1) }
    }

    /// Where a line is: its row, or the list when it is scrolled away.
    func anchor(of token: String) -> PopoverAnchor {
      var (x, y, width, height) = (0.0, 0.0, 0.0, 0.0)
      guard polyvibe_sidebar_row_bounds(handle, token, &x, &y, &width, &height) != 0 else {
        return PopoverAnchor(element: widget)
      }
      return PopoverAnchor(element: widget, area: (x, y, width, height))
    }

    func setSelection(_ tokens: Set<String>) {
      Self.withCStrings(Array(tokens)) { polyvibe_sidebar_set_selection(handle, $0, $1) }
    }

    func showMenu(_ entries: [SidebarMenuEntry], at place: SidebarMenuPlace) {
      let (x, y, row): (Double, Double, String?) =
        switch place {
        case .point(let x, let y): (x, y, nil)
        case .row(let token): (0, 0, token)
        }
      Self.withNative(entries) { entries in
        if let row {
          row.withCString { row in
            polyvibe_sidebar_show_menu(handle, entries.baseAddress, entries.count, x, y, row)
          }
        } else {
          polyvibe_sidebar_show_menu(handle, entries.baseAddress, entries.count, x, y, nil)
        }
      }
    }

    /// The entries as GTK's part reads them, for the time of a call.
    static func withNative(
      _ entries: [SidebarMenuEntry],
      _ body: (UnsafeBufferPointer<PolyvibeMenuEntry>) -> Void
    ) {
      let titles = entries.map { strdup($0.title) }
      defer { titles.forEach { free($0) } }
      let native = zip(entries, titles).map { entry, title in
        var kind: Int32
        var isOn: Int32 = 0
        switch entry.kind {
        case .action: kind = 0
        case .toggle(let on):
          kind = 1
          isOn = on ? 1 : 0
        case .separator: kind = 2
        case .submenuStart: kind = 3
        case .submenuEnd: kind = 4
        }
        return PolyvibeMenuEntry(
          title: UnsafePointer(title), kind: kind, enabled: entry.isEnabled ? 1 : 0, on: isOn,
          identifier: Int32(entry.identifier))
      }
      native.withUnsafeBufferPointer(body)
    }

    /// C strings for the time of a call.
    private static func withCStrings(
      _ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?, Int) -> Void
    ) {
      let copies = strings.map { strdup($0) }
      defer { copies.forEach { free($0) } }
      let pointers = copies.map { $0.map { UnsafePointer($0) } }
      pointers.withUnsafeBufferPointer { body($0.baseAddress, $0.count) }
    }
  }

  /// The list, as SwiftCrossUI places it: as large as the sidebar leaves it.
  struct SidebarListView: GtkWidgetRepresentable {
    let list: GtkSidebarList

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      list.widget
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 260, proposal.height ?? 400)
    }
  }
#endif
