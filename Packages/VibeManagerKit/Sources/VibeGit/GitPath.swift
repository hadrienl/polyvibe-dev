import Foundation

/// A path as Git prints it, read back as the system writes it (#486).
///
/// Git for Windows prints `C:/Users/me/repo/.git`, with forward slashes; Windows and the rest of
/// the application write backslashes. Elsewhere Git's spelling is already the system's.
enum GitPath {
  static func native(_ path: String) -> String {
    #if os(Windows)
      return path.replacingOccurrences(of: "/", with: "\\")
    #else
      return path
    #endif
  }
}
