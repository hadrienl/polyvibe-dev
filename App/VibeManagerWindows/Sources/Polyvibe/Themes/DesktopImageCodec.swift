#if os(Linux) || os(Windows)
  #if os(Windows)
    import CThemeWIC
  #else
    import CThemeImages
  #endif
  import Foundation
  import VibeApplication

  struct DesktopImageCodec: ImageCodec {
    func jpeg(_ data: Data, maximumSide: Int, maximumPixels: Int) throws -> Data {
      try encode(data, maximumSide: maximumSide, maximumPixels: maximumPixels, png: false)
    }

    func projectIcon(_ data: Data, side: Int) throws -> Data {
      try encode(data, maximumSide: side, maximumPixels: 120_000_000, png: true)
    }

    /// An image of the conversation: a phone's photograph at most, as two are decoded at a time.
    func conversationPicture(_ data: Data, side: Int) throws -> Data {
      try encode(data, maximumSide: side, maximumPixels: 50_000_000, png: true)
    }

    private func encode(_ data: Data, maximumSide: Int, maximumPixels: Int, png: Bool) throws
      -> Data
    {
      guard !data.isEmpty, let side = Int32(exactly: maximumSide), side > 0, maximumPixels > 0
      else { throw ThemeImageError.notAnImage }
      var output: UnsafeMutablePointer<CChar>?
      var count = 0
      let status = data.withUnsafeBytes { bytes in
        polyvibe_encode_image(
          bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, side,
          maximumPixels, png ? 1 : 0, &output, &count)
      }
      defer { polyvibe_free_theme_image(output) }
      switch status {
      case 2: throw ThemeImageError.tooLarge
      case 3: throw ThemeImageError.couldNotWrite
      default:
        guard status == 0, let output else { throw ThemeImageError.notAnImage }
        return Data(bytes: output, count: count)
      }
    }
  }
#endif
