import Foundation

/// The file a link of the conversation names, as the file manager is handed it (#495): resolved
/// as the Mac's `ConversationLinks.localFile` resolves it — the line and column an agent writes
/// after a path (`Sources/App.swift:42:7`) left out, `~` the user's folder, a relative path taken in
/// the session's folder — and refused when it could not be passed on safely.
///
/// An agent writes these links: a path holding a double quote would end the argument Explorer is
/// given (`/select,"…"`) and add one of its own, so it is no file to show.
public enum ConversationFileLink {
  #if os(Windows)
    public static let usesDrivePaths = true
  #else
    public static let usesDrivePaths = false
  #endif

  /// The absolute path `linked` names, in the session's `workingDirectory` when it is relative;
  /// `nil` when it names none, or one that is not safe to hand on. `drivePaths`: Windows' paths
  /// (`C:\…`, `/` and `\` alike), POSIX paths otherwise.
  public static func path(
    _ linked: String, in workingDirectory: String?, drivePaths: Bool = usesDrivePaths,
    home: String = NSHomeDirectory()
  ) -> String? {
    var path = withoutLineSuffix(linked)
    if path.hasPrefix("~/") { path = home + path.dropFirst() }
    guard !path.isEmpty, !path.contains("\""), !path.unicodeScalars.contains(where: isControl)
    else { return nil }
    if drivePaths {
      path = path.replacingOccurrences(of: "\\", with: "/")
      // A file URL's path on Windows: `/C:/…`.
      if path.hasPrefix("/"), hasDrive(path.dropFirst()) { path.removeFirst() }
    }
    if !isAbsolute(path, drivePaths: drivePaths) {
      guard var folder = workingDirectory, !folder.isEmpty,
        !folder.unicodeScalars.contains(where: isControl), !folder.contains("\"")
      else { return nil }
      if drivePaths { folder = folder.replacingOccurrences(of: "\\", with: "/") }
      guard isAbsolute(folder, drivePaths: drivePaths) else { return nil }
      path = folder + "/" + path
    }
    return standardized(path, drivePaths: drivePaths)
  }

  /// `path` without the `:line`, `:line:column` or `:line-line` written after it.
  static func withoutLineSuffix(_ path: String) -> String {
    path.replacingOccurrences(of: #":\d+(?:[:-]\d+)?$"#, with: "", options: .regularExpression)
  }

  private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control
  }

  private static func hasDrive(_ path: Substring) -> Bool {
    let characters = Array(path.prefix(3))
    return characters.count >= 2 && characters[0].isASCII && characters[0].isLetter
      && characters[1] == ":" && (characters.count == 2 || characters[2] == "/")
  }

  private static func isAbsolute(_ path: String, drivePaths: Bool) -> Bool {
    drivePaths ? hasDrive(path[...]) && path.count >= 3 : path.hasPrefix("/")
  }

  /// `.` and `..` resolved, repeated separators collapsed; the root is never left.
  private static func standardized(_ path: String, drivePaths: Bool) -> String? {
    var components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    let root: String
    if drivePaths {
      guard let drive = components.first else { return nil }
      root = drive.uppercased() + "\\"
      components.removeFirst()
    } else {
      root = "/"
    }
    var kept: [String] = []
    for component in components {
      switch component {
      case ".": continue
      case "..": if !kept.isEmpty { kept.removeLast() }
      default: kept.append(component)
      }
    }
    return root + kept.joined(separator: drivePaths ? "\\" : "/")
  }
}
