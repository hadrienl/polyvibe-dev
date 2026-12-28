import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

/// The requests of background sessions in the notifications of Windows and Linux, and on the
/// application's icon (#508): what `SystemRequestNotifier` does on the Mac, over
/// `DesktopNotificationCenter`.
///
/// A click shows the request in the palette, as on the Mac. The notification also has a button that
/// opens the session. The alert sound is played by the application, which asks the system first
/// whether it keeps quiet; the system's default sound is left to the system where it plays it.
@MainActor
public final class DesktopRequestNotifier: RequestNotifying {
  private enum Target {
    case request(AgentRequestID)
    case session(SessionID)
    /// Only brings the application forward.
    case application
  }

  private let center: any DesktopNotificationCenter
  private weak var model: AppModel?
  private let diagnostics: Diagnostics
  private let activate: @MainActor () -> Void
  /// The notifications shown and not taken away since, by token. One taken away while the system was
  /// asked must not arrive.
  private var targets: [String: Target] = [:]
  /// The one being posted: they are shown in the order they came, however long the system takes to
  /// answer for each.
  private var posting: Task<Void, Never>?
  private var isClosed = false

  init(
    model: AppModel, center: any DesktopNotificationCenter,
    activate: @escaping @MainActor () -> Void, diagnostics: Diagnostics = .disabled
  ) {
    self.diagnostics = diagnostics
    self.model = model
    self.center = center
    self.activate = activate
    center.answered = { [weak self] token, action in self?.answered(token, action) }
  }

  // MARK: - Posting

  public func post(_ notification: RequestNotification) {
    var buttons: [DesktopNotification.Button] = []
    // Allowed only when it is shown in full.
    let body = DesktopNotification.bounded(
      notification.body, to: DesktopNotification.longestBody)
    if notification.offersAllow, body == notification.body {
      buttons.append(
        .init(action: .allow, title: String(localized: "Allow", bundle: .target("VibeUI"))))
    }
    if notification.offersDeny {
      buttons.append(
        .init(action: .refuse, title: String(localized: "Refuse", bundle: .target("VibeUI"))))
    }
    buttons.append(
      .init(
        action: .openSession, title: String(localized: "Open Session", bundle: .target("VibeUI"))))
    show(
      DesktopNotification(
        token: Self.token(of: notification.id),
        title: DesktopNotification.bounded(
          notification.title, to: DesktopNotification.longestTitle), body: body,
        buttons: buttons, onlyReplaces: notification.isSilent, isRequest: true),
      for: .request(notification.id), sounds: !notification.isSilent)
  }

  /// One per session: a later outcome replaces the one still shown.
  public func postOutcome(_ notification: SessionOutcomeNotification) {
    show(
      DesktopNotification(
        token: Self.token("\(notification.sessionID.rawValue.uuidString)|outcome"),
        title: DesktopNotification.bounded(
          notification.title, to: DesktopNotification.longestTitle),
        body: DesktopNotification.bounded(
          notification.body, to: DesktopNotification.longestBody),
        buttons: [
          .init(
            action: .openSession,
            title: String(localized: "Open Session", bundle: .target("VibeUI")))
        ]),
      for: .session(notification.sessionID), sounds: true)
  }

  public func postDictationReady(notifies: Bool) {
    postReady(
      notifies: notifies, name: "dictation",
      title: String(localized: "The speech model is ready.", bundle: .target("VibeUI")),
      body: String(
        localized: "Click the microphone in the composer to dictate.", bundle: .target("VibeUI")))
  }

  public func postSpeechReady(notifies: Bool) {
    postReady(
      notifies: notifies, name: "speech",
      title: String(localized: "The voice is ready.", bundle: .target("VibeUI")),
      body: String(
        localized: "Click ▶ under an answer of the agent to hear it.", bundle: .target("VibeUI")))
  }

  /// A sound alone when the application is in front, whose window says it.
  private func postReady(notifies: Bool, name: String, title: String, body: String) {
    guard notifies else {
      model?.alertSounds?.play(.systemDefault)
      return
    }
    show(
      DesktopNotification(token: Self.token(name), title: title, body: body, buttons: []),
      for: .application, sounds: true, sound: .systemDefault)
  }

