import Foundation

/// The samples of a WAVE file of 16-bit integers: what Windows' voices give, and the recordings of
/// the tests.
struct WaveFile {
  let rate: Int
  let channels: Int
  /// The channels one after the other for each instant.
  let samples: [Int16]

  init(rate: Int, channels: Int, samples: [Int16]) {
    self.rate = rate
    self.channels = channels
    self.samples = samples
  }

  /// `nil` when `data` is not such a file.
  init?(_ data: Data) {
    let bytes = [UInt8](data)
    func number(_ offset: Int, _ count: Int) -> Int {
      (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
    }
    func isTagged(_ tag: String, at offset: Int) -> Bool {
      bytes[offset..<offset + 4].elementsEqual(tag.utf8)
    }
    guard bytes.count >= 12, isTagged("RIFF", at: 0), isTagged("WAVE", at: 8) else { return nil }
    var format: (rate: Int, channels: Int)?
    var offset = 12
    while offset + 8 <= bytes.count {
      let start = offset + 8
      // A length of a stream not finished may say more than there is.
      let length = min(number(offset + 4, 4), bytes.count - start)
      if isTagged("fmt ", at: offset), length >= 16 {
        guard number(start, 2) == 1, number(start + 14, 2) == 16 else { return nil }
        format = (number(start + 4, 4), number(start + 2, 2))
      } else if isTagged("data", at: offset) {
        guard let format, format.rate > 0, format.channels > 0 else { return nil }
        rate = format.rate
        channels = format.channels
        samples = (0..<length / 2).map {
          Int16(bitPattern: UInt16(truncatingIfNeeded: number(start + 2 * $0, 2)))
        }
        return
      }
      // Chunks start on even bytes.
      offset = start + length + length % 2
    }
    return nil
  }

  var duration: TimeInterval { Double(samples.count / channels) / Double(rate) }

  /// As Whisper hears, for a file already at its rate, in mono.
  var heard: [Float]? {
    guard rate == 16_000, channels == 1 else { return nil }
    return samples.map { Float($0) / 32_768 }
  }
}
