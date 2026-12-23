#if !canImport(Darwin)
  import Foundation
  import Testing
  import VibeApplication
  import VibePersistence

  @testable import VibeAvatar

  /// Windows and Linux (#510): a background that is not flat stays there, for lack of Vision, and
  /// the sprites are scaled by the application itself.
  @Suite("Avatars whose background is kept")
  struct KeptBackgroundTests {
    /// A character on a background no single colour describes: its red and its green change from
    /// one side to the other.
    static func onGradient(columns: Int, rows: Int) throws -> Data {
      var image = try ImageCodec.decode(
        try drawnSheet(columns: columns, rows: rows, transparent: true))
      for y in 0..<image.height {
        for x in 0..<image.width where image.alpha(x, y) == 0 {
          let offset = image.offset(x, y)
          image.pixels[offset] = UInt8(x % 300 * 255 / 299)
          image.pixels[offset + 1] = UInt8(y % 300 * 255 / 299)
          image.pixels[offset + 2] = 90
          image.pixels[offset + 3] = 255
        }
      }
      return try ImageCodec.png(image)
    }

    @Test("A sheet whose background is not flat keeps it: each cell is a sprite, whole")
    func sheet() throws {
      let sprites = try SpriteSheetProcessor.sprites(
        fromSheet: try Self.onGradient(columns: 5, rows: 2),
        expressions: AvatarExpression.allCases)
      #expect(Set(sprites.keys) == Set(AvatarExpression.allCases))
      for (expression, data) in sprites {
        let image = try ImageCodec.decode(data)
        #expect(image.width == 512 && image.height == 512, "\(expression)")
        #expect(image.alpha(2, 2) == 255 && image.alpha(256, 256) == 255, "\(expression)")
      }
    }

    @Test("An expression drawn again on such a background is shown whole; on a flat one, keyed")
    func redrawn() throws {
      let kept = try SpriteSheetProcessor.sprite(
        fromImage: try Self.onGradient(columns: 1, rows: 1), as: .eyesClosed, matching: nil)
      #expect(try ImageCodec.decode(kept).alpha(2, 2) == 255)
      let keyed = try SpriteSheetProcessor.sprite(
        fromImage: try fixture("codex-expression.png"), as: .eyesClosed, matching: nil)
      #expect(try ImageCodec.decode(keyed).alpha(2, 2) == 0)
      let empty = try drawnSheet(columns: 1, rows: 1, size: { _ in 0 })
      #expect(throws: AvatarProblem.emptyCell(.pleased)) {
        try SpriteSheetProcessor.sprite(fromImage: empty, as: .pleased, matching: nil)
      }
    }

    @Test("An archive where one image keeps its background keeps them all")
    func archiveAlike() throws {
      func file(_ expression: AvatarExpression, _ data: Data) -> DiagnosticFile {
        DiagnosticFile(name: expression.fileName, contents: data)
      }
      let flat = try drawnSheet(columns: 1, rows: 1)
      let gradient = try Self.onGradient(columns: 1, rows: 1)
      let processor = AvatarImageProcessor()
      let mixed = try processor.avatar(
        fromArchive: ZipArchiveWriter.archive([file(.neutral, flat), file(.pleased, gradient)]))
      for sprite in mixed.avatar.sprites.values {
        #expect(try ImageCodec.decode(sprite).alpha(2, 2) == 255)
      }
      let alone = try processor.avatar(
        fromArchive: ZipArchiveWriter.archive([file(.neutral, flat)]))
      let neutral = try #require(alone.avatar.sprites[.neutral])
      #expect(try ImageCodec.decode(neutral).alpha(2, 2) == 0)
      // Drawn again among characters cut out, it is refused rather than shown in a square.
      #expect(throws: AvatarProblem.backgroundNotRemoved(.pleased)) {
        try SpriteSheetProcessor.sprite(fromImage: gradient, as: .pleased, matching: neutral)
      }
    }

    @Test("A character that touches the edge of a transparent image has no background to keep")
    func touchingEdge() throws {
      let image = try ImageCodec.decode(
        try drawnSheet(columns: 1, rows: 1, transparent: true, offset: { _ in (0, 100) }))
      #expect(BackgroundRemoval.transparentShare(ofBorderOf: image) < 0.95)
      #expect(!BackgroundRemoval.isKept(in: image))
    }

    @Test("A transparent expression drawn again stands where the neutral one does")
    func matchesReference() throws {
      let neutral = try #require(
        try SpriteSheetProcessor.sprites(
          fromSheet: try drawnSheet(columns: 5, rows: 2), expressions: AvatarExpression.allCases)[
            .neutral])
      let redrawn = try SpriteSheetProcessor.sprite(
        fromImage: try drawnSheet(columns: 1, rows: 1, cell: 700, size: { _ in 300 }),
        as: .eyesClosed, matching: neutral)
      let target = try #require(SpriteSheetProcessor.measure(ImageCodec.decode(neutral)).content)
      let box = try #require(SpriteSheetProcessor.measure(ImageCodec.decode(redrawn)).content)
      #expect(abs(box.height - target.height) <= 4)
      #expect(abs((box.y + box.height) - (target.y + target.height)) <= 4)
    }

    @Test("Scaling keeps a flat colour, its alpha, and leaves what is outside transparent")
    func scaling() throws {
      var image = RGBAImage(width: 100, height: 60)
      for index in stride(from: 0, to: image.pixels.count, by: 4) {
        image.pixels.replaceSubrange(index..<(index + 4), with: [200, 100, 50, 128])
      }
      let scaled = try ImageCodec.render(
        image, from: CGRect(x: 0, y: -20, width: 100, height: 100), into: 40)
      #expect(Array(scaled.pixels[scaled.offset(20, 20)...].prefix(4)) == [200, 100, 50, 128])
      #expect(Array(scaled.pixels[scaled.offset(0, 8)...].prefix(4)) == [200, 100, 50, 128])
      #expect(scaled.alpha(20, 7) == 0)
      #expect(scaled.alpha(20, 32) == 0)
      let same = try ImageCodec.render(
        image, from: CGRect(x: 0, y: 0, width: 60, height: 60), into: 60)
      #expect(same.pixels == image.cropped(x: 0, y: 0, width: 60, height: 60).pixels)
    }
  }
#endif
