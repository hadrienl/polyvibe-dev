/// Raw DEFLATE (RFC 1951) decoded in Swift alone, for the platforms without Apple's Compression
/// (#488): the Mac keeps `compression_decode_buffer`. It writes at most `limit` bytes; an input that
/// would inflate further, or that is cut, malformed or followed by nothing it can read, is refused.
/// It is built on every platform, so that the Mac's tests hold it to the result of Compression.
enum RawInflate {
  struct Failure: Error {}

  static func decode(_ input: [UInt8], limit: Int) throws(Failure) -> [UInt8] {
    var state = State(input: input, limit: limit)
    var last = false
    while !last {
      last = try state.bits(1) == 1
      switch try state.bits(2) {
      case 0: try state.stored()
      case 1: try state.codes(Self.fixed.lengths, Self.fixed.distances)
      case 2:
        let tables = try state.dynamicTables()
        try state.codes(tables.lengths, tables.distances)
      default: throw Failure()
      }
    }
    return state.output
  }

  /// A canonical Huffman code: how many codes of each length, and the symbols in code order.
  struct Huffman {
    var counts = [Int](repeating: 0, count: 16)
    var symbols: [Int]

    init(lengths: ArraySlice<Int>) throws(Failure) {
      symbols = [Int](repeating: 0, count: lengths.count)
      for length in lengths { counts[length] += 1 }
      // An over-subscribed code is malformed; an incomplete one is allowed, as zlib allows it.
      var left = 1
      for length in 1..<16 {
        left = left * 2 - counts[length]
        if left < 0 { throw Failure() }
      }
      var offsets = [Int](repeating: 0, count: 16)
      for length in 1..<15 { offsets[length + 1] = offsets[length] + counts[length] }
      for (symbol, length) in lengths.enumerated() where length != 0 {
        symbols[offsets[length]] = symbol
        offsets[length] += 1
      }
    }
  }

  private static let lengthBase = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
    163, 195, 227, 258,
  ]
  private static let lengthExtra = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
  ]
  private static let distanceBase = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
    2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
  ]
  private static let distanceExtra = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13,
    13,
  ]
  /// The order the code lengths' own code lengths come in.
  private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

  private static let fixed: (lengths: Huffman, distances: Huffman) = {
    var lengths = [Int](repeating: 8, count: 288)
    for symbol in 144..<256 { lengths[symbol] = 9 }
    for symbol in 256..<280 { lengths[symbol] = 7 }
    // Both codes are complete and valid: they cannot fail.
    guard let literal = try? Huffman(lengths: lengths[...]),
      let distance = try? Huffman(lengths: [Int](repeating: 5, count: 30)[...])
    else { preconditionFailure("The fixed codes of RFC 1951 are valid.") }
    return (literal, distance)
  }()

  private struct State {
    let input: [UInt8]
    let limit: Int
    var output: [UInt8] = []
    var position = 0
    var bitBuffer = 0
    var bitCount = 0

    init(input: [UInt8], limit: Int) {
      self.input = input
      self.limit = limit
      output.reserveCapacity(min(limit, 1 << 20))
    }

    mutating func bits(_ count: Int) throws(Failure) -> Int {
      while bitCount < count {
        guard position < input.count else { throw Failure() }
        bitBuffer |= Int(input[position]) << bitCount
        position += 1
        bitCount += 8
      }
      let value = bitBuffer & ((1 << count) - 1)
      bitBuffer >>= count
      bitCount -= count
      return value
    }

    mutating func stored() throws(Failure) {
      bitBuffer = 0
      bitCount = 0
      guard position + 4 <= input.count else { throw Failure() }
      let length = Int(input[position]) | Int(input[position + 1]) << 8
      let complement = Int(input[position + 2]) | Int(input[position + 3]) << 8
      position += 4
      guard length == ~complement & 0xFFFF, position + length <= input.count,
        output.count + length <= limit
      else { throw Failure() }
      output.append(contentsOf: input[position..<position + length])
      position += length
    }

    mutating func decode(_ code: Huffman) throws(Failure) -> Int {
      var value = 0
      var first = 0
      var index = 0
      for length in 1..<16 {
        value |= try bits(1)
        let count = code.counts[length]
        if value - count < first { return code.symbols[index + (value - first)] }
        index += count
        first = (first + count) << 1
        value <<= 1
      }
      throw Failure()
    }

    mutating func codes(_ lengths: Huffman, _ distances: Huffman) throws(Failure) {
      while true {
        let symbol = try decode(lengths)
        if symbol < 256 {
          guard output.count < limit else { throw Failure() }
          output.append(UInt8(symbol))
        } else if symbol == 256 {
          return
        } else {
          let index = symbol - 257
          guard index < RawInflate.lengthBase.count else { throw Failure() }
          let length = RawInflate.lengthBase[index] + (try bits(RawInflate.lengthExtra[index]))
          let distanceSymbol = try decode(distances)
          guard distanceSymbol < RawInflate.distanceBase.count else { throw Failure() }
          let distance =
            RawInflate.distanceBase[distanceSymbol]
            + (try bits(RawInflate.distanceExtra[distanceSymbol]))
          guard distance <= output.count, output.count + length <= limit else { throw Failure() }
          let start = output.count - distance
          for offset in 0..<length { output.append(output[start + offset]) }
        }
      }
    }

    mutating func dynamicTables() throws(Failure) -> (lengths: Huffman, distances: Huffman) {
      let literalCount = try bits(5) + 257
      let distanceCount = try bits(5) + 1
      let codeLengthCount = try bits(4) + 4
      guard literalCount <= 286, distanceCount <= 30 else { throw Failure() }
      var codeLengths = [Int](repeating: 0, count: 19)
      for index in 0..<codeLengthCount { codeLengths[RawInflate.order[index]] = try bits(3) }
      let codeLengthCode = try Huffman(lengths: codeLengths[...])

      var lengths = [Int](repeating: 0, count: literalCount + distanceCount)
      var index = 0
      while index < lengths.count {
        let symbol = try decode(codeLengthCode)
        if symbol < 16 {
          lengths[index] = symbol
          index += 1
          continue
        }
        let value: Int
        let repeats: Int
        switch symbol {
        case 16:
          guard index > 0 else { throw Failure() }
          value = lengths[index - 1]
          repeats = 3 + (try bits(2))
        case 17:
          value = 0
          repeats = 3 + (try bits(3))
        default:
          value = 0
          repeats = 11 + (try bits(7))
        }
        guard index + repeats <= lengths.count else { throw Failure() }
        for _ in 0..<repeats {
          lengths[index] = value
          index += 1
        }
      }
      // A block without its end-of-block code could never end.
      guard lengths[256] != 0 else { throw Failure() }
      return (
        try Huffman(lengths: lengths[0..<literalCount]),
        try Huffman(lengths: lengths[literalCount...])
      )
    }
  }
}
