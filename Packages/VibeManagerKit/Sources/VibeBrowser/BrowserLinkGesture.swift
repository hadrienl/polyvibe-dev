import Foundation
import VibeApplication

/// How the user opens a link of a page in a new tab (#186): ⌘-click and the middle button in front
/// — the list of tabs would hide one opened behind (#536) — ⇧⌘-click in the background. What an
/// agent does is never read this way.
public enum BrowserLinkGesture {
  /// The keys held with a click. `.command` is the key that opens a link in a new tab: ⌘ on the
  /// Mac, Ctrl on Windows and Linux.
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
      self.rawValue = rawValue
    }

    public static let command = Modifiers(rawValue: 1 << 0)
    public static let shift = Modifiers(rawValue: 1 << 1)
    public static let option = Modifiers(rawValue: 1 << 2)
    public static let control = Modifiers(rawValue: 1 << 3)
  }

  enum Decision: Equatable {
    case sameTab
    case newTab(activate: Bool)
  }

  public enum Button: Hashable, Sendable {
    case primary
    case middle
    case other
  }

  static func decide(
    modifiers: Modifiers, button: Button, isLink: Bool, isAgentDriven: Bool
  ) -> Decision {
    guard isLink, !isAgentDriven else { return .sameTab }
    if button == .middle { return .newTab(activate: true) }
    guard modifiers.contains(.command) else { return .sameTab }
    return .newTab(activate: !modifiers.contains(.shift))
  }

  /// An address of this Mac opens from a page of this Mac only: from a site, WebKit refuses to
  /// follow a link to a file, and a new tab must not be the way around it.
  static func mayOpen(_ target: URL, from page: URL?) -> Bool {
    !target.isFileURL || page?.isFileURL == true
  }
}

/// The user's last press in a page, for an engine that hears it from the system (#506): what tells
/// a link the user followed from a click the page's script made, as `SessionWebView` does on the
/// Mac (#289).
public struct BrowserPress: Sendable {
  private var last: (time: ContinuousClock.Instant, modifiers: BrowserLinkGesture.Modifiers)?

  public init() {
    // No press yet.
  }

  public mutating func note(
    modifiers: BrowserLinkGesture.Modifiers, at time: ContinuousClock.Instant = .now
  ) {
    last = (time, modifiers)
  }

  /// The press allows nothing more: one press, one question.
  public mutating func spend() {
    last = nil
  }

  /// Whether the user pressed something less than a second ago, whatever the keys.
  public var isRecent: Bool {
    last.map { $0.time.duration(to: .now) < .seconds(1) } ?? false
  }

  /// Whether what a page asks with these keys follows a press of less than a second ago.
  public func allows(
    _ modifiers: BrowserLinkGesture.Modifiers, at time: ContinuousClock.Instant = .now
  ) -> Bool {
    guard let last, last.time.duration(to: time) < .seconds(1) else { return false }
    return last.modifiers == modifiers
  }
}
