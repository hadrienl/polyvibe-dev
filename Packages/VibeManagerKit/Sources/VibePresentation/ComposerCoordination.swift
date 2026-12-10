import Foundation

/// Whether a session coordinates sessions of its own, as its composer offers it (#352).
public struct ComposerCoordination {
  public let isOn: Bool
  public let set: (Bool) -> Void
  /// Restarts an agent started without the coordination tools, resuming its conversation with
  /// them; `nil` when it has them, or is not running.
  public let restart: (() -> Void)?

  public init(isOn: Bool, set: @escaping (Bool) -> Void, restart: (() -> Void)? = nil) {
    self.isOn = isOn
    self.set = set
    self.restart = restart
  }
}
