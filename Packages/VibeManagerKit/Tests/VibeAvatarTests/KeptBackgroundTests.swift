#if !canImport(Darwin)
  import Foundation
  import Testing
  import VibeApplication

  @testable import VibeAvatar

  /// Windows and Linux (#510): no background is removed there, and the sprites are scaled by the
  /// application itself.
  @Suite("Avatars whose background is kept")
  struct KeptBackgroundTests {
    @Test("The sheet Codex drew keeps its background: each cell is a sprite, whole")
    func spikeSheet() throws {
      let sprites = try SpriteSheetProcessor.sprites(
        fromSheet: try fixture("codex-sheet.jpg"), expressions: AvatarExpression.allCases)
      #expect(Set(sprites.keys) == Set(AvatarExpression.allCases))
      for (expression, data) in sprites {
        let image = try ImageCodec.decode(data)
        #expect(image.width == 512 && image.height == 512, "\(expression)")
        #expect(image.alpha(256, 256) == 255, "\(expression)")
        #expect(!BackgroundRemoval.isEmpty(image), "\(expression)")
      }
    }

    @Test("An expression drawn again on a background is shown whole; an empty one is refused")
    func redrawn() throws {
      let sprite = try SpriteSheetProcessor.sprite(
        fromImage: try fixture("codex-expression.png"), as: .eyesClosed, matching: nil)
      #expect(try ImageCodec.decode(sprite).alpha(256, 256) == 255)
      let empty = try drawnSheet(columns: 1, rows: 1, transparent: false, size: { _ in 0 })
      #expect(throws: AvatarProblem.emptyCell(.pleased)) {
        try SpriteSheetProcessor.sprite(fromImage: empty, as: .pleased, matching: nil)
      }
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
