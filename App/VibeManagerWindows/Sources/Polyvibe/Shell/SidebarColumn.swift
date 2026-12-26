#if os(Linux) || os(Windows)
  import Observation
  import VibeApplication
  import VibePresentation

  struct SidebarFrame: Equatable {
    var width: Double
    var isShown: Bool
  }

  /// The sidebar's place in the window (#881): the width it is dragged to and whether it is folded,
  /// both kept with the Mac's own layout.
  @MainActor
  @Observable
  final class SidebarColumn {
    /// Narrower, its tabs and its foot are cut in most languages.
    private static let widths = 260...WorkspaceLayout.sidebarWidthRange.upperBound

    private(set) var width = Double(Look.sidebarWidth)
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var wanted = Double(Look.sidebarWidth)
    @ObservationIgnored private var isScheduled = false
    @ObservationIgnored private(set) lazy var frame = ModelMirror { [self] in
      SidebarFrame(width: width, isShown: isShown)
    }

    init(model: AppModel) { self.model = model }

    var isShown: Bool { model.layout.columns.isSidebarVisible }

    func toggle() { model.layout.setSidebarVisible(!isShown) }

    /// The width of the last launch, once the layout is read.
    func restore() { resize(to: model.layout.intent.sidebarWidth) }

    /// One layout of the window at a time, however fast the pointer goes.
    func resize(to width: Double) {
      wanted = min(max(width.rounded(), Self.widths.lowerBound), Self.widths.upperBound)
      guard !isScheduled, wanted != self.width else { return }
      isScheduled = true
      NativeHooks.afterIdle { [weak self] in
        guard let self else { return }
        self.isScheduled = false
        if self.width != self.wanted { self.width = self.wanted }
      }
    }

    func resized() { model.layout.sidebarWidthChanged(to: wanted) }
  }
#endif
