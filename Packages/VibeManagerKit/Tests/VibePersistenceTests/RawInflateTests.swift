import Foundation
import Testing

@testable import VibePersistence

#if canImport(Compression)
  import Compression
#endif

/// The DEFLATE decoder of the platforms without Apple's Compression (#488).
@Suite("Raw DEFLATE, decoded in Swift")
struct RawInflateTests {
  private static let text =
    String(
      repeating:
        "Les sessions, les notes et les modeles restent ceux du Mac; seuls les appels systeme changent. ",
      count: 3) + "0123456789 abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ"

  /// `text`, compressed by Python's zlib at level 9 with `wbits=-15`: one block of dynamic codes.
  private static let dynamic: [UInt8] = [
    0xD5, 0x8C, 0x57, 0x12, 0x82, 0x30, 0x14, 0x45, 0xB7, 0xF2, 0x16, 0xE0, 0x38, 0xF6, 0x32,
    0x7E, 0xD9, 0x1B, 0xD8, 0xFB, 0x5F, 0x0C, 0x4F, 0x40, 0x43, 0x82, 0xBC, 0x44, 0xC1, 0xD5,
    0x1B, 0xD9, 0x85, 0x3F, 0xB7, 0xCC, 0x9C, 0x7B, 0x1D, 0x24, 0x20, 0x24, 0x0A, 0x95, 0xA4,
    0x02, 0x08, 0xDB, 0xA4, 0xD2, 0x56, 0x51, 0xE7, 0x25, 0x52, 0x1E, 0xFE, 0x3C, 0x41, 0xD2,
    0x28, 0x35, 0x70, 0x34, 0x29, 0x78, 0x06, 0x5C, 0xC6, 0x3B, 0x76, 0x67, 0x04, 0xE5, 0x18,
    0x8B, 0x63, 0xB4, 0x91, 0x32, 0x4B, 0x45, 0x08, 0x3C, 0x60, 0xD2, 0xB7, 0x78, 0x11, 0x9C,
    0xBF, 0xBE, 0x2F, 0x95, 0x2B, 0xD5, 0x5A, 0xBD, 0xD1, 0x6C, 0xB5, 0x81, 0x5D, 0xB9, 0x87,
    0x37, 0x3F, 0x08, 0xEF, 0x0F, 0x11, 0x49, 0x15, 0x3F, 0x13, 0xD2, 0xE6, 0xF5, 0x4E, 0xB3,
    0x0F, 0x74, 0x7B, 0xFD, 0xC1, 0x70, 0x34, 0x9E, 0x4C, 0x67, 0x73, 0xC7, 0x5D, 0x2C, 0x57,
    0xEB, 0xCD, 0x76, 0xB7, 0x3F, 0x1C, 0x4F, 0xE7, 0xCB, 0x17,
  ]

  @Test("A block of dynamic codes")
  func dynamicBlock() throws {
    let output = try RawInflate.decode(Self.dynamic, limit: 1_000)
    #expect(String(decoding: output, as: UTF8.self) == Self.text)
  }

  @Test("A block of fixed codes, then a stored block")
  func fixedAndStored() throws {
    // zlib's fixed codes for "Polyvibe " forty times and "fin."; then "abc" stored.
    let fixed: [UInt8] = [
      0x0B, 0xC8, 0xCF, 0xA9, 0x2C, 0xCB, 0x4C, 0x4A, 0x55, 0x08, 0x18, 0x65, 0xD0, 0x92, 0x91,
      0x96, 0x99, 0xA7, 0x07, 0x00,
    ]
    let polyvibe = String(repeating: "Polyvibe ", count: 40) + "fin."
    #expect(String(decoding: try RawInflate.decode(fixed, limit: 1_000), as: UTF8.self) == polyvibe)
    let stored: [UInt8] = [0x01, 0x03, 0x00, 0xFC, 0xFF, 0x61, 0x62, 0x63]
    #expect(try RawInflate.decode(stored, limit: 3) == Array("abc".utf8))
  }

  @Test("Nothing past the limit, nothing cut short, nothing malformed")
  func refusals() {
    #expect(throws: RawInflate.Failure.self) {
      try RawInflate.decode(Self.dynamic, limit: Self.text.utf8.count - 1)
    }
    #expect(throws: RawInflate.Failure.self) {
      try RawInflate.decode(Array(Self.dynamic.dropLast(8)), limit: 1_000)
    }
    // Block type 3 does not exist.
    #expect(throws: RawInflate.Failure.self) { try RawInflate.decode([0x07], limit: 1_000) }
    // A stored block whose length and complement disagree.
    #expect(throws: RawInflate.Failure.self) {
      try RawInflate.decode([0x01, 0x03, 0x00, 0x00, 0x00, 0x61, 0x62, 0x63], limit: 1_000)
    }
    #expect(throws: RawInflate.Failure.self) { try RawInflate.decode([], limit: 1_000) }
  }

  #if canImport(Compression)
    @Test("What Compression writes, read as Compression reads it", arguments: [1, 300, 70_000])
    func asCompression(size: Int) throws {
      var generator = SystemRandomNumberGenerator()
      // Half words that repeat, half noise: both kinds of codes, and long distances.
      let words = ["session", "note", "Mac", "Windows", "Linux", " ", "\n"]
      var input: [UInt8] = []
      while input.count < size {
        if Bool.random(using: &generator) {
          input += Array(words.randomElement(using: &generator)!.utf8)
        } else {
          input.append(UInt8.random(in: 0...255, using: &generator))
        }
      }
      input = Array(input.prefix(size))
      var compressed = [UInt8](repeating: 0, count: size + 1_024)
      let written = compression_encode_buffer(
        &compressed, compressed.count, input, input.count, nil, COMPRESSION_ZLIB)
      #expect(written > 0)
      let output = try RawInflate.decode(Array(compressed.prefix(written)), limit: size)
      #expect(output == input)
    }
  #endif
}
