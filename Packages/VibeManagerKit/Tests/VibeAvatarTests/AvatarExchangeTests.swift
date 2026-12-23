import Foundation
import Testing
import VibeApplication

@testable import VibeAvatar

/// An avatar's archive goes from any system to any other (#510): each imports what the others
/// exported. The archives of Windows and Linux were written by this very suite on them; the
/// application's own avatar was made on a Mac.
@Suite("Avatars exchanged between the Mac, Windows and Linux")
struct AvatarExchangeTests {
  let processor = AvatarImageProcessor()

  /// The avatar every system draws alike and exports: transparent, so that no background is in
  /// question.
  static func drawn() throws -> AvatarSpriteSet {
    let sheet = try drawnSheet(columns: 5, rows: 2, transparent: true)
    return AvatarSpriteSet(
      manifest: AvatarManifest(
        name: "Échange 日本", source: .generated, provider: "codex",
        description: "un haricot bleu — 青い豆", createdAt: Date(timeIntervalSince1970: 1_797_000_000)),
      sprites: try SpriteSheetProcessor.sprites(
        fromSheet: sheet, expressions: AvatarExpression.allCases),
      sheet: sheet)
  }

  static var system: String {
    #if os(Windows)
      "windows"
    #elseif os(Linux)
      "linux"
    #else
      "mac"
    #endif
  }

  @Test("What this system exports is kept for the others, when asked")
  func export() throws {
    let data = try processor.archive(Self.drawn())
    #expect(try processor.avatar(fromArchive: data).avatar.isComplete)
    guard let folder = ProcessInfo.processInfo.environment["VIBE_AVATAR_EXPORT"] else { return }
    let url = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try data.write(to: url.appendingPathComponent("avatar-\(Self.system).zip"))
  }

  @Test(
    "An archive exported by Windows, by Linux, is imported here", arguments: ["windows", "linux"])
  func imports(from system: String) throws {
    let (avatar, ignored) = try processor.avatar(
      fromArchive: fixture("avatar-\(system).zip"))
    #expect(ignored == 0)
    #expect(avatar.isComplete)
    #expect(avatar.sheet != nil)
    #expect(avatar.manifest.name == "Échange 日本")
    #expect(avatar.manifest.description == "un haricot bleu — 青い豆")
    #expect(avatar.manifest.source == .imported)
    // The same drawing, whichever system cut it: the character is where this one puts it.
    let expected = try Self.drawn()
    for expression in AvatarExpression.allCases {
      let theirs = try ImageCodec.decode(#require(avatar.sprites[expression]))
      let ours = try ImageCodec.decode(#require(expected.sprites[expression]))
      let theirBox = try #require(SpriteSheetProcessor.measure(theirs).content)
      let ourBox = try #require(SpriteSheetProcessor.measure(ours).content)
      #expect(abs(theirBox.x - ourBox.x) <= 1 && abs(theirBox.y - ourBox.y) <= 1)
      #expect(abs(theirBox.height - ourBox.height) <= 2)
      let centre = theirs.offset(256, 256)
      #expect(Array(theirs.pixels[centre..<(centre + 4)]) == [40, 120, 220, 255])
    }
  }
}
