import Foundation
import Testing

@testable import VibePersistence

#if canImport(Compression)
  import Compression
#endif

/// The DEFLATE encoder of the platforms where Foundation compresses nothing (#488).
@Suite("Raw DEFLATE, encoded in Swift")
struct RawDeflateTests {
  /// Half words that repeat, half noise: literals of both lengths, matches near and far.
  private static func sample(_ size: Int) -> [UInt8] {
    var generator = SystemRandomNumberGenerator()
    let words = ["session", "note", "Mac", "Windows", "Linux", " ", "\n", "é"]
    var input: [UInt8] = []
    while input.count < size {
      if Bool.random(using: &generator) {
        input += Array(words.randomElement(using: &generator)!.utf8)
      } else {
        input.append(UInt8.random(in: 0...255, using: &generator))
      }
    }
    return Array(input.prefix(size))
  }

  @Test("What it writes reads back as it was", arguments: [0, 1, 2, 3, 300, 70_000])
  func roundTrip(size: Int) throws {
    let input = Self.sample(size)
    #expect(try RawInflate.decode(RawDeflate.encode(input), limit: size) == input)
  }

  @Test("Runs, the longest matches and the farthest distances")
  func extremes() throws {
    let run = [UInt8](repeating: 0x61, count: 100_000)
    let shrunk = RawDeflate.encode(run)
    #expect(shrunk.count < 1_000)
    #expect(try RawInflate.decode(shrunk, limit: run.count) == run)

    // The same 300 bytes 32,768 bytes apart: a match at the window's far end.
    let block = Self.sample(300)
    let far = block + Self.sample(32_768 - 300) + block
    #expect(try RawInflate.decode(RawDeflate.encode(far), limit: far.count) == far)
  }

  @Test("Text shrinks several times")
  func shrinks() {
    let text = Array(String(repeating: "compressible line\n", count: 2000).utf8)
    #expect(RawDeflate.encode(text).count * 10 < text.count)
  }

  #if canImport(Compression)
    @Test("What it writes, read as Compression reads it", arguments: [1, 300, 70_000])
    func asCompression(size: Int) {
      let input = Self.sample(size)
      let compressed = RawDeflate.encode(input)
      var output = [UInt8](repeating: 0, count: size + 1)
      let read = compression_decode_buffer(
        &output, output.count, compressed, compressed.count, nil, COMPRESSION_ZLIB)
      #expect(Array(output.prefix(read)) == input)
    }
  #endif
}
