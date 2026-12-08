/// Raw DEFLATE (RFC 1951) encoded in Swift alone, for the platforms where Foundation compresses
/// nothing (#488): the Mac keeps `NSData.compressed(using: .zlib)`. One block of the fixed codes,
/// matches found by a hash of three bytes and a bounded chain of earlier positions: less tight than
/// zlib, but text and logs shrink several times. It is built on every platform, so that the Mac's
/// tests hold it to what Compression reads back.
enum RawDeflate {
  private static let window = 32_768
  private static let shortest = 3
  private static let longest = 258
  /// How many earlier positions a match is looked for at, at most.
  private static let attempts = 64
  private static let hashSize = 1 << 15

  static func encode(_ input: [UInt8]) -> [UInt8] {
    var writer = BitWriter()
    writer.write(1, 1)  // the last block
    writer.write(1, 2)  // of the fixed codes
    var head = [Int](repeating: -1, count: hashSize)
    var previous = [Int](repeating: -1, count: window)

    func hash(_ position: Int) -> Int {
      (Int(input[position]) << 10 ^ Int(input[position + 1]) << 5 ^ Int(input[position + 2]))
        & (hashSize - 1)
    }
    func insert(_ position: Int) {
      guard position + shortest <= input.count else { return }
      let key = hash(position)
      previous[position & (window - 1)] = head[key]
      head[key] = position
    }

    var position = 0
    while position < input.count {
      var bestLength = 0
      var bestDistance = 0
      if position + shortest <= input.count {
        let limit = min(longest, input.count - position)
        var candidate = head[hash(position)]
        var left = attempts
        // A slot of `previous` reused for a later position can point anywhere before `position`:
        // the bytes are compared all the same, so a match is never wrong, only missed.
        while candidate >= 0, candidate < position, position - candidate <= window, left > 0 {
          var length = 0
          while length < limit, input[candidate + length] == input[position + length] {
            length += 1
          }
          if length > bestLength {
            bestLength = length
            bestDistance = position - candidate
            if length == limit { break }
          }
          candidate = previous[candidate & (window - 1)]
          left -= 1
        }
      }
      if bestLength >= shortest {
        writer.match(length: bestLength, distance: bestDistance)
        for skipped in position..<(position + bestLength) { insert(skipped) }
        position += bestLength
      } else {
        writer.symbol(Int(input[position]))
        insert(position)
        position += 1
      }
    }
    writer.symbol(256)
    return writer.finished()
  }

  private struct BitWriter {
    private var bytes: [UInt8] = []
    private var buffer: UInt32 = 0
    private var count = 0

    /// `bits` bits of `value`, the lowest first, as DEFLATE packs everything but Huffman codes.
    mutating func write(_ value: Int, _ bits: Int) {
      buffer |= UInt32(value) << UInt32(count)
      count += bits
      while count >= 8 {
        bytes.append(UInt8(truncatingIfNeeded: buffer))
        buffer >>= 8
        count -= 8
      }
    }

    /// A Huffman code, its highest bit first.
    mutating func code(_ value: Int, _ bits: Int) {
      var reversed = 0
      for bit in 0..<bits { reversed |= (value >> bit & 1) << (bits - 1 - bit) }
      write(reversed, bits)
    }

    /// A literal, the end of the block or a length, in the fixed code.
    mutating func symbol(_ symbol: Int) {
      switch symbol {
      case 0..<144: code(0x30 + symbol, 8)
      case 144..<256: code(0x190 + symbol - 144, 9)
      case 256..<280: code(symbol - 256, 7)
      default: code(0xC0 + symbol - 280, 8)
      }
    }

    mutating func match(length: Int, distance: Int) {
      let lengthIndex = RawInflate.lengthBase.lastIndex { $0 <= length } ?? 0
      symbol(257 + lengthIndex)
      write(length - RawInflate.lengthBase[lengthIndex], RawInflate.lengthExtra[lengthIndex])
      let distanceIndex = RawInflate.distanceBase.lastIndex { $0 <= distance } ?? 0
      code(distanceIndex, 5)
      write(
        distance - RawInflate.distanceBase[distanceIndex], RawInflate.distanceExtra[distanceIndex])
    }

    mutating func finished() -> [UInt8] {
      if count > 0 { bytes.append(UInt8(truncatingIfNeeded: buffer)) }
      return bytes
    }
  }
}
