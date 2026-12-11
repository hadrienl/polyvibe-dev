#if os(Windows)
  /// On Windows the second launch brings this window forward itself (`SingleInstance`): nothing to
  /// observe here.
  @MainActor
  enum WindowActivation {
    static func presentOnActivation(
      of _: NativeWindow, _: @escaping @MainActor () -> Void
    ) {}
  }
#endif
