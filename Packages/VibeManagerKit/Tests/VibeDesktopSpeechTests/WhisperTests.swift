import CDesktopAudio
import Foundation
import Testing
import VibeApplication
import VibePresentation

@testable import VibeDesktopSpeech

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Whisper for real (#511), on recordings in French and in English, with the model in the folder
/// `VIBE_SPEECH_MODELS` names: the first run downloads it as the application does
/// (`VIBE_SPEECH_PHASE=download`), the others have no network (`offline`). Not run otherwise: a
/// model weighs hundreds of megabytes.
@Suite("Dictation with a real model", .serialized, .timeLimit(.minutes(15)))
struct WhisperTests {
  static let environment = ProcessInfo.processInfo.environment
  static let phase = environment["VIBE_SPEECH_PHASE"]
  static let variant: DictationModelVariant =
    environment["VIBE_SPEECH_VARIANT"] == "large" ? .largeTurbo : .small

  static func transcriber() throws -> WhisperCppTranscriber {
    let folder = try #require(environment["VIBE_SPEECH_MODELS"])
    return WhisperCppTranscriber(directory: URL(fileURLWithPath: folder, isDirectory: true))
  }

  static func recording(_ name: String) throws -> [Float] {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures").appendingPathComponent(name + ".wav")
    return try #require(WaveFile(try Data(contentsOf: file))?.heard)
  }

  /// The words of `text`, without case, accents or punctuation.
  static func words(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .split { !$0.isLetter }.map(String.init)
  }

  static func expectEnglish(_ text: String) {
    let heard = words(text).joined(separator: " ")
    #expect(heard.contains("ask not what your country can do for you"), "\(text)")
  }

  static func expectFrench(
    _ text: String,
    expected: [String] = ["certain", "renard", "gascon", "normand", "raisins", "murs"]
  ) {
    let heard = Set(words(text))
    let found = expected.filter { word in heard.contains { $0.hasPrefix(word) } }
    #expect(found.count >= 4, "\(found) in “\(text)”")
  }

  @Test(
    "The model is downloaded as the application does it, and verified",
    .enabled(if: phase == "download"))
  func download() async throws {
    let transcriber = try Self.transcriber()
    try await transcriber.download(Self.variant) { _ in }
    #expect(transcriber.installedSize(of: Self.variant) == Self.variant.downloadSize)
  }

  @Test("French and English are understood without a network", .enabled(if: phase == "offline"))
  func offline() async throws {
    // The claim itself: this process reaches nothing.
    let address = try #require(URL(string: "https://huggingface.co"))
    await #expect(throws: (any Error).self) { try await URLSession.shared.data(from: address) }
    let transcriber = try Self.transcriber()
    let clock = ContinuousClock()
    let loading = try await clock.measure { try await transcriber.prepare(Self.variant) }
    print("SPEECH \(Self.variant): loaded in \(loading)")
    for (name, language) in [
      ("english", "en"), ("french", "fr"), ("english", nil), ("french", nil),
    ] as [(String, String?)] {
      let samples = try Self.recording(name)
      var text = ""
      let time = try await clock.measure {
        text = try await transcriber.transcribe(
          samples, with: Self.variant, language: language,
          prompt: DictationTranscript.prompt(
            projectName: "Polyvibe", branch: "main", fileNames: ["Package.swift"]))
      }
      print("SPEECH \(Self.variant) \(name) \(language ?? "auto") in \(time): \(text)")
      if name == "english" { Self.expectEnglish(text) } else { Self.expectFrench(text) }
    }
  }

  @MainActor
  private func dictate(_ recorder: any AudioRecording, for time: Duration, language: String?)
    async throws -> String
  {
    let store = InMemoryDictationSettingsStore(
      settings: DictationSettings(variant: Self.variant, language: language))
    let dictation = DictationController(
      transcriber: try Self.transcriber(), recorder: recorder, store: store)
    dictation.transcriptionLimit = .seconds(600)
    let composer = NSObject()
    var inserted = ""
    let request = DictationController.Request(
      owner: ObjectIdentifier(composer), vocabulary: { "Polyvibe" }, insert: { inserted += $0 })
    dictation.toggle(request)
    while dictation.phase == .idle, dictation.problem == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(dictation.problem == nil, "\(String(describing: dictation.problem))")
    try #require(dictation.phase == .recording)
    try await Task.sleep(for: time)
    dictation.toggle(request)
    while dictation.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
    #expect(dictation.problem == nil)
    return inserted
  }

  @MainActor
  @Test("What a simulated microphone hears is inserted", .enabled(if: phase == "offline"))
  func dictation() async throws {
    let french = RecordedMicrophone(samples: try Self.recording("french"))
    Self.expectFrench(
      try await dictate(DesktopMicrophone(source: french), for: .seconds(12), language: nil))
    let english = RecordedMicrophone(samples: try Self.recording("english"))
    Self.expectEnglish(
      try await dictate(DesktopMicrophone(source: english), for: .seconds(12), language: "en"))
  }

  #if os(Linux)
    /// PulseAudio itself, its default input the monitor of an output nobody hears: the recording
    /// is played into it by `paplay`, and heard by the application's own microphone.
    @MainActor
    @Test(
      "The sound server's microphone is heard",
      .enabled(if: phase == "offline" && environment["VIBE_SPEECH_PULSE"] == "server"))
    func pulse() async throws {
      let player = Process()
      player.executableURL = URL(fileURLWithPath: "/usr/bin/paplay")
      player.arguments = [
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .appendingPathComponent("Fixtures/french.wav").path
      ]
      defer { if player.isRunning { player.terminate() } }
      let playing = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(500))
        try player.run()
      }
      let text = try await dictate(DesktopMicrophone(), for: .seconds(13), language: "fr")
      try await playing.value
      Self.expectFrench(text)
    }
  #endif

  /// What the machine answers without a recording in the microphone's place: the test's run says
  /// what it set up.
  @Test(
    "The system's microphone answers as it is",
    .enabled(if: environment["VIBE_SPEECH_MICROPHONE"] != nil))
  func systemMicrophone() async {
    let (answers, given) = AsyncStream.makeStream(of: MicrophoneAnswer.self)
    let stop = SystemMicrophone().open { event in
      if case .opened(let answer) = event { given.yield(answer) }
    }
    var answer: MicrophoneAnswer?
    for await first in answers {
      answer = first
      break
    }
    stop?()
    #expect(answer.map { "\($0)" } == Self.environment["VIBE_SPEECH_MICROPHONE"])
  }

  #if os(Windows)
    @Test("What the voice of Windows says is understood", .enabled(if: phase == "offline"))
    func voice() async throws {
      let wave = try await WindowsSpeechSynthesizer.synthesize(
        "Ask not what your country can do for you.", language: .english)
      print("SPEECH voice: \(wave.rate) Hz, \(wave.channels) channel(s), \(wave.duration) s")
      let text = try await Self.transcriber().transcribe(
        wave.resampledForWhisper, with: Self.variant, language: "en", prompt: "")
      Self.expectEnglish(text)
    }
  #endif
}

extension WaveFile {
  /// Every nth sample of the first channel: enough of a resampling for a voice.
  var resampledForWhisper: [Float] {
    let step = Double(rate) / 16_000
    let count = Int(Double(samples.count / channels) / step)
    return (0..<count).map { Float(samples[Int(Double($0) * step) * channels]) / 32_768 }
  }
}
