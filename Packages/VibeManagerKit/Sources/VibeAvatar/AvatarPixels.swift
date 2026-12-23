#if !canImport(Darwin)
  import Foundation

  /// A sprite ready to be drawn by GTK or WinUI (#510): the Mac's views take the PNG themselves.
  public struct AvatarPixels: Sendable {
    /// The width and the height.
    public let side: Int
    /// `side × side × 4` bytes, row after row from the top, colours not multiplied by their alpha.
    public let rgba: [UInt8]

    /// `png` decoded and scaled into a square of `side` pixels.
    public init?(png: Data, side: Int) {
      guard let image = try? ImageCodec.decode(png),
        let scaled = try? ImageCodec.render(
          image, from: CGRect(x: 0, y: 0, width: image.width, height: image.height), into: side)
      else { return nil }
      self.side = side
      rgba = scaled.pixels
    }
  }
#endif
