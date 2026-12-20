#if os(Windows)
  import CThemeWIC
  import Foundation
  import VibeApplication

  struct WindowsImageCodec: ImageCodec {
    func jpeg(_ data: Data, maximumSide: Int, maximumPixels: Int) throws -> Data {
      guard !data.isEmpty, let side = Int32(exactly: maximumSide), side > 0, maximumPixels > 0
      else { throw ThemeImageError.notAnImage }
      var output: UnsafeMutablePointer<CChar>?
      var count = 0
      let status = data.withUnsafeBytes { bytes in
        polyvibe_theme_jpeg(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, side,
                            maximumPixels, &output, &count)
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
