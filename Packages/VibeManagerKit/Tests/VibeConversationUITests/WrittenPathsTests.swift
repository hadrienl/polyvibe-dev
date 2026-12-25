import AppKit
import Foundation
import Testing

@testable import VibeConversationUI
@testable import VibeMarkdown

@Suite("The paths written in a message")
@MainActor
struct WrittenPathsTests {
  private let links = ConversationLinks(
    workingDirectory: URL(fileURLWithPath: "/work/project", isDirectory: true),
    open: { _, _ in }, hasWebView: { false })

  /// The linked texts of a one-paragraph message, and the files they lead to.
  private func linked(_ markdown: String) -> [[String]] {
    guard case .paragraph(let runs) = MarkdownDocument.blocks(from: markdown).first else {
      Issue.record("Expected a paragraph")
      return []
    }
    return runs.compactMap { run in
      run.link.map { [run.text, links.localFile(for: $0)?.path ?? $0.absoluteString] }
    }
  }

  @Test(
    "Inline code that is a path is a link to it",
    arguments: [
      ("/Users/me/s/559/video-play/demo-voix.mp4", "/Users/me/s/559/video-play/demo-voix.mp4"),
      ("/Users/me/My Project/100% été.txt", "/Users/me/My Project/100% été.txt"),
      ("/Users/me/My Project/src", "/Users/me/My Project/src"),
      ("/Users/me/Invoice - May.pdf", "/Users/me/Invoice - May.pdf"),
      ("/Users/me/routes/$postId.tsx", "/Users/me/routes/$postId.tsx"),
      ("app/routes/$postId.tsx", "/work/project/app/routes/$postId.tsx"),
      ("/Users/me/a%20b.txt", "/Users/me/a%20b.txt"),
      ("/Users/me/App.swift:12-20", "/Users/me/App.swift"),
      ("Sources/App/Main.swift:12", "/work/project/Sources/App/Main.swift"),
      (".github/workflows/ci.yml", "/work/project/.github/workflows/ci.yml"),
      ("../other/README.md", "/work/other/README.md"),
      ("~/Library/Logs/a.log", NSHomeDirectory() + "/Library/Logs/a.log"),
    ])
  func inlineCode(written: String, file: String) {
    #expect(linked("Voici : `\(written)`") == [[written, file]])
  }

  @Test(
    "What only looks like a path stays text",
    arguments: [
      "/code-review", "/api/v1/users.json", "/users/me/a.txt", "and/or", "github.com/o/r.git",
      "feat/v1.0", "Sources/*.swift", "/tmp", "let a = b / c.d", "$HOME/tmp/a.txt",
      "s3://bucket/tmp/a.txt", "/tmp/build-*/out.txt", "/tmp/<id>/a.txt", "/tmp/$USER/a.txt",
      "/tmp/{a,b}.txt", "/tmp/file?.txt",
    ])
  func notPaths(text: String) {
    #expect(linked("`\(text)`").isEmpty)
    #expect(linked("See \(text) there").isEmpty)
  }

  @Test("A path in a sentence leaves its punctuation, and the rest of the text, alone")
  func prose() {
    #expect(
      linked("Saved (/Users/me/my_demo_file.mp4), and /Users/me/a(1).txt.")
        == [
          ["/Users/me/my_demo_file.mp4", "/Users/me/my_demo_file.mp4"],
          ["/Users/me/a(1).txt", "/Users/me/a(1).txt"],
        ])
    let text = "See https://example.com/tmp/a.txt, then /Users/me/b.txt: done."
    #expect(
      linked(text) == [
        ["https://example.com/tmp/a.txt", "https://example.com/tmp/a.txt"],
        ["/Users/me/b.txt", "/Users/me/b.txt"],
      ])
    #expect(MarkdownDocument.plainText(from: text) == text)
  }

  @Test("The parser's dashes and apostrophes are not the path's")
  func typography() {
    #expect(
      linked("Saved in /Users/me/-app--claude/it's.jsonl now").map { $0[1] }
        == ["/Users/me/-app--claude/it's.jsonl"])
  }

  @Test("A path Markdown cut with an emphasis is not linked to its folder")
  func cutByEmphasis() {
    #expect(linked("Edited /Users/me/pkg/__init__.py today").isEmpty)
    #expect(linked("**/Users/me/a.txt** done") == [["/Users/me/a.txt", "/Users/me/a.txt"]])
    #expect(linked("See /Users/me/a.txt *now*") == [["/Users/me/a.txt", "/Users/me/a.txt"]])
  }

  @Test("A question about a path still links it")
  func question() {
    #expect(linked("Is it /Users/me/a.txt?") == [["/Users/me/a.txt", "/Users/me/a.txt"]])
  }

  @Test("In a command, only the path is a link")
  func command() {
    #expect(
      linked("`/usr/bin/python3 script.py`") == [["/usr/bin/python3", "/usr/bin/python3"]])
    #expect(
      linked("`/Users/me/a.swift:12: error: no`") == [
        ["/Users/me/a.swift:12", "/Users/me/a.swift"]
      ])
    #expect(
      linked("`open -R /Users/me/a.txt --now`") == [["/Users/me/a.txt", "/Users/me/a.txt"]])
  }

  @Test("A launcher written as it is gets no Run button")
  func launcher() {
    let blocks = MarkdownDocument.blocks(from: "`/Users/me/test.command`")
    guard case .paragraph(let runs) = blocks.first else {
      Issue.record("Expected a paragraph")
      return
    }
    #expect(runs.first?.link != nil)
    #expect(runs.first?.commandPath == nil)
  }

  @Test("In a code block, a line that is only a path is a link")
  func codeBlock() {
    let code = "é\n/Users/me/a.txt\ncat /Users/me/b.txt\n/Users/me/c is gone\n/usr/bin/node d.js\n"
    let text = MarkdownProse.code(code, language: nil, theme: .systemDark, size: 12)
    var found: [String] = []
    text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) {
      value, range, _ in
      if value != nil { found.append((text.string as NSString).substring(with: range)) }
    }
    #expect(found == ["/Users/me/a.txt"])
  }

  @Test("A file is revealed; gone, its folder is; with no folder, nothing")
  func reveal() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("a.txt")
    #expect(LocalReveal(file) == .folder(file.deletingLastPathComponent()))
    try Data().write(to: file)
    #expect(LocalReveal(file) == .file(file))
    #expect(LocalReveal(folder.appendingPathComponent("gone/a.txt")) == nil)
  }

  @Test("Copying a local link gives the path, not its percent-encoded form")
  func copied() throws {
    let local = try #require(URL(string: "/Users/me/My%20Project/a.txt"))
    #expect(LinkPasteboard.text(of: local) == "/Users/me/My Project/a.txt")
    let web = try #require(URL(string: "https://example.com/a%20b"))
    #expect(LinkPasteboard.text(of: web) == "https://example.com/a%20b")
  }
}
