import Foundation
import Testing

@testable import VibePersistence

/// The widths that rank a repository's icons outside the Mac (#509), read from the header alone,
/// so that the largest of an app icon's sizes is kept rather than the first found on disk.
@Suite("Icon widths read from the header")
struct ProjectIconHeaderTests {
  private func png(width: UInt32) -> Data {
    var bytes: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13]
    bytes += Array("IHDR".utf8)
    bytes += withUnsafeBytes(of: width.bigEndian, Array.init)
    bytes += withUnsafeBytes(of: UInt32(20).bigEndian, Array.init)
    return Data(bytes)
  }

  private func icon(widths: [UInt8]) -> Data {
    var bytes: [UInt8] = [0, 0, 1, 0, UInt8(widths.count), 0]
    for width in widths { bytes += [width] + Array(repeating: 0, count: 15) }
    return Data(bytes)
  }

  @Test("A PNG declares its width in IHDR")
  func pngWidth() {
    #expect(FileSystemProjectIconFinder.headerWidth(of: png(width: 1_024)) == 1_024)
    #expect(FileSystemProjectIconFinder.headerWidth(of: png(width: 20)) == 20)
  }

  @Test("An icon file counts its largest size, 0 meaning 256")
  func iconWidth() {
    #expect(FileSystemProjectIconFinder.headerWidth(of: icon(widths: [16, 48, 32])) == 48)
    #expect(FileSystemProjectIconFinder.headerWidth(of: icon(widths: [16, 0])) == 256)
  }

  @Test("Another format, a cut header or an entry count past the data rank as 0 or what is there")
  func unreadable() {
    #expect(FileSystemProjectIconFinder.headerWidth(of: Data("<svg/>".utf8)) == 0)
    #expect(FileSystemProjectIconFinder.headerWidth(of: png(width: 64).prefix(20)) == 0)
    var cut = icon(widths: [32])
    cut[4] = 200
    #expect(FileSystemProjectIconFinder.headerWidth(of: cut) == 32)
  }
}
