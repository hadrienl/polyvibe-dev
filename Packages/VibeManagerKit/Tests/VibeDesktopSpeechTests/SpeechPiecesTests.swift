import Foundation
import Testing
import VibeApplication

@testable import VibeDesktopSpeech

@Suite("What dictation and the voice are made of outside the Mac", .timeLimit(.minutes(1)))
struct SpeechPiecesTests {
  @Test("A WAVE file is read whatever chunks it has, and refused when it is not one")
  func waveFile() throws {
    func number(_ value: Int, _ count: Int) -> [UInt8] {
      (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
    let format =
      Array("fmt ".utf8) + number(16, 4) + number(1, 2) + number(2, 2) + number(8_000, 4)
      + number(32_000, 4) + number(4, 2) + number(16, 2)
    // An odd chunk, padded, and a length the stream never corrected.
    let list = Array("LIST".utf8) + number(3, 4) + [1, 2, 3, 0]
    let samples = Array("data".utf8) + number(0xFFFF_FFFF, 4) + [1, 0, 0xFF, 0xFF, 0, 0x80, 2, 0]
    let header = Array("RIFF".utf8) + number(0, 4) + Array("WAVE".utf8)
    let wave = try #require(WaveFile(Data(header + format + list + samples)))
    #expect(wave.rate == 8_000)
    #expect(wave.channels == 2)
    #expect(wave.samples == [1, -1, .min, 2])
    #expect(wave.duration == 2.0 / 8_000)
    #expect(wave.heard == nil)
    #expect(WaveFile(Data(header + samples)) == nil)
    #expect(WaveFile(Data("not a wave file".utf8)) == nil)
    #expect(WaveFile(Data()) == nil)
  }

  @Test("A long text is cut at the ends of its sentences, and loses nothing")
  func passages() {
    #expect(SpeechPassages.split("One.\nTwo.") == ["One.", "Two."])
    #expect(SpeechPassages.split(" \n") == [])
    let sentence = "A sentence of forty characters, or so it is said."
    let text = Array(repeating: sentence, count: 20).joined(separator: " ")
    let passages = SpeechPassages.split(text)
    #expect(passages.count > 2)
    #expect(passages.allSatisfy { $0.count <= SpeechPassages.longest && $0.hasSuffix(".") })
    #expect(passages.joined(separator: " ") == text)
    let japanese = String(repeating: "これは長い文章です。", count: 60)
    #expect(SpeechPassages.split(japanese).count > 1)
    #expect(SpeechPassages.split(japanese).joined() == japanese)
  }

  @MainActor
  @Test("The microphone is known by being tried: refused, missing, or heard")
  func microphone() async throws {
    let refused = DesktopMicrophone(source: RecordedMicrophone(samples: [], answer: .denied))
    #expect(refused.access == .undetermined)
    #expect(await !refused.requestAccess())
    #expect(throws: (any Error).self) { try refused.start() }

    let missing = DesktopMicrophone(source: RecordedMicrophone(samples: [], answer: .missing))
    #expect(await missing.requestAccess())
    #expect(throws: (any Error).self) { try missing.start() }

    // Longer than the test: a loaded runner may look at it late.
    let spoken = [Float](repeating: 0.5, count: 60 * 16_000)
    let microphone = DesktopMicrophone(source: RecordedMicrophone(samples: spoken))
    #expect(await microphone.requestAccess())
    try microphone.start()
    var heard: [Float] = []
    while heard.count < 4_000 {
      heard += microphone.takeSamples()
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(microphone.level == 0.5)
    heard += microphone.stop()
    #expect(heard.allSatisfy { $0 == 0.5 })
    #expect(microphone.level == 0)
    #expect(microphone.stop().isEmpty)
    #expect(microphone.takeSamples().isEmpty)
  }

  @MainActor
  @Test("A sound server that never answers is no microphone, after a while")
  func stuckMicrophone() async {
    let microphone = DesktopMicrophone(
      source: RecordedMicrophone(samples: [], answer: nil), patience: .milliseconds(100))
    #expect(await microphone.requestAccess())
    #expect(throws: (any Error).self) { try microphone.start() }
  }

  /// A microphone that says when it is closed.
  private final class Watched: MicrophoneSource, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    var isClosed: Bool { lock.withLock { closed } }

    func open(_ tell: @escaping @Sendable (MicrophoneEvent) -> Void) -> (@Sendable () -> Void)? {
      let stop = RecordedMicrophone(samples: []).open(tell)
      return {
        stop?()
        self.lock.withLock { self.closed = true }
      }
    }
  }

  @MainActor
  @Test("A microphone opened for a click taken back is closed again")
  func microphoneNotStarted() async throws {
    let source = Watched()
    let microphone = DesktopMicrophone(source: source)
    #expect(await microphone.requestAccess())
    while !source.isClosed { try await Task.sleep(for: .milliseconds(5)) }
    #expect(throws: (any Error).self) { try microphone.start() }
  }

  @MainActor
  @Test("A microphone unplugged says so, and what it heard is kept")
  func lostMicrophone() async throws {
    let spoken = [Float](repeating: 0.5, count: 4_000)
    let microphone = DesktopMicrophone(
      source: RecordedMicrophone(samples: spoken, isLostAtTheEnd: true))
    var isLost = false
    microphone.interrupted = { isLost = true }
    #expect(await microphone.requestAccess())
    try microphone.start()
    while !isLost { try await Task.sleep(for: .milliseconds(5)) }
    #expect(microphone.level == 0)
    #expect(microphone.stop() == spoken)
  }

  @Test("What an interrupted download left is removed at the next launch, and nothing else")
  func leftovers() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSpeech-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["model.bin", "model.bin.1.partial"] {
      try Data([1]).write(to: folder.appendingPathComponent(name))
    }
    _ = WhisperCppTranscriber(directory: folder)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["model.bin"])
  }

  @Test("The models are pinned: a revision of their repository, a hash, the size announced")
  func models() {
    for variant in DictationModelVariant.allCases {
      let file = WhisperCppTranscriber.published(variant)
      #expect(file.url.scheme == "https")
      #expect(file.url.host == "huggingface.co")
      #expect(!file.url.path.contains("/main/"))
      #expect(file.size == variant.downloadSize)
      #expect(file.sha256.count == 64)
    }
  }

  @Test("A file that is no model is refused, not loaded")
  func unreadable() async throws {
    try #require(WhisperCppTranscriber.isSupported)
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSpeech-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bytes = Data(repeating: 7, count: 5_000)
    let transcriber = WhisperCppTranscriber(directory: folder) { variant in
      let published = WhisperCppTranscriber.published(variant)
      return DownloadableFile(url: published.url, size: 5_000, sha256: published.sha256)
    }
    #expect(transcriber.installedSize(of: .small) == nil)
    await #expect(throws: (any Error).self) { try await transcriber.prepare(.small) }
    try bytes.write(to: transcriber.location(of: .small))
    #expect(transcriber.installedSize(of: .small) == 5_000)
    await #expect(throws: (any Error).self) { try await transcriber.prepare(.small) }
    try await transcriber.remove(.small)
    #expect(transcriber.installedSize(of: .small) == nil)
  }
}
