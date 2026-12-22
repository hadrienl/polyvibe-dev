import Foundation

/// What an absolute path is on the platform the application runs on (#490).
///
/// The Mac and Linux write `/Users/me/project`; Windows writes `C:\Users\me\project`, `C:/…`, or a
/// share, `\\server\share\project`. `C:folder`, relative to that drive's current folder, and
/// `\folder`, relative to the current drive, are not absolute: an application started from a menu
/// has no current folder of the user's. On the Mac this is `hasPrefix("/")`, as it always was.
public enum LocalPath {
  /// Whether `path` names a place from the root, as this platform writes one.
  public static func isAbsolute(_ path: String) -> Bool {
    #if os(Windows)
      isAbsoluteOnWindows(path)
    #else
      path.hasPrefix("/")
    #endif
  }

  /// A drive and its root (`C:\`, `C:/`) or a network share (`\\server\share`).
  public static func isAbsoluteOnWindows(_ path: String) -> Bool {
    let scalars = Array(path.unicodeScalars.prefix(3))
    if scalars.count == 3, scalars[0].isASCII, scalars[0].properties.isAlphabetic,
      scalars[1] == ":", scalars[2] == "\\" || scalars[2] == "/"
    {
      return true
    }
    return (path.hasPrefix(#"\\"#) || path.hasPrefix("//")) && path.count > 2
  }

  /// Whether `path` starts from the user's home, `~` or `~/…`; on Windows `~\…` too.
  public static func isHomeRelative(_ path: String) -> Bool {
    #if os(Windows)
      if path.hasPrefix(#"~\"#) { return true }
    #endif
    return path == "~" || path.hasPrefix("~/")
  }

  /// The last part of a path, as this platform cuts one: the folder's name. A path that is a root
  /// — `/`, `C:\` — is its own name.
  public static func name(of path: String) -> String {
    #if os(Windows)
      nameOnWindows(path)
    #else
      (path as NSString).lastPathComponent
    #endif
  }

  public static func nameOnWindows(_ path: String) -> String {
    path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
  }
}
