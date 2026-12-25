import Foundation
import VibeApplication

/// What the updates ask and say in the window (#515). Before a relaunch, the Mac's own sentences.
enum UpdateWording {
  /// A question before a relaunch, and what each of its answers does to the agents: an answer that is
  /// not there is Later.
  struct Relaunching {
    let question: WindowQuestion
    let keepsAgentsRunning: [Int: Bool]
  }

  static func relaunching(
    _ question: UpdateRelaunchDecision.Question, installing version: String, hasSideTerminals: Bool
  ) -> Relaunching {
    let later = String(localized: "Later", bundle: .module)
    let stopAll = String(localized: "Stop All and Install", bundle: .module)
    switch question {
    case .keepOrStop(let running, let inProcess):
      var message = [
        running == 1
          ? String(
            localized: """
              An agent is running. It can keep working during the update, and you will find it as it \
              is after the relaunch.
              """, bundle: .module)
          : String(
            localized: """
              Agents are running in \(running) sessions. They can keep working during the update, \
              and you will find them as they are after the relaunch.
              """, bundle: .module)
      ]
      if hasSideTerminals {
        message.append(
          String(
            localized:
              "Their side terminals follow them: left running with them, or stopped with them.",
            bundle: .module))
      }
      if inProcess > 0 {
        message.append(
          String(
            localized: "\(inProcess) other agents run inside Polyvibe and will stop either way.",
            bundle: .module))
      }
      return Relaunching(
        question: WindowQuestion(
          id: "update-relaunch",
          title: String(
            localized: "Install Polyvibe \(version) and relaunch?", bundle: .module,
            comment: "The version about to be installed."),
          message: message.joined(separator: "\n\n"),
          answers: [
            String(localized: "Keep Running and Install", bundle: .module), stopAll, later,
          ],
          // The Mac's default: it loses nothing.
          defaultAnswer: 0, cancelAnswer: 2),
        keepsAgentsRunning: [0: true, 1: false])
    case .mustStop(let running):
      return Relaunching(
        question: WindowQuestion(
          id: "update-stop",
          title: String(
            localized: "Polyvibe \(version) can't take back the running agents.", bundle: .module,
            comment: "The version about to be installed."),
          message: String(
            localized: """
              The \(running) running agents will be stopped, then resumed after the relaunch where \
              their conversation left off. The turn in progress is lost.
              """, bundle: .module),
          answers: [stopAll, later]),
        keepsAgentsRunning: [0: false])
    }
  }

  /// A download that ended while the user did something else, and no agent to ask about.
  static func confirming(_ version: String) -> WindowQuestion {
    WindowQuestion(
      id: "update-ready",
      title: String(
        localized: "Install Polyvibe \(version) and relaunch?", bundle: .module,
        comment: "The version about to be installed."),
      message: "",
      answers: [
        String(localized: "Install and Relaunch", bundle: .module),
        String(localized: "Later", bundle: .module),
      ],
      // It comes up while the user types: Return must not close the window.
      defaultAnswer: 1, cancelAnswer: 1)
  }

  /// Quitting with a version put off that cannot take the running agents back.
  static func quitting(installing version: String) -> WindowQuestion {
    WindowQuestion(
      id: "update-quit",
      title: String(
        localized: "Polyvibe \(version) will be installed as Polyvibe quits.", bundle: .module,
        comment: "The version about to be installed."),
      message: String(
        localized: """
          It can't take back the running agents: they will be stopped, then resumed at the next \
          launch where their conversation left off. The turn in progress is lost.
          """, bundle: .module),
      answers: [
        String(localized: "Stop All and Quit", bundle: .module), QuestionWording.cancel,
      ])
  }

  // MARK: - Without a window of the updater's own: Linux

  /// The answers of `found`, in their order.
  enum Found: Int {
    case install
    case skip
    case later
  }

  static func found(
    _ item: UpdateFeed.Item, current: String, isInstalled: Bool, askedByUser: Bool
  ) -> WindowQuestion {
    var message = String(
      localized: "You have version \(current).", bundle: .module,
      comment: "Under the question that offers a newer version.")
    if let notes = item.notes.map(shortened), !notes.isEmpty { message += "\n\n" + notes }
    return WindowQuestion(
      id: "update-found",
      title: String(
        localized: "Polyvibe \(item.version) is available.", bundle: .module,
        comment: "A newer version."),
      message: message,
      answers: [
        isInstalled
          ? String(localized: "Download and Install", bundle: .module)
          : String(localized: "Open Download Page", bundle: .module),
        String(localized: "Skip This Version", bundle: .module),
        String(localized: "Later", bundle: .module),
      ],
      // Found by itself, it comes up while the user types: Return must not install it.
      defaultAnswer: askedByUser ? Found.install.rawValue : Found.later.rawValue,
      cancelAnswer: Found.later.rawValue)
  }

  /// A dialog has room for the first lines: the release's page has them all.
  static func shortened(_ notes: String) -> String {
    let lines = notes.split(separator: "\n", omittingEmptySubsequences: false).prefix(12)
    let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    let shown = text.count > 600 ? String(text.prefix(600)) : text
    let whole = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    return shown.count < whole.count ? shown + "…" : shown
  }

  static func upToDate(_ version: String) -> WindowQuestion {
    notice(
      "update-none", String(localized: "Polyvibe is up to date.", bundle: .module),
      String(localized: "Version \(version) is the newest one.", bundle: .module))
  }

  static var checkFailed: WindowQuestion {
    notice(
      "update-check", String(localized: "Updates could not be checked.", bundle: .module), tryAgain)
  }

  static func downloadFailed(_ version: String) -> WindowQuestion {
    notice(
      "update-download",
      String(localized: "Polyvibe \(version) could not be downloaded.", bundle: .module), tryAgain)
  }

  static var refused: WindowQuestion {
    notice(
      "update-refused", String(localized: "The update was refused.", bundle: .module),
      String(
        localized: """
          What was downloaded is not what its maintainer signed. Nothing was installed. Try again \
          later, or download it from GitHub.
          """, bundle: .module))
  }

  static func notInstalled(_ version: String) -> WindowQuestion {
    notice(
      "update-install",
      String(localized: "Polyvibe \(version) could not be installed.", bundle: .module),
      String(
        localized: """
          Nothing was changed. Check that there is room left on the disk, and that you can write in \
          the folder of the AppImage.
          """, bundle: .module))
  }

  /// Said at the next launch: Polyvibe was closed already.
  static func installerNotStarted(_ version: String) -> WindowQuestion {
    notice(
      "update-installer",
      String(localized: "Polyvibe \(version) could not be installed.", bundle: .module),
      String(
        localized: """
          Windows did not start its installer: an antivirus or a rule of this computer may have \
          stopped it. Nothing was changed. Try again, or download it from GitHub.
          """, bundle: .module))
  }

  /// Said at the next launch: the installer ran in silence, and this version is still here.
  static func installerStopped(_ version: String) -> WindowQuestion {
    notice(
      "update-stopped",
      String(localized: "Polyvibe \(version) could not be installed.", bundle: .module),
      String(
        localized: """
          Its installer stopped before the end. Nothing was changed. Download it from GitHub and open \
          it: it will say why.
          """, bundle: .module))
  }

  private static var tryAgain: String {
    String(localized: "Check your connection, then try again.", bundle: .module)
  }

  private static func notice(_ id: String, _ title: String, _ message: String) -> WindowQuestion {
    WindowQuestion(id: id, title: title, message: message, answers: [QuestionWording.ok])
  }
}
