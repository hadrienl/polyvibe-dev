#if !canImport(Darwin)
  import CDesktopImages
  import Foundation
  import VibeApplication

  /// The images of the avatars on Windows and Linux (#510): read and written by WIC and gdk-pixbuf,
  /// with the Mac's bounds; scaled here, so that the two systems give the same sprites.
  extension ImageCodec {
    /// The pixels of a PNG or JPEG, never more than the bounds allow: the size is read from the
    /// file's header first, and an image over the bound is refused before any pixel is decoded.
    static func decode(_ data: Data, maximumSide: Int = ImageCodec.maximumSide) throws -> RGBAImage
    {
      guard data.count <= maximumBytes else { throw AvatarProblem.imageTooLarge }
      guard let size = Self.size(of: data) else { throw AvatarProblem.unreadableImage }
      guard size.width <= maximumSide, size.height <= maximumSide else {
        throw AvatarProblem.imageTooLarge
      }
      var image = RGBAImage(width: size.width, height: size.height)
      let status = data.withUnsafeBytes { file in
        image.pixels.withUnsafeMutableBufferPointer { pixels in
          vibe_image_decode(
            file.bindMemory(to: UInt8.self).baseAddress, file.count, Int32(size.width),
            Int32(size.height), pixels.baseAddress)
        }
      }
      guard status == Int32(VIBE_IMAGE_OK) else { throw AvatarProblem.unreadableImage }
      clearHidden(&image.pixels)
      return image
    }

    /// What a transparent pixel hides is neither read nor written, as on the Mac, whose pixels are
    /// premultiplied.
    private static func clearHidden(_ pixels: inout [UInt8]) {
      for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] == 0 {
        pixels[index] = 0
        pixels[index + 1] = 0
        pixels[index + 2] = 0
      }
    }

    /// The size a PNG or a JPEG declares.
    static func size(of data: Data) -> (width: Int, height: Int)? {
      var width: Int32 = 0
      var height: Int32 = 0
      let status = data.withUnsafeBytes { file in
        vibe_image_size(
          file.bindMemory(to: UInt8.self).baseAddress, file.count, &width, &height)
      }
      guard status == Int32(VIBE_IMAGE_OK), width > 0, height > 0 else { return nil }
      return (Int(width), Int(height))
    }

    /// Whether `data` is a PNG of a sprite's size, read from its header alone.
    static func isSprite(_ data: Data) -> Bool {
      guard data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        let size = Self.size(of: data)
      else { return false }
      return size.width == AvatarSpriteSet.spriteSide && size.height == AvatarSpriteSet.spriteSide
    }

    /// A PNG written by the application: nothing of the original file — no metadata, no profile of
    /// its own — goes through.
    static func png(_ image: RGBAImage) throws -> Data {
      var pixels = image.pixels
      clearHidden(&pixels)
      var output: UnsafeMutablePointer<UInt8>?
      var count = 0
      let status = pixels.withUnsafeBufferPointer {
        vibe_image_encode_png(
          $0.baseAddress, Int32(image.width), Int32(image.height), &output, &count)
      }
      guard status == Int32(VIBE_IMAGE_OK), let output else { throw AvatarProblem.unreadableImage }
      defer { vibe_image_free(output) }
      return Data(bytes: output, count: count)
    }

    /// `image` scaled into a `side × side` square, `rect` of the source filling it. What lies
    /// outside the source is transparent.
    ///
    /// A triangle filter, along the rows then along the columns, as wide as the reduction: each
    /// pixel of the source counts when it is made smaller. Colours are weighted by their alpha, so
    /// that a transparent pixel tints nothing.
    static func render(_ image: RGBAImage, from rect: CGRect, into side: Int) throws -> RGBAImage {
      guard rect.width > 0, rect.height > 0, side > 0 else { throw AvatarProblem.unreadableImage }
      let columns = Taps.along(
        length: image.width, from: Double(rect.minX), extent: Double(rect.width), into: side)
      let rows = Taps.along(
        length: image.height, from: Double(rect.minY), extent: Double(rect.height), into: side)
      // The rows of the source some row of the result reads: no other is scaled.
      let read = rows.filter { !$0.weights.isEmpty }
      var result = RGBAImage(width: side, height: side)
      guard let first = read.map(\.first).min(),
        let last = read.map({ $0.first + $0.weights.count }).max()
      else { return result }

      // Premultiplied, scaled along the rows.
      var narrowed = [Float](repeating: 0, count: (last - first) * side * 4)
      image.pixels.withUnsafeBufferPointer { source in
        narrowed.withUnsafeMutableBufferPointer { target in
          for y in first..<last {
            for (x, taps) in columns.enumerated() {
              var r: Float = 0
              var g: Float = 0
              var b: Float = 0
              var a: Float = 0
              var offset = (y * image.width + taps.first) * 4
              for weight in taps.weights {
                let alpha = weight * Float(source[offset + 3])
                r += alpha * Float(source[offset])
                g += alpha * Float(source[offset + 1])
                b += alpha * Float(source[offset + 2])
                a += alpha
                offset += 4
              }
              let index = ((y - first) * side + x) * 4
              target[index] = r
              target[index + 1] = g
              target[index + 2] = b
              target[index + 3] = a
            }
          }
        }
      }
      // Then along the columns, the premultiplication taken back out.
      narrowed.withUnsafeBufferPointer { source in
        result.pixels.withUnsafeMutableBufferPointer { target in
          for (y, taps) in rows.enumerated() {
            for x in 0..<side {
              var r: Float = 0
              var g: Float = 0
              var b: Float = 0
              var a: Float = 0
              var offset = ((taps.first - first) * side + x) * 4
              for weight in taps.weights {
                r += weight * source[offset]
                g += weight * source[offset + 1]
                b += weight * source[offset + 2]
                a += weight * source[offset + 3]
                offset += side * 4
              }
              guard a >= 0.5 else { continue }
              let index = (y * side + x) * 4
              target[index] = byte(r / a)
              target[index + 1] = byte(g / a)
              target[index + 2] = byte(b / a)
              target[index + 3] = byte(a)
            }
          }
        }
      }
      return result
    }

    private static func byte(_ value: Float) -> UInt8 {
      UInt8(min(255, max(0, value.rounded())))
    }

    /// The pixels of a row, or of a column, of the source one pixel of the result is made of: the
    /// first, and the weight of each from there. None: it lies outside the source.
    struct Taps {
      var first = 0
      var weights: [Float] = []

      static func along(length: Int, from origin: Double, extent: Double, into side: Int) -> [Taps]
      {
        let scale = extent / Double(side)
        let support = max(1, scale)
        return (0..<side).map { index in
          let centre = origin + (Double(index) + 0.5) * scale
          guard centre >= 0, centre < Double(length) else { return Taps() }
          let first = max(0, Int((centre - support - 0.5).rounded(.up)))
          let last = min(length - 1, Int((centre + support - 0.5).rounded(.down)))
          guard first <= last else { return Taps() }
          let weights = (first...last).map { 1 - abs(Double($0) + 0.5 - centre) / support }
          let total = weights.reduce(0, +)
          guard total > 0 else { return Taps() }
          return Taps(first: first, weights: weights.map { Float($0 / total) })
        }
      }
    }
  }
#endif
