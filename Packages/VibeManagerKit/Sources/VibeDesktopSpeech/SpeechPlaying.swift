import Foundation

/// Plays what a voice says: returns once it is heard, and at once, silent, when its task is
/// cancelled.
protocol SpeechPlaying: Sendable {
  func play(_ wave: WaveFile) async throws
}

/// Takes the time the voice would, without a sound: runners have no speakers.
struct SilentSpeaker: SpeechPlaying {
  func play(_ wave: WaveFile) async throws {
    try await Task.sleep(for: .seconds(wave.duration))
  }
}

/// Work that waits on the system, out of Swift's own threads, which must never be held.
enum Blocking {
  static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result(catching: work))
      }
    }
  }
}

/// A text cut where a voice pauses.
enum SpeechPassages {
  /// About twenty seconds of speech.
  static let longest = 300

  /// The paragraphs of `text`, each cut at the ends of its sentences once it is long.
  static func split(_ text: String) -> [String] {
    var passages: [String] = []
    for paragraph in text.split(whereSeparator: \.isNewline) {
      var passage = ""
      var sentence = ""
      func endSentence() {
        if !passage.isEmpty, passage.count + sentence.count > longest {
          passages.append(passage)
          passage = ""
        }
        passage += sentence
        sentence = ""
      }
      var previous: Character?
      for character in paragraph {
        // A sentence ends at the space after its mark — or at the mark, where no space follows it.
        if character == " ", let previous, ".!?…:;".contains(previous) { endSentence() }
        sentence.append(character)
        if "。！？".contains(character) { endSentence() }
        previous = character
      }
      endSentence()
      passages.append(passage)
    }
    return passages.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }
}
