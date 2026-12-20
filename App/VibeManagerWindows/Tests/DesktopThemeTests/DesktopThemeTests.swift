import Foundation
import Testing
import VibeApplication
import VibePersistence

@testable import Polyvibe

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
