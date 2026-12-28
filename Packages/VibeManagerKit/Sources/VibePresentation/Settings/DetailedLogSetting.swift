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
  /// The files kept of a crash while it is on (Windows); `nil` where none are.
  @ObservationIgnored public let crashFiles: CrashFiles?
  @ObservationIgnored private let changed: @MainActor (Bool) -> Void

  public struct CrashFiles {
    public let count: @MainActor () -> Int
    /// The system refused to keep any.
    public let isRefused: @MainActor () -> Bool
    public let show: @MainActor () -> Void

    public init(
      count: @escaping @MainActor () -> Int, isRefused: @escaping @MainActor () -> Bool,
      show: @escaping @MainActor () -> Void
    ) {
      self.count = count
      self.isRefused = isRefused
      self.show = show
    }
  }

  public init(
    isOn: Bool, crashFiles: CrashFiles? = nil, changed: @escaping @MainActor (Bool) -> Void
  ) {
    self.isOn = isOn
    self.crashFiles = crashFiles
    self.changed = changed
  }
}
