#if os(Linux) || os(Windows)
  import Observation
  import SwiftCrossUI

  /// A value read from the application's models, which are Swift's `@Observable`, kept where
  /// SwiftCrossUI's views observe it (#493).
  ///
  /// On Windows and Linux SwiftCrossUI observes them too: a model read while a view is laid out has
  /// that view, and each one around it, laid out again at its next change (#887). The mirror reads
  /// the value under Swift's observation tracking, reads it again on the main actor after each
  /// change, and publishes it only when it differs — so that a view lays out again for what it
  /// shows, and for nothing else (the proof measured what an update costs, #491).
  ///
  /// Like each `ObservableObject` here, it keeps one publisher, and has no `@Published`: the
  /// `didChange` SwiftCrossUI gives by default makes a publisher each time it is read, and ties it
  /// to the object for good. A view that holds the object in a `@State` reads it each time it is
  /// made, so that each layout left a publisher behind, with its semaphore: a handle on Windows
  /// (#905).
  final class ModelMirror<Value: Equatable>: SwiftCrossUI.ObservableObject, @unchecked Sendable {
    let didChange = SwiftCrossUI.Publisher()
    private(set) var value: Value { didSet { didChange.send() } }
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

#if os(Linux) || os(Windows)
  /// A value read from the application's models, handed to `changed` at first and each time it
  /// differs: what a native element that SwiftCrossUI does not draw follows — the menus, the
  /// report of the interface proof's runs.
  @MainActor
  final class ModelWatch<Value: Equatable> {
    private let read: @MainActor () -> Value
    private let changed: @MainActor (Value) -> Void
    private var value: Value?

    init(_ read: @escaping @MainActor () -> Value, changed: @escaping @MainActor (Value) -> Void) {
      self.read = read
      self.changed = changed
      track()
    }

    private func track() {
      let next = Observation.withObservationTracking {
        read()
      } onChange: { [weak self] in
        Task { @MainActor in self?.track() }
      }
      guard next != value else { return }
      value = next
      changed(next)
    }
  }
#endif
