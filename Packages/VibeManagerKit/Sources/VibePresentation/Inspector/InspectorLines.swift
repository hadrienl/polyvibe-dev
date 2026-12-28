import Foundation
import VibeApplication
import VibeDomain

/// What a line of a popover asks for when it is pressed.
public enum InspectorCommand: Hashable, Sendable {
  /// Unfolds or folds a section, by its identifier.
  case toggle(String)
  case copyNotes
  case retryNotes
  case revealNotes
  case retryTickets
  /// An account's page of its provider, and its sign-in, by its identifier (#920).
  case openUsagePage(String)
  case signIn(String)
  case cancelSignIn(String)
  case keepAccount(String)
}

/// A line of the usage popovers of Windows and Linux (#498), with its words ready: their native
/// widgets draw it, and decide nothing.
public struct InspectorLine: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case heading(String)
    /// A label and its value, the value on the trailing edge; under its label when both are too
    /// long to share a line (`isStacked(in:)`).
    case value(label: String, value: String)
    case caption(String)
    /// A share, from 0 to 1.
    case gauge(Double)
    case separator
    case button(String, InspectorCommand)
    /// An address to open, drawn as one.
    case link(String, InspectorCommand)
    /// An account at the head of its quota (#920): its agent's icon, by the Mac's name, its name,
    /// its plan, and what it cost on the trailing edge.
    case account(String, symbolName: String, plan: String?, value: String)
    /// A section that unfolds, with what it sums up.
    case disclosure(String, summary: String?, isExpanded: Bool, InspectorCommand)
  }

  /// The colour of a line, after its words: never the only thing that says it.
  public enum Tone: Equatable, Sendable {
    case primary
    case secondary
    /// Far from its limit.
    case good
    /// A figure that could not be counted.
    case warning
    /// Nearly full, or spent.
    case critical
  }

  public var kind: Kind
  public var tone: Tone
  /// How far the line is from the leading edge, in steps.
  public var indent: Int
  /// The explanation, on hover.
  public var help: String?
  /// What a screen reader says, when it differs from what is shown.
  public var spoken: String?

  package init(
    _ kind: Kind, tone: Tone = .primary, indent: Int = 0, help: String? = nil,
    spoken: String? = nil
  ) {
    self.kind = kind
    self.tone = tone
    self.indent = indent
    self.help = help
    self.spoken = spoken
  }

  public var isAccount: Bool {
    if case .account = kind { true } else { false }
  }

  /// Whether the value goes under its label: both on one line would wrap each other to shreds in
  /// a popover that narrow, in points.
  public func isStacked(in width: Int) -> Bool {
    guard case .value(let label, let value) = kind else { return false }
    return label.count + value.count + indent * 2 > 42 * width / Self.width
  }

  /// The width of the popovers that show lines, in points: the Mac's.
  public static let width = 320
  /// The width of the accounts' quotas (#920): the Mac's too.
  public static let quotasWidth = 380
  /// The tallest they grow before they scroll.
  public static let maximumHeight = 560

  /// As tall as the screen allows, so that every account shows without scrolling when it can: the
  /// Mac's list, with its title and its total.
  public static func quotasHeight(onScreen height: Int?) -> Int { max(460, (height ?? 800) - 160) }

  static func value(
    _ label: LocalizedStringResource, _ value: String, tone: Tone = .primary, indent: Int = 0,
    help: String? = nil, spoken: String? = nil
  ) -> InspectorLine {
    let label = String(localized: label)
    return InspectorLine(
      .value(label: label, value: value), tone: tone, indent: indent, help: help,
      spoken: spoken.map { "\(label), \($0)" })
  }

  static func caption(_ text: String, tone: Tone = .secondary, indent: Int = 0) -> InspectorLine {
    InspectorLine(.caption(text), tone: tone, indent: indent)
  }
}

/// An entry of the status bar's menus.
public struct InspectorMenuItem: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Read, not pressed.
    case text
    case separator
    /// A level of reasoning effort; `nil` for the agent's own.
    case effort(String?, isOn: Bool)
    /// An agent and its model to switch to; `nil` opens the switch with nothing chosen yet.
    case switchAgent(AgentTarget?)
    case submenu([InspectorMenuItem])
  }

  public let title: String
  public let kind: Kind

  init(_ title: String, _ kind: Kind) {
    self.title = title
    self.kind = kind
  }

  static let separator = InspectorMenuItem("", .separator)
}

/// The bar under a session, as a value its views draw: its agent, its effort, its usage.
public struct InspectorStatusBar: Equatable, Sendable {
  public struct Menu: Equatable, Sendable {
    public var title: String
    /// What a narrow bar shows: “Opus 5.5” for “Claude Code · Opus 5.5”, “High” for “Effort: High”.
    public var shortTitle: String
    public var help: String
    public var items: [InspectorMenuItem]
    public var isEnabled: Bool
  }

  public struct Usage: Equatable, Sendable {
    /// “◑ 55 % · $4.82”.
    public var title: String
    /// “◑ 55 %”, for a narrow bar.
    public var titleWithoutCost: String
    /// “◑”, for a narrower one; as `titleWithoutCost` when the window is unknown.
    public var gauge: String
    /// The whole value, on hover.
    public var help: String
    /// The whole value, for a screen reader.
    public var spoken: String
  }

  public let sessionID: SessionID
  public var agent: Menu
  /// `nil` for an agent whose effort is not changed from here.
  public var effort: Menu?
  /// `nil` when usage is not composed.
  public var usage: Usage?
  /// The agent's process, in words, unless it runs: the bar is then its buttons alone (#575).
  public var state: String?
  /// What stops the agent, or starts it again.
  public var process: Process

  public struct Process: Equatable, Sendable {
    public enum Command: Equatable, Sendable {
      /// The session's own Close, which asks first when its agent is at work (#238).
      case close
      case restart
    }

    public var command: Command
    public var title: String
    public var isEnabled: Bool
  }
}
