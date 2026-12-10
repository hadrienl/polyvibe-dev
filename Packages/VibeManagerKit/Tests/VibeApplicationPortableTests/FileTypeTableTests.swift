import Foundation
import Testing

@testable import VibeApplication

/// The table that stands for UniformTypeIdentifiers on Windows and Linux (#484), through the
/// decisions that read it. On the Mac the same expectations hold UTType's answers to the table;
/// elsewhere they exercise the table itself.
@Suite("The table of file types")
struct FileTypeTableTests {
  @Test(
    "A file is joined, opened, previewed and shown as its row says",
    arguments: FileTypeTable.extensions)
  func row(pathExtension: String) throws {
    let entry = try #require(FileTypeTable.entry(forExtension: pathExtension))
    let folder = try Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("file.\(pathExtension)")
    try Data("x".utf8).write(to: file)

    #expect(MessageAttachment.kind(forExtension: pathExtension) == entry.kind)
    #expect(LinkRouting.isPageFile(file) == entry.isPage)
    #expect(AttachmentOpening.canOpen(file) == (entry.isDocument && !entry.launches))
    #if canImport(UniformTypeIdentifiers)
      // What only Windows or Linux would run is plain data to the Mac.
      let launches = entry.launches && !entry.launchesOutsideMacOnly
    #else
      let launches = entry.launches
    #endif
    #expect(AttachmentOpening.canPreview(file) == !launches)
  }

  @Test("A media type reads as its row says", arguments: FileTypeTable.mediaTypes)
  func mediaType(_ mediaType: String) {
    #expect(
      MessageAttachment.kind(forMediaType: mediaType) == FileTypeTable.kind(forMediaType: mediaType)
    )
  }

  @Test("An extension the table does not list is data")
  func unknownExtension() throws {
    #expect(FileTypeTable.entry(forExtension: "vibe-unknown") == nil)
    #expect(MessageAttachment.kind(forExtension: "vibe-unknown") == .other)
    #expect(MessageAttachment.kind(forExtension: "") == .other)
    let folder = try Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("notes.vibe-unknown")
    try Data("x".utf8).write(to: file)
    #if os(Windows)
      // Windows runs by extension: what the table does not list is not let through.
      #expect(!AttachmentOpening.canPreview(file))
    #else
      #expect(AttachmentOpening.canPreview(file))
    #endif
    #expect(!AttachmentOpening.canOpen(file))
  }

  #if os(Windows)
    @Test("A name ending in a dot is not what it seems: Windows drops the dot")
    func trailingDot() throws {
      let folder = try Self.temporaryFolder()
      defer { try? FileManager.default.removeItem(at: folder) }
      try Data("x".utf8).write(to: folder.appendingPathComponent("notes.txt"))
      #expect(AttachmentOpening.canPreview(folder.appendingPathComponent("notes.txt")))
      #expect(!AttachmentOpening.canPreview(folder.appendingPathComponent("notes.txt.")))
      #expect(!AttachmentOpening.canOpen(folder.appendingPathComponent("notes.txt ")))
    }
  #endif

  #if !canImport(AppKit)
    @Test(
      "A page on another machine is not opened: on Windows it is a network share",
      arguments: [
        "file://attacker/share/page.html", "file:////attacker/share/page.html",
        "file://192.0.2.1/share/page.pdf",
      ])
    func remotePage(address: String) throws {
      let url = try #require(URL(string: address))
      #expect(!LinkRouting.isPage(url))
      #expect(ExternalOpening.plan(for: url) == nil)
    }

    @Test("A page on this machine still is one")
    func localPage() throws {
      let url = try #require(URL(string: "file://localhost/nowhere-\(UUID().uuidString).html"))
      #expect(LinkRouting.isPage(url))
    }
  #endif

  @Test("Case does not matter")
  func caseIgnored() {
    #expect(FileTypeTable.entry(forExtension: "PNG") == FileTypeTable.entry(forExtension: "png"))
    #expect(FileTypeTable.kind(forMediaType: "Image/PNG") == .image)
  }

  @Test("A folder named like a page is not one")
  func folder() throws {
    let folder = try Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let page = folder.appendingPathComponent("index.html")
    try FileManager.default.createDirectory(at: page, withIntermediateDirectories: false)
    #expect(!LinkRouting.isPage(page))
    #expect(!AttachmentOpening.canPreview(page))
  }

  #if !os(Windows)
    // Windows lets only an administrator or a developer make a symbolic link.
    @Test("A link named like a page is judged by the file it leads to")
    func link() throws {
      let folder = try Self.temporaryFolder()
      defer { try? FileManager.default.removeItem(at: folder) }
      let script = folder.appendingPathComponent("run.sh")
      try Data("echo".utf8).write(to: script)
      let link = folder.appendingPathComponent("index.html")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
      #expect(!LinkRouting.isPage(link))
      #expect(!AttachmentOpening.canOpen(link))
      let nowhere = folder.appendingPathComponent("gone.html")
      try FileManager.default.createSymbolicLink(
        at: nowhere, withDestinationURL: folder.appendingPathComponent("missing.html"))
      #expect(!LinkRouting.isPage(nowhere))
      #expect(LinkRouting.isPage(folder.appendingPathComponent("not-yet.html")))
    }

    @Test("An executable file is never previewed, whatever its name")
    func executable() throws {
      let folder = try Self.temporaryFolder()
      defer { try? FileManager.default.removeItem(at: folder) }
      let program = folder.appendingPathComponent("tool")
      try Data("#!/bin/sh\n".utf8).write(to: program)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
      #expect(!AttachmentOpening.canPreview(program))
      #expect(!AttachmentOpening.canOpen(program))
    }
  #endif

  private static func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileTypeTableTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }
}
