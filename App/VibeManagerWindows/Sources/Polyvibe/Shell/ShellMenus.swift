#if os(Linux) || os(Windows)
  import VibeDesktopComposition

  /// The menus of the window, read from the model as `DesktopMenus` writes them, and handed to the
  /// native menu — Windows' menu bar, GNOME's main menu — at first and whenever they change.
  @MainActor
  final class ShellMenus {
    let menus: DesktopMenus
    private var watch: ModelWatch<[DesktopMenuItem]>?
    private var renderers: [@MainActor ([DesktopMenuItem]) -> Void] = []
    private var items: [DesktopMenuItem] = []

    init(menus: DesktopMenus) {
      self.menus = menus
    }

    /// Calls `renderer` with the menus now, and again each time they change.
    func render(_ renderer: @escaping @MainActor ([DesktopMenuItem]) -> Void) {
      renderers.append(renderer)
      guard watch == nil else {
        renderer(items)
        return
      }
      watch = ModelWatch({ [menus] in menus.resolve() }) { [weak self] items in
        guard let self else { return }
        self.items = items
        for renderer in self.renderers { renderer(items) }
      }
    }

    /// Runs a menu item, or its shortcut: only if it was enabled when last read.
    func perform(_ id: String) {
      menus.perform(id)
    }
  }
#endif
