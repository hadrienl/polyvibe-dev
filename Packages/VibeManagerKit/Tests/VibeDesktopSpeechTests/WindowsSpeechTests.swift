#if os(Windows)
  import CDesktopAudio
  import Foundation
  import Testing
  import VibeApplication

  @testable import VibeDesktopSpeech

  /// The voices of Windows (#511), with a speaker that takes the time and makes no sound: the
  /// runners have no sound card.
  @Suite("Reading aloud on Windows", .timeLimit(.minutes(2)))
  struct WindowsSpeechTests {
    private final class Speaker: SpeechPlaying, @unchecked Sendable {
      private let lock = NSLock()
      private var waves: [WaveFile] = []
      private let pace: Double
      var count: Int { lock.withLock { waves.count } }
      init(pace: Double) { self.pace = pace }
      func play(_ wave: WaveFile) async throws {
        lock.withLock { waves.append(wave) }
        try await Task.sleep(for: .seconds(wave.duration * pace))
      }
    }

    @Test("A text is read to its end, paragraph by paragraph")
    func reads() async throws {
      let speaker = Speaker(pace: 0)
      try await WindowsSpeechSynthesizer(speaker: speaker).speak(
        "The first paragraph.\nThe second one.", voice: .serena, language: .english)
      #expect(speaker.count == 2)
    }

    @Test("Stopped, the voice is silent at once and says nothing more")
    func stops() async throws {
      let speaker = Speaker(pace: 100)
      let task = Task {
        try await WindowsSpeechSynthesizer(speaker: speaker).speak(
          "The first paragraph.\nThe second one.", voice: .serena, language: .english)
      }
      while speaker.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
      let clock = ContinuousClock()
      task.cancel()
      let time = await clock.measure { _ = await task.result }
      #expect(time < .seconds(2))
      #expect(speaker.count == 1)
    }

    @Test("Read, stopped and read again at once, over and over: the process lives (#834)")
    func readAgain() async throws {
      // Windows' engine ended the process within forty rounds of this.
      for _ in 0..<60 {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for text in ["1, 2, 3.", "The first paragraph.", "The second one."] {
            group.addTask {
              let wave = try await WindowsSpeechSynthesizer.synthesize(text, language: .english)
              #expect(wave.duration > 0.3)
            }
          }
          try await group.waitForAll()
        }
      }
    }

    @Test("A language without a voice is refused, never read by another's")
    func noVoice() async throws {
      for language in SpeechLanguage.allCases {
        let installed = polyvibe_speech_has_voice(language.code)
        print("SPEECH voice for \(language.code): \(installed)")
        if installed {
          let wave = try await WindowsSpeechSynthesizer.synthesize("1, 2, 3.", language: language)
          #expect(wave.duration > 0.3)
        } else {
          await #expect(throws: WindowsSpeechSynthesizer.Failure.noVoice) {
            try await WindowsSpeechSynthesizer.synthesize("1, 2, 3.", language: language)
          }
        }
      }
    }
  }
#endif
