/// Whether the application runs on a Mac: the sentences that say “this Mac” there say “this
/// computer” elsewhere (#500). Both are compiled everywhere, so that every catalog has both.
package enum HostPlatform {
  package static var isMac: Bool {
    #if canImport(Darwin)
      true
    #else
      false
    #endif
  }

  package static var isWindows: Bool {
    #if os(Windows)
      true
    #else
      false
    #endif
  }
}
