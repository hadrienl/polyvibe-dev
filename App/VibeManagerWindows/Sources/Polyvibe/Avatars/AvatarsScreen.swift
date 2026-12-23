#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  #if os(Windows)
    import WinSDK
    import WinUI
    import WinUIBackend
  #else
    import CGtk
    import Gtk
  #endif

  /// The page of the avatars (#510), held for `Shell`: its generations go on with the settings
  /// closed, and its preview moves only while it is on screen.
  @MainActor
  final class AvatarsScreen {
    /// What the preview draws now.
    struct Face: Equatable {
      var image: DesktopAvatarImage?
      var expression: AvatarExpression
    }

    let page: AvatarPagePresentation<DesktopAvatarImage>
    let form: ModelMirror<AvatarPageForm<DesktopAvatarImage>>
    let face: ModelMirror<Face>
    /// The window of the settings.
    weak var window: NativeWindow?
    private let demonstration = AvatarDemonstration(reducesMotion: false)
    private var isShown = false
    private var isTicking = false

    init(library: DesktopAvatarLibrary) {
      let page = AvatarPagePresentation(library: library)
      self.page = page
      form = ModelMirror { page.form }
      face = ModelMirror { [demonstration] in
        let expression = demonstration.animator.expression
        return Face(
          image: library.selectedImages[expression] ?? library.selectedImages[.neutral],
          expression: expression)
      }
    }

    func appear() {
      isShown = true
      page.appear()
      demonstration.animator.reducesMotion = SystemMotion.isReduced
      demonstration.start()
      guard !isTicking else { return }
      isTicking = true
      NativeHooks.every(milliseconds: 1_000) { [weak self] in self?.tick() ?? false }
    }

    func disappear() {
      isShown = false
      demonstration.stop()
    }

    /// The window can be closed without its page being told.
    private func tick() -> Bool {
      guard isShown else {
        isTicking = false
        return false
      }
      if isWindowVisible { demonstration.start() } else { demonstration.stop() }
      page.tick()
      return true
    }

    private var isWindowVisible: Bool {
      guard let window else { return false }
      #if os(Windows)
        return window.getHWND().map { IsWindowVisible($0) && !IsIconic($0) } ?? false
      #else
        return gtk_widget_get_mapped(window.widgetPointer) != 0
      #endif
    }

    func export(_ id: AvatarID, includingDescription: Bool) {
      ArchiveDestination.choose(over: window, named: page.archiveName(id)) { [page] url in
        guard let url else {
          page.library.exportFailed()
          return
        }
        Task { await page.export(id, includingDescription: includingDescription, to: url) }
      }
    }
  }
#endif
