import Foundation
import Testing
import VibeApplication

@testable import Polyvibe
@testable import VibePersistence

@Suite("Native desktop theme images")
struct DesktopThemeTests {
  // A complete, one-pixel PNG, with a transparent channel.
  private let picture = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  )!

  @Test func truncatedPNG() {
    #expect(throws: ThemeImageError.self) {
      try DesktopImageCodec().jpeg(Data(picture.prefix(33)), maximumSide: 256, maximumPixels: 1024)
    }
  }

  /// A PNG whose header declares 40,000 pixels a side, over a few bytes of data: refused by its
  /// size, before the decoder allocates the image.
  @Test func oversizedPNG() {
    let huge = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAnEAAAJxACAYAAABRDA4FAAAADElEQVR4nGNgoAwAAABAAAG3NHzvAAAAAElFTkSuQmCC"
    )!
    #expect(throws: ThemeImageError.tooLarge) {
      try DesktopImageCodec().jpeg(huge, maximumSide: 256, maximumPixels: 64_000_000)
    }
  }

  /// A face holding only its `name` table: family (id 1) and subfamily (id 2), in the Windows
  /// platform's UTF-16.
  private func face(family: String, subfamily: String) -> Data {
    func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xff), UInt8(value & 0xff)] }
    func long(_ value: Int) -> [UInt8] { word(value >> 16) + word(value & 0xffff) }
    let strings = [family, subfamily].map { Array($0.utf16).flatMap { word(Int($0)) } }
    var table = word(0) + word(2) + word(6 + 2 * 12)
    var offset = 0
    for (id, string) in zip([1, 2], strings) {
      table += word(3) + word(1) + word(0x409) + word(id) + word(string.count) + word(offset)
      offset += string.count
    }
    table += strings.flatMap { $0 }
    let header = long(0x0001_0000) + word(1) + word(16) + word(0) + word(0)
    let record = Array("name".utf8) + long(0) + long(12 + 16) + long(table.count)
    return Data(header + record + table)
  }

  @Test func fontNames() {
    let regular = face(family: "Lobster", subfamily: "Regular")
    #expect(GoogleThemeFonts.families(in: regular) == ["Lobster"])
    #expect(GoogleThemeFonts.isRegularFace(regular))
    #expect(!GoogleThemeFonts.isRegularFace(face(family: "Lobster", subfamily: "Italic")))
    #expect(!GoogleThemeFonts.isRegularFace(Data("not a font".utf8)))
  }

  @Test func themeImageAndRepositoryIcon() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try picture.write(to: directory.appendingPathComponent("favicon.png"))
    let codec = DesktopImageCodec()
    let store = FileThemeImageStore(
      directory: directory.appendingPathComponent("Images"), codec: codec)
    let name = try await store.keep(picture)
    let url = try #require(store.location(of: name))
    #expect(try Data(contentsOf: url).starts(with: [0xff, 0xd8]))
    let finder = FileSystemProjectIconFinder(timeLimit: .seconds(5), encodePNG: codec.projectIcon)
    let icon = try #require(await finder.icon(inFolder: directory.path))
    #expect(icon.pngData.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
  }
}
