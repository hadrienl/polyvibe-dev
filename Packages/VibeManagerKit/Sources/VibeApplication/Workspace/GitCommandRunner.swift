import Foundation

#if os(Windows)
  import WinSDK
#endif

/// What one `git` invocation answered.
public struct GitCommandResult: Hashable, Sendable {
  public let exitCode: Int32
  public let output: Data
  public let errorOutput: String

  public init(exitCode: Int32, output: Data = Data(), errorOutput: String = "") {
    self.exitCode = exitCode
    self.output = output
    self.errorOutput = errorOutput
  }

  public init(exitCode: Int32, text: String, errorOutput: String = "") {
    self.init(exitCode: exitCode, output: Data(text.utf8), errorOutput: errorOutput)
  }

  public var succeeded: Bool { exitCode == 0 }

  /// The standard output as text, with the final newline Git always prints removed.
  public var text: String {
    var text = String(decoding: output, as: UTF8.self)
    while text.hasSuffix("\n") { text.removeLast() }
    return text
  }
}

/// Why `git` itself could not be run — as opposed to a command it ran and refused.
public enum GitUnavailable: Error, Hashable, Sendable, LocalizedError {
  case notInstalled
  /// `/usr/bin/git` is the Xcode stub, and the developer tools it would forward to are absent.
  case commandLineToolsMissing
  case failedToStart(String)

  public var errorDescription: String? {
    switch self {
    case .notInstalled:
      #if os(macOS)
        return String(localized: "Git is not installed on this Mac.", bundle: .module)
      #else
        // Windows and Linux (#486): the same sentence, about a computer that is not a Mac.
        return String(localized: "Git is not installed on this computer.", bundle: .module)
      #endif
    case .commandLineToolsMissing:
      return String(
        localized: "Git needs the Command Line Tools, which are not installed.", bundle: .module)
    case .failedToStart(let reason):
      return String(localized: "Git could not be started: \(reason)", bundle: .module)
    }
  }
}

/// `git`, seen as a port.
///
/// The arguments are an array and never a command line: no path is ever turned back into shell
/// text on its way to Git, so a folder called `l'API (v2)` needs no quoting at all.
public protocol GitCommandRunner: Sendable {
  /// Runs `git` with `arguments`, from `directory`.
  ///
  /// A command Git ran and refused is a result with a non-zero status; only a Git that could not
  /// be run at all throws, and it throws `GitUnavailable`.
  func run(_ arguments: [String], in directory: String) async throws -> GitCommandResult
}

/// A path compared the way the file system does: through its symbolic links.
///
/// Worktrees, temporary folders and a folder designated through a link all reach the same place by
/// different spellings — `/var` and `/private/var` on every Mac — and comparing the spellings would
/// file a repository under the wrong folder.
///
/// On Windows (#486) the spellings differ otherwise: Git writes `C:/Users/me/repo` where the system
/// writes `C:\Users\me\repo`, and the temporary folder is named in short 8.3 names
/// (`C:\Users\RUNNER~1`). A path there is made absolute, written with backslashes, and given its
/// long names, through its deepest ancestor that exists.
public enum CanonicalPath {
  public static func of(_ path: String) -> String {
    #if os(Windows)
      return windows(path)
    #else
      return resolvingLinks(path)
    #endif
  }

  private static func resolvingLinks(_ path: String) -> String {
    var url = URL(fileURLWithPath: path).standardizedFileURL
    var remainder: [String] = []
    // A path that no longer exists is resolved through its deepest ancestor that does: that is
    // where a link would be.
    while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
      remainder.insert(url.lastPathComponent, at: 0)
      url.deleteLastPathComponent()
    }
    var resolved = url.resolvingSymlinksInPath()
    for component in remainder {
      resolved.appendPathComponent(component)
    }
    return resolved.path
  }

  #if os(Windows)
    private static func windows(_ path: String) -> String {
      var native = path.replacingOccurrences(of: "/", with: "\\")
      // A URL's path: `/C:/Users`.
      let scalars = Array(native.unicodeScalars)
      if scalars.count >= 3, scalars[0] == "\\", scalars[2] == ":" { native.removeFirst() }
      let full = fullPath(native) ?? native
      var remainder: [String] = []
      var existing = full
      var long = longPath(existing)
      while long == nil {
        let parent = (existing as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != existing else { break }
        remainder.insert((existing as NSString).lastPathComponent, at: 0)
        existing = parent.replacingOccurrences(of: "/", with: "\\")
        long = longPath(existing)
      }
      var result = long ?? existing
      for component in remainder {
        result += result.hasSuffix("\\") ? component : "\\" + component
      }
      while result.count > 3, result.hasSuffix("\\") { result.removeLast() }
      return result
    }

    /// The absolute path, `.` and `..` resolved; nil when Windows cannot make one.
    private static func fullPath(_ path: String) -> String? {
      written(path) { source, buffer, capacity in GetFullPathNameW(source, capacity, buffer, nil) }
    }

    /// The path in long names; nil when it does not exist.
    private static func longPath(_ path: String) -> String? {
      written(path) { source, buffer, capacity in GetLongPathNameW(source, buffer, capacity) }
    }

    /// What a Win32 function writes into a buffer it says the size of, grown until it fits.
    private static func written(
      _ path: String,
      _ function: (UnsafePointer<UInt16>, UnsafeMutablePointer<UInt16>, DWORD) -> DWORD
    ) -> String? {
      path.withCString(encodedAs: UTF16.self) { source -> String? in
        var capacity = DWORD(MAX_PATH)
        while true {
          var buffer = [UInt16](repeating: 0, count: Int(capacity))
          let length = buffer.withUnsafeMutableBufferPointer { written -> DWORD in
            guard let start = written.baseAddress else { return 0 }
            return function(source, start, capacity)
          }
          guard length > 0 else { return nil }
          if length < capacity { return String(decoding: buffer[0..<Int(length)], as: UTF16.self) }
          capacity = length
        }
      }
    }
  #endif
}
