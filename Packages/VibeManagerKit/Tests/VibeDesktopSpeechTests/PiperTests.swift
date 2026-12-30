#if os(Linux)
  import Foundation
  import Testing
  import VibeApplication

  @testable import VibeDesktopSpeech

  /// Piper downloaded, run, stopped and deleted (#511), with a script in Python's place and files
  /// made up in the network's.
  @Suite("Reading aloud with Piper", .serialized, .timeLimit(.minutes(1)))
  struct PiperTests {
    private final class Speaker: SpeechPlaying, @unchecked Sendable {
      private let lock = NSLock()
      private var played = 0
      var count: Int { lock.withLock { played } }
      func play(_ wave: WaveFile) async throws { lock.withLock { played += 1 } }
    }

    /// Writes a small file for each asked for, but fails, or never ends, on those whose name has
    /// the words set.
    private final class Network: @unchecked Sendable {
      private let lock = NSLock()
      private var names: [String] = []
      private var failing: String?
      private var hanging: String?
      var asked: [String] { lock.withLock { names } }
      func set(failing: String? = nil, hanging: String? = nil) {
        lock.withLock {
          self.failing = failing
          self.hanging = hanging
          names = []
        }
      }
      func fetch(
        _ file: DownloadableFile, to destination: URL, progress: @Sendable (Double) -> Void
      ) async throws {
        let name = file.url.lastPathComponent
        let (fails, hangs) = lock.withLock {
          names.append(name)
          return (failing.map(name.contains) ?? false, hanging.map(name.contains) ?? false)
        }
        progress(0.5)
        if fails { throw ModelDownload.Failure.corrupted }
        if hangs { try await Task.sleep(for: .seconds(600)) }
        try Data(#"{"audio": {"sample_rate": 16000}}"#.utf8).write(to: destination)
      }
    }

    private final class Steps: @unchecked Sendable {
      private let lock = NSLock()
      private var values: [Double] = []
      var all: [Double] { lock.withLock { values } }
      func append(_ value: Double) { lock.withLock { values.append(value) } }
    }

    private struct Machine {
      let root: URL
      let network = Network()
      let speaker = Speaker()
      var directory: URL { root.appendingPathComponent("Piper", isDirectory: true) }

      /// - Parameter reads: what the script does in Piper's place.
      init(reads: String) throws {
        root = FileManager.default.temporaryDirectory
          .appendingPathComponent("VibePiper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // `-I -S -X utf8 -c <script> <folder> …`: unpacking, or reading.
        let script = """
          #!/bin/sh
          [ "$1 $2 $3 $4 $5" = "-I -S -X utf8 -c" ] || exit 9
          case "$6" in
            *version_info*) [ "$7" = 3.12 ] ;;
            *zipfile*) echo unpacked > "$7/piper_tts.py" ;;
            *) \(reads) ;;
          esac
          """
        let python = root.appendingPathComponent("python")
        try Data(script.utf8).write(to: python)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: python.path)
      }

      func synthesizer(hasPython: Bool = true) -> PiperSpeechSynthesizer {
        PiperSpeechSynthesizer(
          directory: directory,
          pythons: [PiperPython(path: "/usr/bin/false", version: "3.12")]
            + (hasPython
              ? [PiperPython(path: root.appendingPathComponent("python").path, version: "3.12")]
              : []),
          speaker: speaker,
          fetch: { [network] in try await network.fetch($0, to: $1, progress: $2) })
      }

      var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
      }

      func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private static let recording = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/english.wav").path
    private static let speaks = "cat > /dev/null; cat '\(recording)'"
    private static let program = "piper-1.9.2-python3.12"
    private static let french = ["fr_FR-siwis-medium.onnx", "fr_FR-siwis-medium.onnx.json"]

    @Test("The program and a voice are downloaded, then each other language its voice alone")
    func downloads() async throws {
      let machine = try Machine(reads: Self.speaks)
      defer { machine.remove() }
      let piper = machine.synthesizer()
      piper.choose(.french)
      #expect(piper.installedSize() == nil)
      #expect(piper.downloadSize > 140_000_000)
      #expect(piper.program?.missing == nil)
      #expect(piper.program?.voice == "siwis (CC BY 4.0)")
      let steps = Steps()
      try await piper.download { steps.append($0) }
      #expect(machine.network.asked.count == 9)
      #expect(steps.all == steps.all.sorted())
      #expect(steps.all.last == 1)
      #expect(steps.all.dropLast().allSatisfy { $0 < 1 })
      #expect(machine.files == Self.french + [Self.program])
      #expect(piper.downloadSize == 0)
      let size = try #require(piper.installedSize())
      try await piper.speak("One.\nTwo.", voice: .serena, language: .french)
      #expect(machine.speaker.count == 2)

      piper.choose(.english)
      #expect(piper.installedSize() == nil)
      #expect(piper.storedSize() == size)
      #expect((60_000_000..<70_000_000).contains(piper.downloadSize))
      await #expect(throws: PiperSpeechSynthesizer.Failure.noVoice) {
        try await piper.speak("One.", voice: .serena, language: .english)
      }
      machine.network.set()
      try await piper.download { _ in }
      #expect(machine.network.asked.count == 2)
      #expect(try #require(piper.installedSize()) > size)
      // Found again by the next launch.
      let next = machine.synthesizer()
      next.choose(.french)
      #expect(next.installedSize() == piper.installedSize())
      try await piper.remove()
      #expect(machine.files.isEmpty)
      #expect(next.installedSize() == nil)
    }

    @Test("A download that fails or is cancelled leaves what was there before, and nothing else")
    func interrupted() async throws {
      let machine = try Machine(reads: Self.speaks)
      defer { machine.remove() }
      let piper = machine.synthesizer()
      piper.choose(.french)
      for broken in ["numpy", "siwis"] {
        machine.network.set(failing: broken)
        await #expect(throws: ModelDownload.Failure.corrupted) {
          try await piper.download { _ in }
        }
        #expect(machine.files.isEmpty)
      }
      machine.network.set()
      try await piper.download { _ in }
      let before = machine.files

      piper.choose(.english)
      machine.network.set(hanging: "ljspeech")
      let task = Task { try await piper.download { _ in } }
      while machine.network.asked.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
      task.cancel()
      await #expect(throws: (any Error).self) { try await task.value }
      try await piper.removeUnfinishedDownload()
      #expect(machine.files == before)
      // Cancelled once it was all there, while the first run was under way.
      machine.network.set()
      try await piper.download { _ in }
      try await piper.removeUnfinishedDownload()
      #expect(machine.files == before)
    }

    @Test("What a launch cut short left is removed by the next")
    func leftovers() throws {
      let machine = try Machine(reads: Self.speaks)
      defer { machine.remove() }
      let staging = machine.directory.appendingPathComponent("unpacking-1", isDirectory: true)
      try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
      try Data().write(to: machine.directory.appendingPathComponent("voice.onnx.1.partial"))
      _ = machine.synthesizer()
      #expect(machine.files.isEmpty)
    }

    @Test("Without a Python it can use, it says which and downloads nothing")
    func noPython() async throws {
      let machine = try Machine(reads: Self.speaks)
      defer { machine.remove() }
      let piper = machine.synthesizer(hasPython: false)
      #expect(piper.program?.missing == nil)
      #expect(piper.installedSize() == nil)
      await #expect(throws: PiperSpeechSynthesizer.Failure.noPython) {
        try await piper.download { _ in }
      }
      #expect(machine.network.asked.isEmpty)
      // The one there does not run: known once tried.
      #expect(piper.program?.missing == "Python 3.12, 3.13, 3.14")
      #expect(piper.storedSize() == nil)
    }

    @Test("Doubled brackets are read as text, not as phonemes")
    func brackets() {
      #expect(
        PiperSpeechSynthesizer.plain("Use [[ -f a ]] or a[0].") == "Use [ [ -f a ] ] or a[0].")
      #expect(!PiperSpeechSynthesizer.plain("[[[[a]]]]").contains("[["))
    }

    @Test("Stopped, the program is stopped with it; failing, it is an error")
    func stops() async throws {
      let machine = try Machine(reads: #"echo $$ > "$7/../pid"; exec sleep 600"#)
      defer { machine.remove() }
      let piper = machine.synthesizer()
      piper.choose(.french)
      // Its first run never ends: cancelled, the download has gone to its end.
      let download = Task { try await piper.download { _ in } }
      let pid = machine.directory.appendingPathComponent("pid")
      func started() async throws -> Int32 {
        while true {
          if let text = try? String(contentsOf: pid, encoding: .utf8),
            let number = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
          {
            try FileManager.default.removeItem(at: pid)
            return number
          }
          try await Task.sleep(for: .milliseconds(5))
        }
      }
      _ = try await started()
      download.cancel()
      try await download.value
      let reading = Task {
        try await piper.speak("One.\nTwo.", voice: .serena, language: .french)
      }
      let running = try await started()
      reading.cancel()
      await #expect(throws: (any Error).self) { try await reading.value }
      for _ in 0..<400 where kill(running, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
      #expect(kill(running, 0) != 0)
      #expect(machine.speaker.count == 0)

      let failing = try Machine(reads: "cat > /dev/null; exit 1")
      defer { failing.remove() }
      let broken = failing.synthesizer()
      broken.choose(.french)
      try await broken.download { _ in }
      await #expect(throws: PiperSpeechSynthesizer.Failure.failed) {
        try await broken.speak("One.", voice: .serena, language: .french)
      }
    }
  }

  /// Piper itself, with the system's Python, in the folder `VIBE_SPEECH_PIPER` names: downloaded
  /// by a first run, then run without a network. Not run otherwise.
  @Suite("Reading aloud with the real Piper", .serialized, .timeLimit(.minutes(10)))
  struct RealPiperTests {
    static let environment = ProcessInfo.processInfo.environment
    static let folder = environment["VIBE_SPEECH_PIPER"]
    static let phase = folder == nil ? nil : WhisperTests.phase

    private static func piper() throws -> PiperSpeechSynthesizer {
      PiperSpeechSynthesizer(
        directory: URL(fileURLWithPath: try #require(folder), isDirectory: true),
        environment: environment)
    }

    @Test("Every voice is downloaded, verified and unpacked", .enabled(if: phase == "download"))
    func download() async throws {
      let piper = try Self.piper()
      #expect(piper.program?.missing == nil)
      for language in piper.languages {
        piper.choose(language)
        print("SPEECH piper \(language): \(piper.downloadSize) bytes to download")
        try await piper.download { _ in }
        print("SPEECH piper \(language): \(piper.installedSize() ?? -1) bytes on disk")
        #expect(piper.downloadSize == 0)
      }
    }

    @Test(
      "Offline, every voice speaks, and Whisper understands French and English",
      .enabled(if: phase == "offline"))
    func offline() async throws {
      let piper = try Self.piper()
      let clock = ContinuousClock()
      for language in piper.languages {
        var wave: WaveFile?
        let time = try await clock.measure {
          wave = try await piper.synthesize("1, 2, 3, 4, 5.", language: language)
        }
        let duration = try #require(wave).duration
        print("SPEECH piper \(language): \(duration) s of speech in \(time)")
        #expect(duration > 0.8)
      }
      func heard(_ text: String, _ language: SpeechLanguage) async throws -> String {
        let wave = try await piper.synthesize(text, language: language, varies: false)
        let heard = try await WhisperTests.transcriber().transcribe(
          wave.resampledForWhisper, with: WhisperTests.variant, language: language.code, prompt: "")
        print("SPEECH piper \(language) understood: \(heard)")
        return heard
      }
      // Said the same way each time: as it usually speaks, Piper never says a sentence twice alike,
      // and Whisper misheard some of its readings.
      WhisperTests.expectEnglish(
        try await heard("Ask not what your country can do for you.", .english))
      // Everyday words: Whisper lost the rare ones of a fable.
      WhisperTests.expectFrench(
        try await heard(
          "Bonjour, demain matin nous irons au marché acheter du pain et des pommes.", .french),
        expected: ["bonjour", "demain", "matin", "marche", "pain", "pommes"])
    }

    /// The sound server as the test's run set it up: `ready`, its output heard by nobody, or
    /// `missing`.
    @Test("The speakers play, stop, or are said missing", .enabled(if: speakers != nil))
    func speaker() async throws {
      let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/english.wav")
      let wave = try #require(WaveFile(try Data(contentsOf: file)))
      let clock = ContinuousClock()
      guard Self.speakers == "ready" else {
        await #expect(throws: SystemSpeaker.Failure.noOutput) {
          try await SystemSpeaker().play(wave)
        }
        return
      }
      let whole = try await clock.measure { try await SystemSpeaker().play(wave) }
      #expect(whole > .seconds(wave.duration * 0.8))
      let task = Task { try await SystemSpeaker().play(wave) }
      try await Task.sleep(for: .seconds(1))
      let stop = await clock.measure {
        task.cancel()
        _ = await task.result
      }
      print("SPEECH speakers: \(wave.duration) s played in \(whole), stopped in \(stop)")
      #expect(stop < .milliseconds(600))
    }
    static let speakers = environment["VIBE_SPEECH_SPEAKERS"]
  }
#endif
