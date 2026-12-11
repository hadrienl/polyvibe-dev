#if os(Windows)
  import SwiftCrossUI
  import UWP
  import WindowsFoundation
  import VibeDesktopComposition
  import WinUI
  import WinUIBackend

  /// The menu bar of the window on Windows (#493), under its title bar as in Notepad or Paint:
  /// WinUI's own `MenuBar`, built from `DesktopMenus` and built again when what it shows changes.
  ///
  /// The shortcuts are the menu bar's keyboard accelerators, not its items': the menu bar is always
  /// in the window, a closed menu's items are not, and an accelerator of an element in the window
  /// applies to the whole window. Each item shows its shortcut beside it.
  struct ShellMenuBar: WinUIElementRepresentable {
    let menus: ShellMenus

    func makeWinUIElement(context _: Context) -> WinUI.MenuBar {
      let bar = WinUI.MenuBar()
      // The shortcut is written in the items; a tooltip on the bar would repeat it.
      bar.keyboardAcceleratorPlacementMode = .hidden
      menus.render { [menus] items in Self.build(bar, items, menus: menus) }
      return bar
    }

    func updateWinUIElement(_: WinUI.MenuBar, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement: WinUI.MenuBar, context _: Context
    ) -> ViewSize {
      // As wide as the window, as high as WinUI lays its menu bar out.
      let allocation = WindowsFoundation.Size(width: .infinity, height: .infinity)
      try? winUIElement.measure(allocation)
      return ViewSize(proposal.width ?? 640, Double(max(winUIElement.desiredSize.height, 32)))
    }

    @MainActor
    private static func build(_ bar: WinUI.MenuBar, _ items: [DesktopMenuItem], menus: ShellMenus) {
      bar.items.clear()
      bar.keyboardAccelerators.clear()
      for menu in items {
        let barItem = WinUI.MenuBarItem()
        barItem.title = menu.title
        for child in menu.children {
          barItem.items.append(element(child, bar: bar, menus: menus))
        }
        bar.items.append(barItem)
      }
    }

    @MainActor
    private static func element(
      _ item: DesktopMenuItem, bar: WinUI.MenuBar, menus: ShellMenus
    ) -> WinUI.MenuFlyoutItemBase {
      switch item.kind {
      case .separator:
        return WinUI.MenuFlyoutSeparator()
      case .submenu(let children):
        let submenu = WinUI.MenuFlyoutSubItem()
        submenu.text = item.title
        submenu.isEnabled = item.isEnabled
        for child in children {
          submenu.items.append(element(child, bar: bar, menus: menus))
        }
        return submenu
      case .action, .toggle:
        let element: WinUI.MenuFlyoutItem
        if case .toggle(let isOn) = item.kind {
          let toggle = WinUI.ToggleMenuFlyoutItem()
          toggle.isChecked = isOn
          element = toggle
        } else {
          element = WinUI.MenuFlyoutItem()
        }
        element.text = item.title
        element.isEnabled = item.isEnabled
        let id = item.id
        element.click.addHandler { _, _ in
          MainActor.assumeIsolated { menus.perform(id) }
        }
        if let shortcut = item.shortcut {
          element.keyboardAcceleratorTextOverride = shortcut.description
          if item.isEnabled, let accelerator = accelerator(shortcut) {
            accelerator.invoked.addHandler { _, arguments in
              arguments?.handled = true
              MainActor.assumeIsolated { menus.perform(id) }
            }
            bar.keyboardAccelerators.append(accelerator)
            // `Ctrl+=` also as `Ctrl++` on the numeric keypad, as Windows' applications zoom.
            if shortcut.key == .character("="),
              let keypad = Self.accelerator(DesktopShortcut(.character("+"), shortcut.modifiers))
            {
              keypad.invoked.addHandler { _, arguments in
                arguments?.handled = true
                MainActor.assumeIsolated { menus.perform(id) }
              }
              bar.keyboardAccelerators.append(keypad)
            }
          }
        }
        return element
      }
    }

    /// The accelerator of a shortcut: Windows' virtual key, which is the key's place and not the
    /// character it types — `Ctrl+1` is the same key on a French keyboard.
    @MainActor
    private static func accelerator(_ shortcut: DesktopShortcut) -> WinUI.KeyboardAccelerator? {
      guard let key = virtualKey(shortcut.key) else { return nil }
      let accelerator = WinUI.KeyboardAccelerator()
      accelerator.key = key
      accelerator.modifiers = UWP.VirtualKeyModifiers(
        rawValue: numericCast(shortcut.modifiers.rawValue))
      return accelerator
    }

    private static func virtualKey(_ key: DesktopShortcut.Key) -> UWP.VirtualKey? {
      let code: Int
      switch key {
      case .character(let character):
        guard let ascii = character.asciiValue else { return nil }
        switch character {
        case "a"..."z": code = Int(ascii) - 32  // VK_A…VK_Z are the uppercase letters' codes.
        case "0"..."9": code = Int(ascii)  // VK_0…VK_9 are the digits' codes.
        case "=": code = 0xBB  // VK_OEM_PLUS, the key of `=` and `+` on a US keyboard.
        case "-": code = 0xBD  // VK_OEM_MINUS.
        case "+": code = 0x6B  // VK_ADD, the numeric keypad's.
        default: return nil
        }
      case .up: code = 0x26
      case .down: code = 0x28
      case .left: code = 0x25
      case .right: code = 0x27
      case .pageUp: code = 0x21
      case .pageDown: code = 0x22
      case .tab: code = 0x09
      case .function(let number): code = 0x70 + number - 1  // VK_F1 is 0x70.
      }
      return UWP.VirtualKey(rawValue: numericCast(code))
    }
  }
#endif
