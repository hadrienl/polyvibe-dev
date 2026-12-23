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
      let passages = SpeechPassages.split(text)
      guard let first = passages.first else { return }
      // The next passage is made while one is heard: a long answer starts at once, without a pause
      // between two.
      var next = Task { try await Self.synthesize(first, language: language) }
      for index in passages.indices {
        let wave = try await withTaskCancellationHandler {
          try await next.value
        } onCancel: { [next] in
          next.cancel()
        }
        try Task.checkCancellation()
        if index + 1 < passages.count {
          let passage = passages[index + 1]
          next = Task { try await Self.synthesize(passage, language: language) }
        }
        do {
          try await speaker.play(wave)
        } catch {
          next.cancel()
          throw error
        }
      }
    }

    static func synthesize(_ text: String, language: SpeechLanguage) async throws -> WaveFile {
      try Task.checkCancellation()
      return try await Blocking.run {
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

  /// The default output, through waveOut.
  struct SystemSpeaker: SpeechPlaying {
    enum Failure: Error {
      case noOutput
    }

    private final class Cancellation: @unchecked Sendable {
      private let lock = NSLock()
      private var isCancelled = false
      var value: Bool { lock.withLock { isCancelled } }
      func cancel() { lock.withLock { isCancelled = true } }
    }

    func play(_ wave: WaveFile) async throws {
      let cancellation = Cancellation()
      let status = try await withTaskCancellationHandler {
        try await Blocking.run {
          withExtendedLifetime(cancellation) {
            polyvibe_speaker_play(
              wave.samples, wave.samples.count, UInt32(wave.rate), UInt16(wave.channels),
              { context in
                guard let context else { return false }
                return Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue().value
              }, Unmanaged.passUnretained(cancellation).toOpaque())
          }
        }
      } onCancel: {
        cancellation.cancel()
      }
      try Task.checkCancellation()
      guard status == POLYVIBE_AUDIO_READY else { throw Failure.noOutput }
    }
  }
#endif
