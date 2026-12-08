#if !canImport(Darwin)
  import Foundation

  extension NSString {
    /// The path with the home folder written `~`, as Foundation answers on the Mac (#484):
    /// swift-corelibs-foundation does not have it.
    var abbreviatingWithTildeInPath: String {
      let path = String(self)
      let home = NSHomeDirectory()
      guard !home.isEmpty, home != "/" else { return path }
      if path == home { return "~" }
      #if os(Windows)
        // Windows writes either separator.
        guard path.hasPrefix(home + "/") || path.hasPrefix(home + "\\") else { return path }
      #else
        guard path.hasPrefix(home + "/") else { return path }
      #endif
      return "~" + path.dropFirst(home.count)
    }
  }
#endif
