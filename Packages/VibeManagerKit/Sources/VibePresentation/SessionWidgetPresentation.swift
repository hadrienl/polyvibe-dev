import Foundation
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
///
/// `open` for the notes', the aside's and the devices' presentations, in `VibeUI` (#492): what
/// they override, `toggle` and `selectionChanged`, is public with it. Its initialiser is the
/// package's.
@MainActor
@Observable
open class SessionWidgetPresentation {
  /// One opening of the widget. A fresh identity each time, so that a window closing late — its
  /// delegate called after its replacement opened — cannot put the replacement away.
  package struct Request: Equatable {
    package let id = UUID()
    package let sessionID: SessionID
    package let placement: SessionWidgetPlacement
    /// Whether the window takes the keyboard. A panel following the selection does not: the user
    /// is choosing a session, not writing.
    package var activates = true
  }

  /// What is on screen, if anything.
  package private(set) var active: Request? {
    didSet {
      guard active != oldValue else { return }
      isPanelKey = false
      if let oldValue { putAway?(oldValue.sessionID) }
      changed?()
    }
  }

  /// The session whose widget just left the screen, or changed placement.
  @ObservationIgnored package var putAway: ((SessionID) -> Void)?
  /// AppKit closes the previous presentation and opens the next one, synchronously. Set by
  /// `SessionWidgetPanelController`, which owns both windows.
  @ObservationIgnored package var changed: (() -> Void)?
  /// The toolbar button's view, under which the popover opens. `nil` while the button is out of
  /// the toolbar: the popover then opens once it is back. An `NSView` on the Mac: `VibeUI` reads
  /// it as one (`anchor`).
  @ObservationIgnored package weak var anchorView: AnyObject?
  /// The popover's header, from which the widget is pulled off. `nil` out of a popover. An
  /// `NSView` on the Mac (`header`).
  @ObservationIgnored package weak var headerView: AnyObject?
  /// The button is being held to pull its widget off: its press does nothing.
  @ObservationIgnored package private(set) var ignoresPress = false
  @ObservationIgnored private var release: Task<Void, Never>?
  /// Whether the panel holds the keyboard, as its window says: a second Edit Notes hands it
  /// back.
  @ObservationIgnored package var isPanelKey = false
  /// Gives the keyboard back to the workspace window, for the panel's editor to let go of it. Set
  /// by the panel's controller, which knows the windows.
  @ObservationIgnored package var returnFromPanel: (() -> Void)?
  /// Gives the keyboard to the panel already open. Set by its controller.
  @ObservationIgnored package var focusPanel: (() -> Void)?
  /// Whether the button's press ends the click that just closed the popover: it then does
  /// nothing. Asked of the popover by `SessionWidgetPanelController`.
  @ObservationIgnored package var pressEndsClosingClick: () -> Bool = { false }

  private let readPlacement: @MainActor () -> SessionWidgetPlacement
  private let keepPlacement: @MainActor (SessionWidgetPlacement) -> Void

  private let readSize: @MainActor () -> SessionWidgetSize
  private let keepSize: @MainActor (SessionWidgetSize) -> Void

  package init(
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
  package var popoverSize: CGSize {
    let size = readSize()
    return CGSize(width: size.width, height: size.height)
  }

  package func keepPopoverSize(_ size: CGSize) {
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
  package func show(for sessionID: SessionID, placement: SessionWidgetPlacement? = nil) {
    if let placement { keepPlacement(placement) }
    let mode = placement ?? self.placement
    guard active?.sessionID != sessionID || active?.placement != mode else { return }
    active = Request(sessionID: sessionID, placement: mode)
  }

  /// The toolbar's button: puts this session's widget away, or shows them in place of anything
  /// else.
  open func toggle(for sessionID: SessionID) {
    // The click that closed the popover, now acting on the button: the widget stays away.
    if pressEndsClosingClick() { return }
    if active?.sessionID == sessionID { dismiss() } else { show(for: sessionID) }
  }

  /// The widget is being pulled off.
  package func tearing() {
    release?.cancel()
    ignoresPress = true
  }

  /// Let go: the press's own end, when it is over the button, comes just after.
  package func tornOff() {
    release = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      self?.ignoresPress = false
    }
  }

  /// Puts the widget away. With `requestID`, only if that opening is still the one on screen.
  package func dismiss(_ requestID: UUID? = nil) {
    guard requestID == nil || active?.id == requestID else { return }
    active = nil
  }

  /// Closed by a click elsewhere, Escape, ⌘W, or another session.
  package func popoverClosed() {
    if isPopoverShown { dismiss() }
  }

  /// Closed by its own button or ⌘W: the widget goes back under its toolbar button, where it opens
  /// next. With `requestID`, only if that opening is still the one on screen.
  package func panelClosed(_ requestID: UUID? = nil) {
    guard isPanelShown, requestID == nil || active?.id == requestID else { return }
    keepPlacement(.popover)
    dismiss()
  }

  /// Another session on screen: the popover closes over what it was showing; the floating
  /// window is replaced by the new session's, or closes without a session.
  open func selectionChanged(to sessionID: SessionID?) {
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
