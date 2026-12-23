import Foundation

/// A text read passage by passage: each is made while the one before is heard, so that a long
/// answer starts at once, without a pause between two.
enum SpeechReading {
  static func read(
    _ text: String, through speaker: any SpeechPlaying,
    synthesize: @escaping @Sendable (String) async throws -> WaveFile
  ) async throws {
    let passages = SpeechPassages.split(text)
    guard let first = passages.first else { return }
    var next = Task { try await synthesize(first) }
    for index in passages.indices {
      let wave = try await withTaskCancellationHandler {
        try await next.value
      } onCancel: { [next] in
        next.cancel()
      }
      try Task.checkCancellation()
      if index + 1 < passages.count {
        let passage = passages[index + 1]
        next = Task { try await synthesize(passage) }
      }
      do {
        try await speaker.play(wave)
      } catch {
        next.cancel()
        throw error
      }
    }
  }
}
