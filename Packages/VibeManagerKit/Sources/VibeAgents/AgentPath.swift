import Foundation

#if os(Linux)
  import Glibc
#endif

/// What a path is on the platform the application runs on (#487).
///
/// The Mac and Linux write `/Users/me/project`; Windows writes `C:\Users\me\project`, or
/// `\\server\share\project`. An agent's transcript names its folders the way its platform does,
/// and a path is read as absolute only in that way: a relative one means nothing to an application
/// started from a menu, whose working directory is not the user's.
public enum AgentPath {
  /// Whether `path` names a place from the root, as this platform writes one.
  public static func isAbsolute(_ path: String) -> Bool {
    #if os(Windows)
      isAbsoluteOnWindows(path)
    #else
      path.hasPrefix("/")
    #endif
  }

  /// A drive and its root (`C:\`, `C:/`) or a network share (`\\server\share`). `C:folder`, which
  /// is relative to that drive's current folder, and `\folder`, relative to the current drive, are
  /// not.
  static func isAbsoluteOnWindows(_ path: String) -> Bool {
    let scalars = Array(path.unicodeScalars.prefix(3))
    if scalars.count == 3, scalars[0].isASCII, scalars[0].properties.isAlphabetic,
      scalars[1] == ":", scalars[2] == "\\" || scalars[2] == "/"
    {
      return true
    }
    return path.hasPrefix(#"\\"#) || path.hasPrefix("//")
  }

  /// What separates the folders of a `PATH`.
  public static var searchPathSeparator: Character {
    #if os(Windows)
      ";"
    #else
      ":"
    #endif
  }

  /// `name` in `directory`, with this platform's separator.
  public static func joined(_ directory: String, _ name: String) -> String {
    #if os(Windows)
      let separators: Set<Character> = ["\\", "/"]
      return separators.contains(directory.last ?? "\\") && !directory.isEmpty
        ? directory + name : directory + "\\" + name
    #else
      directory + "/" + name
    #endif
  }

  /// The shell a login shell is asked through, when the environment does not name one: zsh on the
  /// Mac, as macOS gives every new account; on Linux the account's own, from the user database,
  /// since a session started from a display manager does not always set `SHELL`.
  public static var defaultLoginShell: String {
    #if os(Linux)
      if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
        let path = String(cString: shell)
        if path.hasPrefix("/") { return path }
      }
      return "/bin/sh"
    #else
      "/bin/zsh"
    #endif
  }
}
