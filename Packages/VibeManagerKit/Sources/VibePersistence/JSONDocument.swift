import Foundation

/// A small JSON document beside the store, replaced whole at each write. One that cannot be read is
/// an empty one, and a write that fails is lost: only for what can be done again.
struct JSONDocument<Value: Codable> {
  let url: URL

  func read() -> Value? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(Value.self, from: data)
  }

  func write(_ value: Value) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value) else { return }
    try? AtomicFileWriter.write(data, to: url)
  }
}