  /// Without a sound: nothing waits on the user. A click brings the application forward: the
  /// batch's report (#408) has no window here.
  public func postArchiveRun(ruleName: String, count: Int, batchID _: UUID?) {
    show(
      DesktopNotification(
        token: Self.token("archive-run|\(UUID().uuidString)"),
        title: String(localized: SettingsPage.archiveRules.title),
        body: String(
          localized: "“\(ruleName)” archived \(count) sessions.", bundle: .target("VibeUI")),
        buttons: []),
      for: .application, sounds: false)
  }

  /// The floating panel says what happened: the sound alone, unless the system keeps quiet. Where
  /// it does not say whether it does, nothing is heard rather than disturbing.
  public func postAlertSound(title _: String, body _: String) {
    Task {
      // Turned off for Polyvibe alone, the sound is still the application's to play.
      let isAllowed = await center.isAllowed() != false
      let quiet = await center.quiet()
      guard !isClosed, quiet == .audible || (!isAllowed && quiet == .unknown) else { return }
      model?.alertSounds?.playAlert()
    }
  }

  private func show(
    _ notification: DesktopNotification, for target: Target, sounds: Bool,
    sound fixed: AlertSoundChoice? = nil
  ) {
    guard !isClosed else { return }
    let token = notification.token
    targets[token] = target
    let previous = posting
    posting = Task {
      await previous?.value
      guard await center.isAllowed() != false else {
        targets[token] = nil
        return
      }
      let silence = AlertSoundChoice.none
      let sound: AlertSoundChoice =
        sounds ? fixed ?? model?.alertSounds?.inUse ?? .systemDefault : silence
      let quiet = sound == silence ? DesktopQuiet.quiet : await center.quiet()
      guard targets[token] != nil else { return }
      var shown = notification
      // Left to the system, which keeps it quiet when it must: its own sound, and the user's
      // choice too when it does not say whether it is quiet.
      let isSystems = center.playsSystemSound && (sound == .systemDefault || quiet == .unknown)
      shown.playsSystemSound = sound != silence && isSystems
      let isTaken = diagnostics.step("ui.notificationShown") { center.show(shown) }
      guard sound != silence, !isSystems || !isTaken, quiet == .audible else { return }
      if fixed != nil { model?.alertSounds?.play(sound) } else { model?.alertSounds?.playAlert() }
    }
  }

  // MARK: - Taking away

  public func remove(_ ids: [AgentRequestID]) {
    withdraw(ids.map(Self.token(of:)))
  }

  private func withdraw(_ tokens: [String]) {
    for token in tokens { targets[token] = nil }
    center.withdraw(tokens)
  }

  /// The application quits: nobody would hear a click on what is left.
  func close() {
    isClosed = true
    withdraw(Array(targets.keys))
    center.setBadge(nil)
    center.close()
  }

  public func setBadge(_ count: Int?) { center.setBadge(count) }

  public func isAuthorized() async -> Bool? { await center.isAllowed() }

  // MARK: - Answers

  private func answered(_ token: String, _ action: DesktopNotification.Action) {
    // The system takes away a notification that was answered.
    guard let model, let target = targets.removeValue(forKey: token) else {
      // One left by an earlier run: the application, at least.
      if action == .open || action == .openSession { activate() }
      return
    }
    switch (target, action) {
    case (.request(let id), .allow):
      center.withdraw([token])
      Task {
        // As on the Mac, nobody allows from the lock screen: the request waits behind it, shown.
        // One unlocked by the click itself is unlocked by now, and allows.
        guard await !center.isLocked() else {
          activate()
          model.openSession(for: id)
          return
        }
        await model.answer(.allowOnce, to: id)
      }
    case (.request(let id), .refuse):
      center.withdraw([token])
      Task { await model.answer(.deny, to: id) }
    case (.request(let id), .openSession):
      activate()
      model.openSession(for: id)
    case (.request(let id), _):
      activate()
      model.revealRequest(id)
    case (.session(let id), _):
      activate()
      model.openFromNotification(id)
    case (.application, _):
      activate()
    }
  }

  nonisolated static func token(of id: AgentRequestID) -> String {
    token("\(id.sessionID.rawValue.uuidString)|\(id.key)")
  }

  nonisolated static func token(_ name: String) -> String { DesktopEnvironment.stableHash(name) }
}
