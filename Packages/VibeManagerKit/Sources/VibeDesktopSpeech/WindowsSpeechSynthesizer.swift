#if os(Windows)
  import CDesktopAudio
  import Foundation
  import VibeApplication

  /// The voices of Windows, `Windows.Media.SpeechSynthesis` (#511): part of the system, nothing to
  /// download, nothing sent away. The voice is the one the user chose in Windows when it reads the
  /// language asked, another of that language otherwise: the names of `SpeechVoice` are the Mac's
  /// model's, and choose nothing here.
  public final class WindowsSpeechSynthesizer: SpeechSynthesizing {
    enum Failure: Error, Equatable {
      /// Windows has no voice for this language.
      case noVoice
      case failed
    }

    private let speaker: any SpeechPlaying

    public convenience init() {
      self.init(speaker: SystemSpeaker())
    }

    init(speaker: any SpeechPlaying) {
      self.speaker = speaker
    }

    /// Part of Windows: always there, and nothing of Polyvibe's on the disk.
    public func installedSize() -> Int64? { 0 }
    public var downloadSize: Int64 { 0 }
    public func download(progress: @escaping @Sendable (Double) -> Void) async throws {
      progress(1)
    }
    public func prepare() async throws {}
    public func prepare(voice: SpeechVoice, language: SpeechLanguage) async throws {}
    public func remove() async throws {}

    public func speak(_ text: String, voice: SpeechVoice, language: SpeechLanguage) async throws {
      try await SpeechReading.read(text, through: speaker) {
        try await Self.synthesize($0, language: language)
      }
    }

    static func synthesize(_ text: String, language: SpeechLanguage) async throws -> WaveFile {
      try Task.checkCancellation()
      // One at a time, as the engine wants it (#834). A reading stopped while it waited for its
      // turn is not made: the one after it does not wait for it.
      await turns.take()
      do {
        try Task.checkCancellation()
        let wave = try await make(text, language: language)
        await turns.give()
        return wave
      } catch {
        await turns.give()
        throw error
      }
    }

    private static let turns = Turns()

    private actor Turns {
      private var isTaken = false
      private var waiting: [CheckedContinuation<Void, Never>] = []

      func take() async {
        guard isTaken else {
          isTaken = true
          return
        }
        await withCheckedContinuation { waiting.append($0) }
      }

      func give() {
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
      }
    }

    private static func make(_ text: String, language: SpeechLanguage) async throws -> WaveFile {
      try await Blocking.run {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        let status = polyvibe_speech_synthesize(text, language.code, &bytes, &count)
        guard status == POLYVIBE_AUDIO_READY, let bytes else {
          throw status == POLYVIBE_AUDIO_NO_VOICE ? Failure.noVoice : Failure.failed
        }
        defer { polyvibe_speech_free(bytes) }
        guard let wave = WaveFile(Data(bytes: bytes, count: count)) else { throw Failure.failed }
        return wave
      }
    }
  }
#endif
