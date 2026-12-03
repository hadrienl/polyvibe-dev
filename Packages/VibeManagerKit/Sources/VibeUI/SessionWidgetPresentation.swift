import AppKit
import Observation
import VibeApplication
import VibeDomain

/// Where a widget of the session is on screen — its notes (#578), its aside (#677): under its
/// toolbar button, in a floating window, or nowhere.
///
/// One presentation at a time, for one session: `active` says which session's widget is shown and
/// how. Opening the other placement, or another session's widget, replaces it — the window or the
/// popover that showed the previous one closes before the next opens. Each window is built for one
/// session and never retargeted: when the floating window follows the selection, a new window,
/// the next session's, replaces the previous one.
///
/// The placement — popover or panel — is the user's and is kept in the layout; whether either is
/// open is not, and a relaunch opens neither.
@MainActor
@Observable
public class SessionWidgetPresentation {
  /// One opening of the widget. A fresh identity each time, so that a window closing late — its
  /// delegate called after its replacement opened — cannot put the replacement away.
  struct Request: Equatable {
    let id = UUID()
    let sessionID: SessionID
    let placement: SessionWidgetPlacement
    /// Whether the window takes the keyboard. A panel following the selection does not: the user
    /// is choosing a session, not writing.
    var activates = true
  }

  /// What is on screen, if anything.
  private(set) var active: Request? {
    didSet {
      guard active != oldValue else { return }
      isPanelKey = false
      if let oldValue { putAway?(oldValue.sessionID) }
      changed?()
    }
  }

  /// The session whose widget just left the screen, or changed placement.
  @ObservationIgnored var putAway: ((SessionID) -> Void)?
  /// AppKit closes the previous presentation and opens the next one, synchronously. Set by
  /// `SessionWidgetPanelController`, which owns both windows.
  @ObservationIgnored var changed: (() -> Void)?
  /// The toolbar button's view, under which the popover opens. `nil` while the button is out of
  /// the toolbar: the popover then opens once it is back.
  @ObservationIgnored weak var anchor: NSView?
  /// The popover's header, from which the widget is pulled off. `nil` out of a popover.
  @ObservationIgnored weak var header: NSView?
  /// The button is being held to pull its widget off: its press does nothing.
  @ObservationIgnored private(set) var ignoresPress = false
  @ObservationIgnored private var release: Task<Void, Never>?
  /// Whether the panel holds the keyboard, as its window says: a second Edit Notes hands it
  /// back.
  @ObservationIgnored var isPanelKey = false
  /// Gives the keyboard back to the workspace window, for the panel's editor to let go of it. Set
  /// by the panel's controller, which knows the windows.
  @ObservationIgnored var returnFromPanel: (() -> Void)?
  /// Gives the keyboard to the panel already open. Set by its controller.
  @ObservationIgnored var focusPanel: (() -> Void)?
  /// Whether the button's press ends the click that just closed the popover: it then does
  /// nothing. Asked of the popover by `SessionWidgetPanelController`.
  @ObservationIgnored var pressEndsClosingClick: () -> Bool = { false }

  private let readPlacement: @MainActor () -> SessionWidgetPlacement
  private let keepPlacement: @MainActor (SessionWidgetPlacement) -> Void

  private let readSize: @MainActor () -> SessionWidgetSize
  private let keepSize: @MainActor (SessionWidgetSize) -> Void

  init(
    placement: @escaping @MainActor () -> SessionWidgetPlacement,
    keep: @escaping @MainActor (SessionWidgetPlacement) -> Void,
    size: @escaping @MainActor () -> SessionWidgetSize,
    keepSize: @escaping @MainActor (SessionWidgetSize) -> Void
  ) {
    readPlacement = placement
    keepPlacement = keep
    readSize = size
    self.keepSize = keepSize
  }

  /// The size the user keeps the popover at.
  var popoverSize: CGSize {
    let size = readSize()
    return CGSize(width: size.width, height: size.height)
  }

  func keepPopoverSize(_ size: CGSize) {
    keepSize(SessionWidgetSize(width: size.width, height: size.height))
  }

  /// Where the user keeps the widget.
  public var placement: SessionWidgetPlacement { readPlacement() }
  public var isPopoverShown: Bool { active?.placement == .popover }
  public var isPanelShown: Bool { active?.placement == .panel }
  /// Whether the widget is on screen, in whichever placement.
  public var isShown: Bool { active != nil }

  /// Shows a session's widget — where the user keeps them, or in `placement`, which becomes where
  /// they are kept from now on. Whatever showed one before is replaced.
  func show(for sessionID: SessionID, placement: SessionWidgetPlacement? = nil) {
    if let placement { keepPlacement(placement) }
    let mode = placement ?? self.placement
    guard active?.sessionID != sessionID || active?.placement != mode else { return }
    active = Request(sessionID: sessionID, placement: mode)
  }

  /// The toolbar's button: puts this session's widget away, or shows them in place of anything
  /// else.
  func toggle(for sessionID: SessionID) {
    // The click that closed the popover, now acting on the button: the widget stays away.
    if pressEndsClosingClick() { return }
    if active?.sessionID == sessionID { dismiss() } else { show(for: sessionID) }
  }

  /// The widget is being pulled off.
  func tearing() {
    release?.cancel()
    ignoresPress = true
  }

  /// Let go: the press's own end, when it is over the button, comes just after.
  func tornOff() {
    release = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      self?.ignoresPress = false
    }
  }

  /// Puts the widget away. With `requestID`, only if that opening is still the one on screen.
  func dismiss(_ requestID: UUID? = nil) {
    guard requestID == nil || active?.id == requestID else { return }
    active = nil
  }

  /// Closed by a click elsewhere, Escape, ⌘W, or another session.
  func popoverClosed() {
    if isPopoverShown { dismiss() }
  }

  /// Closed by its own button or ⌘W: the widget goes back under its toolbar button, where it opens
  /// next. With `requestID`, only if that opening is still the one on screen.
  func panelClosed(_ requestID: UUID? = nil) {
    guard isPanelShown, requestID == nil || active?.id == requestID else { return }
    keepPlacement(.popover)
    dismiss()
  }

  /// Another session on screen: the popover closes over what it was showing; the floating
  /// window is replaced by the new session's, or closes without a session.
  func selectionChanged(to sessionID: SessionID?) {
    switch active?.placement {
    case .popover: dismiss()
    case .panel:
      guard let sessionID else { return dismiss() }
      guard active?.sessionID != sessionID else { return }
      active = Request(sessionID: sessionID, placement: .panel, activates: isPanelKey)
    case nil: break
    }
  }
}
