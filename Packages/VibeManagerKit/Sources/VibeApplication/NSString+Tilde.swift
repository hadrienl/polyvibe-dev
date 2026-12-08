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
      guard path.hasPrefix(home + "/") else { return path }
      return "~" + path.dropFirst(home.count)
    }
  }
#endif
