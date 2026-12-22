import Foundation
import VibeApplication
import VibeDomain

/// A session's drawer of side terminals (#43) as the native views of Windows and Linux draw it
/// (#504): a value, read again when the drawer changes, without words — those are the views'.
public struct DrawerSnapshot: Equatable {
  public struct Tab: Equatable, Identifiable {
    public enum State: Equatable {
      case waiting
      case runningCommand
      /// Its shell ended by itself, with an error or a signal: Restart, or Close.
      case ended(TerminalPaneModel.Status)
    }

    public let id: TerminalID
    public let title: String
    /// What renaming starts from.
    public let editableName: String
    public let state: State
    /// What it has to say while nobody is looking at it.
    public let news: DrawerAttention
    public let failure: TerminalPaneModel.Failure?
    /// Its shell is not there yet.
    public let isStarting: Bool
  }

  public let sessionID: SessionID
  /// Shown, with at least a tab.
  public let isShown: Bool
  /// The height the user gave it, before `height(in:)` fits it to the window.
  public let height: Double
  public let tabs: [Tab]
  public let activeID: TerminalID?
  /// How many tabs it has, those written down and not rebuilt yet included.
  public let count: Int
  public let canAddTerminal: Bool
  /// What its button says of the terminals nobody is looking at, and the title of the one it names.
  public let attention: DrawerAttention
  public let notice: String?

  public var activeTab: Tab? { tabs.first { $0.id == activeID } }

  @MainActor
  public init(_ drawer: SessionTerminalDrawer) {
    sessionID = drawer.sessionID
    isShown = drawer.isVisible && !drawer.terminals.isEmpty
    height = drawer.height
    tabs = drawer.terminals.map { terminal in
      let isSeen = drawer.isSeen(terminal)
      return Tab(
        id: terminal.id, title: terminal.title,
        editableName: terminal.customTitle ?? terminal.title,
        state: terminal.exitStatus.map(Tab.State.ended)
          ?? (terminal.isRunningCommand ? .runningCommand : .waiting),
        news: isSeen
          ? .none : terminal.hasUnseenExit ? .ended : terminal.hasUnseenOutput ? .output : .none,
        failure: terminal.pane.failure,
        isStarting: terminal.pane.status == .starting && terminal.pane.session == nil)
    }
    activeID = drawer.activeTerminalID
    count = drawer.terminalCount
    canAddTerminal = drawer.canAddTerminal
    attention = drawer.attention
    notice = drawer.noticeTerminal?.title
  }

  /// What the session keeps of the height above its drawer.
  package static let sessionMinimumHeight = 160.0

  /// The drawer's height in `total` points shared with its session, as the Mac's window fits it:
  /// seven tenths at most, and never less than its smallest.
  public func height(in total: Double) -> Double {
    let lower = SessionTerminalsDocument.heightRange.lowerBound
    let upper = max(lower, min(total * 0.7, total - Self.sessionMinimumHeight))
    return min(max(height, lower), upper)
  }

  /// A title short enough for a tab, cut in its middle: a command's end says as much as its start.
  public static func tabTitle(_ title: String, limit: Int = 28) -> String {
    guard title.count > limit, limit > 2 else { return title }
    let kept = limit - 1
    return title.prefix((kept + 1) / 2) + "…" + title.suffix(kept / 2)
  }
}
