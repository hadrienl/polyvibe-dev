import Observation

/// The detailed log of Windows and Linux (#905), off until the user turns it on: Settings ›
/// Privacy. The Mac has none, whose crash reports say more.
@MainActor
@Observable
public final class DetailedLogSetting {
  public var isOn: Bool {
    didSet {
      if isOn != oldValue { changed(isOn) }
    }
  }
  @ObservationIgnored private let changed: @MainActor (Bool) -> Void

  public init(isOn: Bool, changed: @escaping @MainActor (Bool) -> Void) {
    self.isOn = isOn
    self.changed = changed
  }
}
