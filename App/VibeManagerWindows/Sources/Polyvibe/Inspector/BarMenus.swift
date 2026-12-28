#if os(Linux) || os(Windows)
  import Foundation
  import VibePresentation

  #if os(Windows)
    import WinUI
  #else
    import CGtk
    import CSidebarGtk
    import Gtk
  #endif

  /// The menus of the bar under the session (#901), native ones made as they open: what is drawn
  /// while an agent works does not touch the one being read.
  @MainActor
  final class BarMenus {
    enum Name: Hashable { case agent, effort }

    /// The buttons they open from, given by SwiftCrossUI as it makes them.
    private(set) var elements: [Name: NativeElement] = [:]
    private(set) var isOpen = false
    private var closedAt = Date.distantPast
    #if os(Windows)
      private var flyout: WinUI.MenuFlyout?
    #else
      private var popover: UnsafeMutableRawPointer?
    #endif

    func register(_ element: NativeElement, as name: Name) { elements[name] = element }

    func open(
      _ name: Name, _ items: [InspectorMenuItem],
      choose: @escaping @MainActor (InspectorMenuItem.Kind) -> Void
    ) {
      // Closed by the click on its own button: it does not open again.
      guard let element = elements[name], !isOpen, Date().timeIntervalSince(closedAt) > 0.3
      else { return }
      var kinds: [InspectorMenuItem.Kind] = []
      let entries = Self.flatten(items, into: &kinds)
      isOpen = true
      show(entries, on: element) { [kinds] identifier in
        guard kinds.indices.contains(identifier) else { return }
        choose(kinds[identifier])
      }
    }

    #if os(Linux)
      /// Takes the button of a menu off the bar, or puts it back, for the proof: the bar does so
      /// when it has nothing to say of it.
      func showForProof(_ name: Name, _ isShown: Bool) {
        guard let element = elements[name] else { return }
        gtk_widget_set_visible(element.widgetPointer, isShown ? 1 : 0)
      }

      /// Whether the menu open has the keyboard, for the proof: a menu is its button's child, so the
      /// focus is then in the button, but not on it.
      var hasKeyboard: Bool {
        guard isOpen else { return false }
        return elements.values.contains {
          NativeInput.hasFocus($0) && gtk_widget_is_focus($0.widgetPointer) == 0
        }
      }
    #endif

    /// Closes the menu open, if any, nothing chosen.
    func close() {
      #if os(Windows)
        try? flyout?.hide()
      #else
        if let popover { polyvibe_menu_close(popover) }
      #endif
    }

    private func ended() {
      #if os(Linux)
        popover = nil
      #endif
      isOpen = false
      closedAt = Date()
    }

    /// An entry's identifier is its place in `kinds`.
    private static func flatten(
      _ items: [InspectorMenuItem], into kinds: inout [InspectorMenuItem.Kind]
    ) -> [SidebarMenuEntry] {
      var entries: [SidebarMenuEntry] = []
      for item in items {
        let identifier = kinds.count
        kinds.append(item.kind)
        switch item.kind {
        case .text:
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .action, isEnabled: false, identifier: identifier))
        case .switchAgent:
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .action, isEnabled: true, identifier: identifier))
        case .effort(_, let isOn):
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .toggle(isOn: isOn), isEnabled: true,
              identifier: identifier))
        case .separator:
          entries.append(
            SidebarMenuEntry(
              title: "", kind: .separator, isEnabled: true, identifier: identifier))
        case .submenu(let children):
          entries.append(
            SidebarMenuEntry(
              title: item.title, kind: .submenuStart, isEnabled: true, identifier: identifier))
          entries += flatten(children, into: &kinds)
          entries.append(
            SidebarMenuEntry(
              title: "", kind: .submenuEnd, isEnabled: true, identifier: identifier))
        }
      }
      return entries
    }

    #if os(Windows)
      private func show(
        _ entries: [SidebarMenuEntry], on element: NativeElement,
        chosen: @escaping @MainActor (Int) -> Void
      ) {
        let flyout = WinUI.MenuFlyout()
        flyout.placement = .topEdgeAlignedLeft
        var index = 0
        for item in WinUISidebarList.menuItems(entries, from: &index, chosen: chosen) {
          flyout.items.append(item)
        }
        self.flyout = flyout
        flyout.closed.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated {
            self?.flyout = nil
            self?.ended()
          }
        }
        do {
          try flyout.showAt(element)
        } catch {
          // Its button is not in a window: nothing was shown.
          self.flyout = nil
          ended()
        }
      }
    #else
      private final class Opening {
        let chosen: @MainActor (Int) -> Void
        let closed: @MainActor () -> Void
        init(
          chosen: @escaping @MainActor (Int) -> Void, closed: @escaping @MainActor () -> Void
        ) {
          self.chosen = chosen
          self.closed = closed
        }
      }

      private func show(
        _ entries: [SidebarMenuEntry], on element: NativeElement,
        chosen: @escaping @MainActor (Int) -> Void
      ) {
        let opening = Opening(chosen: chosen) { [weak self] in self?.ended() }
        // GMenu reads `_` as the mark of a mnemonic, `__` as one.
        let entries = entries.map {
          SidebarMenuEntry(
            title: $0.title.replacingOccurrences(of: "_", with: "__"), kind: $0.kind,
            isEnabled: $0.isEnabled, identifier: $0.identifier)
        }
        GtkSidebarList.withNative(entries) { native in
          popover = polyvibe_menu_show(
            UnsafeMutableRawPointer(element.widgetPointer), native.baseAddress, native.count,
            { context, identifier in
              guard let context else { return }
              let opening = Unmanaged<Opening>.fromOpaque(context).takeUnretainedValue()
              MainActor.assumeIsolated { opening.chosen(Int(identifier)) }
            },
            { context in
              guard let context else { return }
              let opening = Unmanaged<Opening>.fromOpaque(context).takeRetainedValue()
              MainActor.assumeIsolated { opening.closed() }
            },
            Unmanaged.passRetained(opening).toOpaque())
        }
      }
    #endif
  }
#endif
