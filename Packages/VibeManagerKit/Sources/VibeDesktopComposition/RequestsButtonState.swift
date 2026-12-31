import VibePresentation

/// The button that says requests wait while the sidebar that holds them is folded (#922), at the
/// start of Windows' title bar and of GNOME's header bar, as the Mac's toolbar has it.
public struct RequestsButtonState: Equatable, Sendable {
  /// How many sessions' requests wait out of sight; none, and there is no button.
  public let count: Int

  @MainActor
  public init(_ model: AppModel) {
    count = model.layout.columns.isSidebarVisible ? 0 : model.pendingRequestCount
  }

  public var isShown: Bool { count > 0 }

  /// The button's words, its name and its tooltip.
  public var title: String { isShown ? RequestWording.pending(count) : "" }
}
