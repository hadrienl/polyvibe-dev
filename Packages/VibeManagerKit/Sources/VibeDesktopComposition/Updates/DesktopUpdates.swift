import Foundation
import VibeApplication
import VibePresentation
import VibeTerminal

/// The updates of Windows and Linux, composed (#515) once the window can ask: `AppDelegate`'s
/// `startUpdates` on the Mac.
extension DesktopEnvironment {
  /// - Parameters:
  ///   - winSparkle: WinSparkle's library, on Windows; `nil` for the AppImage's updater.
  ///   - isBusy: whether the user is in the middle of something the window alone knows of.
  /// - Returns: what the window asks before it quits, and tells once it does.
  public func startUpdates(
    questions: WindowQuestions, winSparkle: (any WinSparkleEngine)? = nil,
    variables: [String: String] = ProcessInfo.processInfo.environment,
    openURL: @escaping @MainActor (URL) -> Void, isBusy: @escaping @MainActor () -> Bool,
    quit: @escaping @MainActor () -> Void
  ) -> UpdateRelauncher {
    let package = UpdatePackage(information: Bundle.main.infoDictionary)
    let defaults = defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    let ask: @MainActor (WindowQuestion) async -> Int = { await questions.ask($0).answer }
    let failed: @MainActor (DiagnosticToken) -> Void = { [diagnostics] step in
      diagnostics.record(.lifecycle, .error, "update.failed", ["step": .token(step)])
    }
    let isPresenting: @MainActor () -> Bool = { [appModel] in
      questions.current != nil || appModel.isPresentingNewSession || isBusy()
    }

    let updater: any RelaunchingUpdater
    let start: @MainActor () -> Void
    if let winSparkle {
      // A copy on data of its own remembers apart, as its other choices do.
      let place = defaultsSuite.map { "Copies\\" + $0 } ?? "Updates"
      let windows = WinSparkleSoftwareUpdater(
        package: package, engine: winSparkle, environment: variables, defaults: defaults,
        registryPath: "Software\\Polyvibe\\" + place,
        language: LanguageMatching.best(
          for: SystemLanguages.preferred(), among: Self.winSparkleLanguages, fallback: "en"),
        ask: ask, failed: failed)
      updater = windows
      start = { windows.start() }
    } else {
      let linux = AppImageSoftwareUpdater(
        package: package, image: variables["APPIMAGE"], environment: variables,
        defaults: defaults,
        hooks: AppImageSoftwareUpdater.Hooks(
          ask: ask, isBusy: isPresenting, openURL: openURL, failed: failed))
      updater = linux
      start = { linux.start() }
    }
    appModel.updates = UpdatesModel(updater: updater)
    start()
    diagnostics.record(
      .lifecycle, updater.availability == .available ? .info : .notice, "update.availability",
      ["state": .token(Self.token(of: updater.availability))])

    return UpdateRelauncher(
      updater: updater,
      surroundings: UpdateRelauncher.Surroundings(
        situation: { [launcher, appModel] candidate in
          UpdateRelaunchSituation(
            hostedRunningCount: launcher.hostedRunningCount,
            inProcessRunningCount: launcher.inProcessRunningCount,
            quitBehavior: appModel.quitBehavior,
            isRestoring: appModel.restoration != nil,
            isPresentingModal: isPresenting(),
            currentHostProtocol: TerminalHost.protocolVersion,
            candidate: candidate)
        },
        hasSideTerminals: { [terminals] in terminals.runningTerminalCount > 0 },
        ask: ask, quit: quit,
        record: { [diagnostics, launcher] answer in
          diagnostics.record(
            .lifecycle, .notice, "update.relaunch",
            ["answer": .token(answer), "running": .count(launcher.hostedRunningCount)])
        }))
  }

  /// The application's languages that WinSparkle 0.9.4 speaks: all but Hindi, which reads English.
  private static let winSparkleLanguages: Set<String> = [
    "ar", "de", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt-BR", "ru", "tr", "uk",
    "zh-Hans", "zh-Hant",
  ]

  private static func token(of availability: UpdateAvailability) -> DiagnosticToken {
    switch availability {
    case .available: "available"
    case .unavailable(.developmentBuild): "developmentBuild"
    case .unavailable(.isolatedCopy): "isolatedCopy"
    case .unavailable(.turnedOff): "turnedOff"
    case .unavailable(.notConfigured): "notConfigured"
    case .unavailable(.failed): "failed"
    }
  }
}
