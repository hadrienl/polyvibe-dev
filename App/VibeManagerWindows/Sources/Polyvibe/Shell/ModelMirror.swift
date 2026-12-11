#if os(Linux) || os(Windows)
  import Observation
  import SwiftCrossUI

  /// A value read from the application's models, which are Swift's `@Observable`, kept where
  /// SwiftCrossUI's views observe it (#493).
  ///
  /// SwiftCrossUI follows its own observable objects, and a polyfill of Observation of its own: it
  /// does not see a change to an `AppModel` property. The mirror reads the value under Swift's
  /// observation tracking, reads it again on the main actor after each change, and publishes it only
  /// when it differs — so that a view lays out again for what it shows, and for nothing else
  /// (the proof measured what an update costs, #491).
  final class ModelMirror<Value: Equatable>: SwiftCrossUI.ObservableObject, @unchecked Sendable {
    @SwiftCrossUI.Published private(set) var value: Value
    private let read: @MainActor () -> Value

    @MainActor
    init(_ read: @escaping @MainActor () -> Value) {
      self.read = read
      value = read()
      track()
    }

    @MainActor
    private func track() {
      let next = Observation.withObservationTracking {
        read()
      } onChange: { [weak self] in
        // Called as the change begins: the new value is read once it is made.
        Task { @MainActor in self?.track() }
      }
      if next != value { value = next }
    }
  }
#endif
