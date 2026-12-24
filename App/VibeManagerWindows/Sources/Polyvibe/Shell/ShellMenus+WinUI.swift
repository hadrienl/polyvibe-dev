#if os(Windows)
  import SwiftCrossUI
  import UWP
  import WindowsFoundation
  import VibeDesktopComposition
  import VibeTerminalScreen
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
      let state = MenuBarState(bar: bar, menus: menus)
      menus.render("winui") { items in state.build(items) }
      // A terminal gives them up rather than type them into its shell (#504).
      WindowsTerminalView.isWindowShortcut = { [menus] key, modifiers in
        menus.hasShortcut { Self.isShortcut($0, virtualKey: key, modifiers: modifiers) }
      }
      return bar
    }

    func updateWinUIElement(_: WinUI.MenuBar, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement: WinUI.MenuBar, context _: Context
    ) -> ViewSize {
      // As wide as the window, as high as WinUI lays its menu bar out: 40 points, its
      // `MenuBarHeight`, which it only answers once it has been shown. Counted lower, the window's
      // content went past its bottom until it was laid out again (#857).
      let allocation = WindowsFoundation.Size(width: .infinity, height: .infinity)
      try? winUIElement.measure(allocation)
      return ViewSize(proposal.width ?? 640, Double(max(winUIElement.desiredSize.height, 40)))
    }
  }

  /// The menu bar's items and accelerators as last built: built again when the menus change, and
  /// otherwise only enabled or checked in place — a menu the user has open stays open.
  @MainActor
  private final class MenuBarState {
    let bar: WinUI.MenuBar
    let menus: ShellMenus
    private var outline: [DesktopMenuItem]?
    private var elements: [String: WinUI.MenuFlyoutItem] = [:]
    private var submenus: [String: WinUI.MenuFlyoutSubItem] = [:]
    private var accelerators: [String: [WinUI.KeyboardAccelerator]] = [:]

    init(bar: WinUI.MenuBar, menus: ShellMenus) {
      self.bar = bar
      self.menus = menus
    }

    func build(_ items: [DesktopMenuItem]) {
      let outline = items.map(\.outline)
      if outline == self.outline {
        update(items)
        return
      }
      self.outline = outline
      elements = [:]
      submenus = [:]
      accelerators = [:]
      bar.items.clear()
      bar.keyboardAccelerators.clear()
      for menu in items {
        let barItem = WinUI.MenuBarItem()
        barItem.title = menu.title
        for child in menu.children {
          barItem.items.append(element(child))
        }
        bar.items.append(barItem)
      }
    }

    private func update(_ items: [DesktopMenuItem]) {
      for item in items {
        switch item.kind {
        case .submenu(let children):
          submenus[item.id]?.isEnabled = item.isEnabled
          update(children)
        case .action, .toggle:
          elements[item.id]?.isEnabled = item.isEnabled
          if case .toggle(let isOn) = item.kind {
            (elements[item.id] as? WinUI.ToggleMenuFlyoutItem)?.isChecked = isOn
          }
          for accelerator in accelerators[item.id] ?? [] { accelerator.isEnabled = item.isEnabled }
        case .separator:
          break
        }
      }
    }

    private func element(_ item: DesktopMenuItem) -> WinUI.MenuFlyoutItemBase {
      switch item.kind {
      case .separator:
        return WinUI.MenuFlyoutSeparator()
      case .submenu(let children):
        let submenu = WinUI.MenuFlyoutSubItem()
        submenu.text = item.title
        submenu.isEnabled = item.isEnabled
        for child in children {
          submenu.items.append(element(child))
        }
        submenus[item.id] = submenu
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
        element.click.addHandler { [menus] _, _ in
          MainActor.assumeIsolated { menus.perform(id) }
        }
        elements[id] = element
        if let shortcut = item.shortcut {
          element.keyboardAcceleratorTextOverride = shortcut.description
          // A web view's shortcut is the web view's, registered with it (#506): written only.
          if shortcut.scope == .window {
            var keys = [shortcut]
            // `Ctrl+=` also as `Ctrl++` on the numeric keypad, as Windows' applications zoom.
            if shortcut.key == .character("="), shortcut.modifiers == .control {
              keys.append(DesktopShortcut(.character("+"), shortcut.modifiers))
            }
            for key in keys {
              guard let accelerator = ShellMenuBar.accelerator(key) else { continue }
              accelerator.isEnabled = item.isEnabled
              accelerator.invoked.addHandler { [menus] _, arguments in
                arguments?.handled = true
                MainActor.assumeIsolated { menus.perform(id) }
              }
              bar.keyboardAccelerators.append(accelerator)
              accelerators[id, default: []].append(accelerator)
            }
          }
        }
        return element
      }
    }
  }

  extension ShellMenuBar {
    fileprivate static func isShortcut(
      _ shortcut: DesktopShortcut, virtualKey key: Int, modifiers: TerminalModifiers
    ) -> Bool {
      guard let code = virtualKey(shortcut.key) else { return false }
      return Int(code.rawValue) == key
        && shortcut.modifiers.contains(.control) == modifiers.contains(.control)
        && shortcut.modifiers.contains(.alt) == modifiers.contains(.alt)
        && shortcut.modifiers.contains(.shift) == modifiers.contains(.shift)
    }

    /// The accelerator of a shortcut: Windows' virtual key, which is the key's place and not the
    /// character it types — `Ctrl+1` is the same key on a French keyboard.
    @MainActor
    fileprivate static func accelerator(_ shortcut: DesktopShortcut) -> WinUI.KeyboardAccelerator? {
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
