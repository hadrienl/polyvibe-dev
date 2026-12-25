import Testing

@testable import VibeConversationDocument

/// The file an agent's link names, as the file manager is handed it on Windows and Linux (#495).
@Suite("A file link of the conversation")
struct ConversationFileLinkTests {
  @Test("A relative path is the session folder's, without the line written after it")
  func relative() {
    #expect(
      ConversationFileLink.path("Sources/App.swift:42:7", in: "/work", drivePaths: false)
        == "/work/Sources/App.swift")
    #expect(
      ConversationFileLink.path("./a/../b.swift", in: "/work/", drivePaths: false)
        == "/work/b.swift")
    #expect(ConversationFileLink.path("b.swift", in: nil, drivePaths: false) == nil)
  }

  @Test("An absolute path stays where it is, its dots resolved, never above the root")
  func absolute() {
    #expect(
      ConversationFileLink.path("/tmp//x/./App.swift:3", in: "/work", drivePaths: false)
        == "/tmp/x/App.swift")
    #expect(ConversationFileLink.path("/../../etc", in: nil, drivePaths: false) == "/etc")
  }

  @Test("What an agent writes without a link: the user's folder, a range of lines")
  func written() {
    #expect(
      ConversationFileLink.path("~/a/b.log", in: "/work", drivePaths: false, home: "/home/me")
        == "/home/me/a/b.log")
    #expect(
      ConversationFileLink.path("~/a/b.log", in: nil, drivePaths: true, home: #"C:\Users\me"#)
        == #"C:\Users\me\a\b.log"#)
    #expect(
      ConversationFileLink.path("Sources/App.swift:12-20", in: "/work", drivePaths: false)
        == "/work/Sources/App.swift")
  }

  @Test("Windows' paths: a drive, either separator, a file URL's leading slash")
  func drives() {
    #expect(
      ConversationFileLink.path(#"C:\Users\u\App.swift:12"#, in: nil, drivePaths: true)
        == #"C:\Users\u\App.swift"#)
    #expect(
      ConversationFileLink.path("/c:/Users/u/App.swift", in: nil, drivePaths: true)
        == #"C:\Users\u\App.swift"#)
    #expect(
      ConversationFileLink.path(#"Sources\App.swift"#, in: #"D:\work"#, drivePaths: true)
        == #"D:\work\Sources\App.swift"#)
    // A POSIX path names no drive: nothing to show.
    #expect(ConversationFileLink.path("/tmp/App.swift", in: nil, drivePaths: true) == nil)
  }

  @Test("A quote, which would end Explorer's argument, or a control character: no file")
  func refused() {
    for drives in [false, true] {
      #expect(
        ConversationFileLink.path(#"C:/x" C:/evil.exe"#, in: "C:/work", drivePaths: drives)
          == nil)
      #expect(ConversationFileLink.path("/a\u{1B}b", in: nil, drivePaths: drives) == nil)
      #expect(ConversationFileLink.path("a", in: "/w\"", drivePaths: drives) == nil)
    }
  }
}
