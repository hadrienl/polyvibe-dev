import Foundation
import VibeApplication

/// An updater whose version is installed by quitting: WinSparkle's on Windows, the AppImage's on
/// Linux (#515), as Sparkle's on the Mac.
@MainActor
public protocol RelaunchingUpdater: SoftwareUpdating {
  /// A version is ready to relaunch the application: what comes first is `UpdateRelauncher`'s.
  /// `isConfirmed`: the user has just asked for it. A download that ends asks nothing of itself, and
  /// may come long after.
  var relaunchGate: ((UpdateCandidate, _ isConfirmed: Bool) -> Void)? { get set }
  /// The user agreed, and the application is about to quit for it, which can still be cancelled:
  /// nothing is replaced yet. `false` when it cannot be, which the updater has said.
  func prepareInstallation() async -> Bool
  /// Put off: installed as the application quits.
  func setReadyUpdateAside()
  /// The last thing before the process ends: installs what is ready if `installing`, and opens
  /// Polyvibe again if asked.
  func applicationWillExit(installing: Bool, relaunching: Bool)
}

/// What comes between a version ready to install and the application quitting for it, as the Mac's
/// `AppDelegate` does it (#92): the same decision, the same questions, the same two roads.
@MainActor
public final class UpdateRelauncher {
  public struct Surroundings {
    /// What the application is doing now, for that version.
    public var situation: @MainActor (UpdateCandidate) -> UpdateRelaunchSituation
    public var hasSideTerminals: @MainActor () -> Bool
    /// The question's answer, by its place.
    public var ask: @MainActor (WindowQuestion) async -> Int
    public var quit: @MainActor () -> Void
    public var record: @MainActor (_ answer: DiagnosticToken) -> Void
    /// How long before an application in the middle of something is looked at again.
    public var pause: Duration

    public init(
      situation: @escaping @MainActor (UpdateCandidate) -> UpdateRelaunchSituation,
      hasSideTerminals: @escaping @MainActor () -> Bool = { false },
      ask: @escaping @MainActor (WindowQuestion) async -> Int,
      quit: @escaping @MainActor () -> Void,
      record: @escaping @MainActor (DiagnosticToken) -> Void = { _ in },
      pause: Duration = .seconds(1)
    ) {
      self.situation = situation
      self.hasSideTerminals = hasSideTerminals
      self.ask = ask
      self.quit = quit
      self.record = record
      self.pause = pause
    }
  }

  private let updater: any RelaunchingUpdater
  private let surroundings: Surroundings
  /// Being decided — waiting, or its question on screen: asked once.
  private var isDeciding = false
  /// Whether to leave the agents running, answered for the quit that follows, which asks no more.
  private var decision: Bool?
  private var relaunches = false
  /// What was ready as the quit began, and asked about: a version ready since was not.
  private var settled: UpdateCandidate?

  public init(updater: any RelaunchingUpdater, surroundings: Surroundings) {
    self.updater = updater
    self.surroundings = surroundings
    updater.relaunchGate = { [weak self] candidate, isConfirmed in
      Task { await self?.relaunch(for: candidate, isConfirmed: isConfirmed) }
    }
  }

  /// The version ready to install, if any.
  public var ready: UpdateCandidate? { updater.readyToInstall }

  /// The application begins to quit: the version it will install, which the agents left running must
  /// be able to go on with.
  public func quitBegins() -> UpdateCandidate? {
    settled = updater.readyToInstall
    return settled
  }

  func relaunch(for candidate: UpdateCandidate, isConfirmed: Bool = true) async {
    guard !isDeciding else { return }
    isDeciding = true
    defer { isDeciding = false }
    while updater.readyToInstall == candidate, updater.canOfferReadyUpdate {
      switch DecideUpdateRelaunch.decide(surroundings.situation(candidate)) {
      case .wait:
        // Looked at again without a word: nothing was said yet.
        try? await Task.sleep(for: surroundings.pause)
      case .proceed(let keeps):
        if !isConfirmed {
          let question = UpdateWording.confirming(candidate.version)
          if await surroundings.ask(question) == question.cancelAnswer {
            surroundings.record("later")
            return updater.setReadyUpdateAside()
          }
        }
        return await install(candidate, keepingAgentsRunning: keeps)
      case .ask(let question):
        let asked = UpdateWording.relaunching(
          question, installing: candidate.version,
          hasSideTerminals: surroundings.hasSideTerminals())
        let answer = await surroundings.ask(asked.question)
        guard let keeps = asked.keepsAgentsRunning[answer] else {
          surroundings.record("later")
          return updater.setReadyUpdateAside()
        }
        return await install(candidate, keepingAgentsRunning: keeps)
      }
    }
  }

  private func install(_ candidate: UpdateCandidate, keepingAgentsRunning keeps: Bool) async {
    // Given up on while the question was on screen: the answer has nothing to apply to.
    guard updater.readyToInstall == candidate, updater.canOfferReadyUpdate,
      await updater.prepareInstallation()
    else { return }
    surroundings.record(keeps ? "keepRunning" : "stopAll")
    decision = keeps
    relaunches = true
    surroundings.quit()
  }

  /// The answer already given for this quit, taken once: a quit cancelled later never leaves an old
  /// answer for the next one.
  public func takeDecision() -> Bool? {
    defer { decision = nil }
    return decision
  }

  /// The quit that installs the update was cancelled: the next one is the user's own.
  public func quitCancelled() {
    decision = nil
    relaunches = false
    settled = nil
  }

  public func applicationWillExit() {
    updater.applicationWillExit(
      installing: settled != nil && settled == updater.readyToInstall, relaunching: relaunches)
  }
}
