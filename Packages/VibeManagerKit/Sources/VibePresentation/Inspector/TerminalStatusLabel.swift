import Foundation

extension TerminalPaneModel.Status {
  /// What the terminal of a session says of its process, in words.
  public var label: String {
    switch self {
    case .starting:
      return String(localized: "Starting…", bundle: .module, comment: "A terminal's state.")
    case .running:
      return String(localized: "Running", bundle: .module, comment: "A terminal's state.")
    case .exited(let code):
      return code == 0
        ? String(localized: "Finished", bundle: .module, comment: "A terminal's state.")
        : String(
          localized: "Process failed (code \(String(code)))", bundle: .module,
          comment: "A terminal's state: its process ended with this exit status, other than 0.")
    case .terminated(let signal):
      return String(
        localized: "Process interrupted (signal \(String(signal)))", bundle: .module,
        comment: "A terminal's state: its process was killed by this signal number.")
    case .failed(let message):
      return message
    }
  }
}
