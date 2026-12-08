import Testing

@testable import VibeDomain

/// What an absolute path is on each platform (#490): the rules for Windows are pure text, checked
/// on all three.
@Suite("Local paths")
struct LocalPathTests {
  @Test(
    "A Windows path is absolute from a drive's root or a share, never relative to a drive",
    arguments: [
      (#"C:\Users\me\project"#, true), ("c:/Users/me", true), (#"D:\"#, true),
      (#"\\server\share\project"#, true), ("//server/share", true), (#"\\"#, false),
      ("C:project", false), (#"\Users\me"#, false), ("project", false), ("", false),
      ("1:\\x", false), ("/Users/me", false),
    ])
  func windowsAbsolute(path: String, absolute: Bool) {
    #expect(LocalPath.isAbsoluteOnWindows(path) == absolute)
  }

  @Test("A path is absolute, or from the home, the way this platform writes one")
  func here() {
    #if os(Windows)
      #expect(LocalPath.isAbsolute(#"C:\Users\me"#))
      #expect(!LocalPath.isAbsolute("/Users/me"))
      #expect(LocalPath.isHomeRelative(#"~\Documents"#))
    #else
      #expect(LocalPath.isAbsolute("/Users/me"))
      #expect(!LocalPath.isAbsolute(#"C:\Users\me"#))
      #expect(!LocalPath.isHomeRelative(#"~\Documents"#))
    #endif
    #expect(LocalPath.isHomeRelative("~"))
    #expect(LocalPath.isHomeRelative("~/Documents"))
    #expect(!LocalPath.isHomeRelative("~me/Documents"))
    #expect(!LocalPath.isAbsolute("relative/path"))
  }
}
