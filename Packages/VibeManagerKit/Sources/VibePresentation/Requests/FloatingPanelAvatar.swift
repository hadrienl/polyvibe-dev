import Foundation
import Observation
import VibeApplication

/// The avatar of the floating panel on Windows and Linux (#510): what happens to the requests,
/// told to its animation as the Mac's view tells it (#41). Nothing runs while the panel is hidden.
@MainActor
public final class FloatingPanelAvatar {
  /// What its reactions are read from.
  public struct State: Equatable {
    let requests: [AgentRequestID]
    let current: AgentRequestID?
    let isCollapsed: Bool
    let answering: Set<AgentRequestID>
    let outcome: UUID?

    @MainActor
    public init(_ app: AppModel, panel: FloatingRequestPanelModel) {
      requests = panel.requests.map(\.id)
      current = panel.current?.id
      isCollapsed = panel.isCollapsed
      answering = app.answeringRequestIDs
      outcome = app.requestOutcome?.id
    }
  }

  public let animator: AvatarAnimator
  private let app: AppModel
  private var last: State?
  private var isShown = false

  public init(app: AppModel, reducesMotion: Bool) {
    self.app = app
    animator = AvatarAnimator(reducesMotion: reducesMotion)
  }

  /// The panel as it is now: on screen or not, and what it shows.
  public func update(_ state: State, isShown: Bool) {
    let old = last
    last = state
    guard isShown else {
      if self.isShown { animator.stop() }
      self.isShown = false
      // Heard all the same, as by the Mac's view: an answer sent in the panel may only be known
      // once it is hidden. Stopped, the animation keeps its mood and runs nothing.
      if let old { for event in events(from: old, to: state) { animator.send(event) } }
      return
    }
    guard self.isShown, let old else {
      self.isShown = true
      animator.start()
      // It comes because a request waits: the avatar calls for it.
      if state.current != nil { animator.send(.requestArrived(speech: speech(in: state))) }
      return
    }
    for event in events(from: old, to: state) { animator.send(event) }
  }

  /// The user closed the panel: nothing else changed.
  public func hidden() {
    animator.stop()
    isShown = false
  }

  /// What changed, in the order the Mac's view says it.
  func events(from old: State, to new: State) -> [AvatarAnimation.Event] {
    var events: [AvatarAnimation.Event] = []
    if !Set(new.requests).subtracting(old.requests).isEmpty {
      events.append(.requestArrived(speech: speech(in: new)))
    }
    if new.current != old.current || new.isCollapsed != old.isCollapsed {
      if let speech = speech(in: new) {
        events.append(.bubbleShown(speech: speech))
      } else {
        events.append(.bubbleClosed)
      }
    }
    if !new.answering.subtracting(old.answering).isEmpty { events.append(.answerSending) }
    if new.outcome != old.outcome, let outcome = app.requestOutcome {
      events.append(
        outcome.outcome == .sent ? .answerSucceeded(next: speech(in: new)) : .answerFailed)
    }
    return events
  }

  /// What the bubble shows, read out; `nil` when it is folded or empty.
  private func speech(in state: State) -> String? {
    guard !state.isCollapsed, let current = app.floatingPanel?.current else { return nil }
    return FloatingRequestPanelModel.speech(of: current)
  }
}

/// The avatar selected in the settings, in its role: a request that arrives, speech, an answer, in
/// a loop, as in the Mac's preview.
@MainActor
public final class AvatarDemonstration {
  public let animator: AvatarAnimator
  private var loop: Task<Void, Never>?

  public init(reducesMotion: Bool) {
    animator = AvatarAnimator(reducesMotion: reducesMotion)
  }

  public func start() {
    guard loop == nil else { return }
    animator.start()
    loop = Task { [animator] in
      while !Task.isCancelled {
        animator.send(.requestArrived(speech: "Refacto API: shell command swift test"))
        try? await Task.sleep(for: .seconds(4))
        guard !Task.isCancelled else { return }
        animator.send(.answerSending)
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        animator.send(.answerSucceeded(next: nil))
        try? await Task.sleep(for: .seconds(6))
      }
    }
  }

  public func stop() {
    loop?.cancel()
    loop = nil
    animator.stop()
  }
}
