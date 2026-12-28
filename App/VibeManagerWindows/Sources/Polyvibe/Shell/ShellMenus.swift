#if os(Linux) || os(Windows)
  import VibeApplication
  import VibeDesktopComposition

  /// The menus of the window, read from the model as `DesktopMenus` writes them, and handed to the
  /// native menu — Windows' menu bar, GNOME's main menu — at first and whenever they change.
  @MainActor
  final class ShellMenus {
    let menus: DesktopMenus
    private var watch: ModelWatch<[DesktopMenuItem]>?
    private var renderers: [String: @MainActor ([DesktopMenuItem]) -> Void] = [:]
    private var items: [DesktopMenuItem] = []

    init(menus: DesktopMenus) {
      self.menus = menus
    }

    /// Calls `renderer` with the menus now, and again each time they change. One renderer per
    /// `key`: a native menu made again replaces the one before, which is let go.
    func render(_ key: String, _ renderer: @escaping @MainActor ([DesktopMenuItem]) -> Void) {
      renderers[key] = renderer
      guard watch == nil else {
        renderer(items)
        return
      }
      watch = ModelWatch({ [menus] in menus.resolve() }) { [weak self] items in
        guard let self else { return }
        self.items = items
        self.menus.diagnostics.step("ui.menusDrawn") {
          for renderer in self.renderers.values { renderer(items) }
        }
      }
    }

    /// Whether a shortcut of the window that `matches` would run something now.
    func hasShortcut(where matches: (DesktopShortcut) -> Bool) -> Bool {
      func contains(_ items: [DesktopMenuItem]) -> Bool {
        items.contains { item in
          if case .submenu(let children) = item.kind { return contains(children) }
          guard item.isEnabled, let shortcut = item.shortcut, shortcut.scope == .window else {
            return false
          }
          return matches(shortcut)
        }
      }
      return contains(items)
    }

    /// Runs a menu item, or its shortcut: only if it was enabled when last read.
    func perform(_ id: String) {
      menus.perform(id)
    }
  }
#endif
