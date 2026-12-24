/// A notification of Windows or Linux (#508), as `DesktopRequestNotifier` asks for it.
public struct DesktopNotification: Equatable, Sendable {
  /// What the user answers with: a click on the notification, or one of its buttons.
  public enum Action: String, Sendable {
    case open
    case openSession
    case allow
    case refuse
  }

  public struct Button: Equatable, Sendable {
    public let action: Action
    public let title: String
  }

  /// Its name for the system, 16 hexadecimal digits: another with the same one takes its place.
  public let token: String
  public let title: String
  public let body: String
  public let buttons: [Button]
  /// The longest texts shown: Windows refuses a toast of more than five kilobytes, and no
  /// notification shows this much.
  static let longestTitle = 120
  static let longestBody = 400

  /// `text` within `length` characters, an ellipsis at the end of one cut.
  static func bounded(_ text: String, to length: Int) -> String {
    // A character may be many scalars long: an agent wrote this.
    let kept = String(text.unicodeScalars.prefix(length))
    return kept.unicodeScalars.count < text.unicodeScalars.count ? kept + "…" : text
  }

  /// Whether the system plays its own sound with it.
  public var playsSystemSound = false
  /// Only takes the place of one still shown, without a banner: a session renamed (#183).
  public var onlyReplaces = false
  /// A request still waits behind it: worth showing late, should the system not take it now (#839).
  public var isRequest = false
}

/// Whether the system keeps the notifications quiet now: Do Not Disturb, under its several names.
public enum DesktopQuiet: Sendable {
  case quiet
  case audible
  /// The system does not say: only it can play a sound without disturbing.
  case unknown
}

/// The notifications of the system, and the badge on the application's icon (#508): the toasts and
/// the taskbar of Windows, GNotification and the dock of Linux. Implemented by the application.
@MainActor
public protocol DesktopNotificationCenter: AnyObject {
  /// Called with a notification's token when the user answers it.
  var answered: (@MainActor (String, DesktopNotification.Action) -> Void)? { get set }
  /// Whether the system plays its default sound with a notification that asks for it.
  var playsSystemSound: Bool { get }
  /// False when the system did not take it now: its sound, left to the system, is not heard, and
  /// is not played either should the notification be shown later.
  func show(_ notification: DesktopNotification) -> Bool
  func withdraw(_ tokens: [String])
  /// The number on the application's icon; `nil` shows none.
  func setBadge(_ count: Int?)
  /// `nil` when the system does not say.
  func isAllowed() async -> Bool?
  func quiet() async -> DesktopQuiet
  /// Whether the user's session is locked now.
  func isLocked() async -> Bool
  /// The application quits: what was asked reaches the system first.
  func close()
}
