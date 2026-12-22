import Foundation

/// Decodes the first image, applies its orientation and encodes a metadata-free JPEG.
/// Implementations check the pixel count before allocating the decoded bitmap.
public protocol ImageCodec: Sendable {
  func jpeg(_ data: Data, maximumSide: Int, maximumPixels: Int) throws -> Data
}
