#if os(Linux)
  import CGtk

  /// GLib signals connected to Swift closures, with the signatures the terminal view needs —
  /// among them `key-pressed` and `scroll`, which return whether the widget used the event, and
  /// which SwiftCrossUI's wrappers declare without a result. Each closure is kept for the life of
  /// the process: the view connects once, for the widget it keeps.
  private final class SignalBox<Closure> {
    let closure: Closure
    init(_ closure: Closure) { self.closure = closure }
  }

  private func unbox<Closure>(_ data: UnsafeMutableRawPointer) -> Closure {
    Unmanaged<SignalBox<Closure>>.fromOpaque(data).takeUnretainedValue().closure
  }

  enum GtkSignals {
    private static func connect<Closure>(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ handler: GCallback, _ closure: Closure
    ) {
      let box = Unmanaged.passRetained(SignalBox(closure)).toOpaque()
      g_signal_connect_data(instance, name, handler, box, nil, GConnectFlags(rawValue: 0))
    }

    typealias Void0 = @MainActor () -> Void
    typealias IntInt = @MainActor (Int, Int) -> Void
    typealias Key = @MainActor (UInt32, UInt32, GdkModifierType) -> Bool
    typealias Text = @MainActor (String) -> Void
    typealias Press = @MainActor (Int, Double, Double) -> Void
    typealias Point = @MainActor (Double, Double) -> Void
    typealias Scroll = @MainActor (Double, Double) -> Bool

    static func onVoid(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping Void0
    ) {
      let handler: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = {
        _, data in
        guard let data else { return }
        let closure: Void0 = unbox(data)
        MainActor.assumeIsolated { closure() }
      }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }

    static func onIntInt(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping IntInt
    ) {
      let handler:
        @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, UnsafeMutableRawPointer?) -> Void =
          {
            _, first, second, data in
            guard let data else { return }
            let closure: IntInt = unbox(data)
            MainActor.assumeIsolated { closure(Int(first), Int(second)) }
          }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }

    static func onKey(_ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping Key)
    {
      let handler:
        @convention(c) (
          UnsafeMutableRawPointer?, UInt32, UInt32, GdkModifierType, UnsafeMutableRawPointer?
        ) -> gboolean = { _, keyval, keycode, state, data in
          guard let data else { return 0 }
          let closure: Key = unbox(data)
          return MainActor.assumeIsolated { closure(keyval, keycode, state) } ? 1 : 0
        }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }

    static func onText(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping Text
    ) {
      let handler:
        @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafeMutableRawPointer?)
          ->
          Void = { _, text, data in
            guard let text else { return }
            guard let data else { return }
            let closure: Text = unbox(data)
            let string = String(cString: text)
            MainActor.assumeIsolated { closure(string) }
          }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }

    static func onPress(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping Press
    ) {
      let handler:
        @convention(c) (UnsafeMutableRawPointer?, Int32, Double, Double, UnsafeMutableRawPointer?)
          ->
          Void = { _, count, x, y, data in
            guard let data else { return }
            let closure: Press = unbox(data)
            MainActor.assumeIsolated { closure(Int(count), x, y) }
          }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }

    static func onPoint(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping Point
    ) {
      let handler:
        @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void =
          {
            _, x, y, data in
            guard let data else { return }
            let closure: Point = unbox(data)
            MainActor.assumeIsolated { closure(x, y) }
          }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }

    static func onScroll(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ closure: @escaping Scroll
    ) {
      let handler:
        @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) ->
          gboolean = { _, dx, dy, data in
            guard let data else { return 0 }
            let closure: Scroll = unbox(data)
            return MainActor.assumeIsolated { closure(dx, dy) } ? 1 : 0
          }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), closure)
    }
  }
#endif
