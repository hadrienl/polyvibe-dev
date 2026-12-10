import AppKit
import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

extension TerminalPaneModel {
  /// A pane as the Mac shows it (#492): a refused link beeps.
  public convenience init(
    terminalID: TerminalID,
    supervisor: any TerminalSupervisor,
    spec: TerminalSpec?,
    viewportTimeout: Duration = .milliseconds(500)
  ) {
    self.init(
      terminalID: terminalID, supervisor: supervisor, spec: spec,
      viewportTimeout: viewportTimeout, refuseLink: { NSSound.beep() })
  }

  /// The pane of a session's agent.
  public convenience init(
    sessionID: SessionID,
    supervisor: any TerminalSupervisor,
    spec: TerminalSpec?,
    viewportTimeout: Duration = .milliseconds(500)
  ) {
    self.init(
      terminalID: sessionID.agentTerminal, supervisor: supervisor, spec: spec,
      viewportTimeout: viewportTimeout)
  }

  /// Where a terminal's link goes when nothing else is told of it: the default browser, or the mail
  /// application, and nothing that is neither a page nor a mail address.
  public static func openOutside(_ url: URL) {
    openOutside(url, refused: { NSSound.beep() })
  }
}

extension TerminalScreenReading {
  /// A screen read back by SwiftTerm, as the Mac's terminal draws it.
  package static let swiftTerm = TerminalScreenReading(
    screen: { TerminalText.screen(replaying: $0, size: $1, waitingOnFrame: $2) },
    screens: { TerminalText.screens(replaying: $0, size: $1, waitingOnFrame: $2) },
    lastLines: { TerminalText.lastLines(of: $0, count: $1) },
    follower: { TerminalScreenFollower() })
}

extension TerminalScreenFollower: TerminalScreenFollowing {}
