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
