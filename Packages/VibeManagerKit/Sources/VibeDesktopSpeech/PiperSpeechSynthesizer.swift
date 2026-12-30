#if os(Linux)
  import Foundation
  import VibeApplication
  import VibeProcess

  /// The voices of Piper (#511), a program of its own run by the system's Python: the text goes in,
  /// its sound comes out, and neither is ever written to the disk. Nothing of it is part of Polyvibe; it is downloaded when the user asks
  /// for it in Settings, kept in one folder, and deleted with it.
  ///
  /// The voice is the one of the language chosen: the names of `SpeechVoice` are the Mac's model's.
  public final class PiperSpeechSynthesizer: SpeechSynthesizing, @unchecked Sendable {
    enum Failure: Error, Equatable {
      case noPython
      /// No voice for this language, or not downloaded.
      case noVoice
      case unpacking
      case failed
    }

    typealias Fetch =
      @Sendable (DownloadableFile, URL, @escaping @Sendable (Double) -> Void) async throws -> Void

    private let directory: URL
    private let speaker: any SpeechPlaying
    private let fetch: Fetch
    private let lock = NSLock()
    private var language = SpeechLanguage.english
    /// The first is used; one that turns out not to run is dropped before anything is downloaded.
    private var pythons: [PiperPython]
    /// What the download under way, or the last one, put on the disk.
    private var added: [URL] = []

    public convenience init(directory: URL, environment: [String: String]) {
      self.init(
        directory: directory,
        pythons: PiperPython.all(environment: environment), speaker: SystemSpeaker())
    }

    init(
      directory: URL, pythons: [PiperPython], speaker: any SpeechPlaying,
      fetch: @escaping Fetch = { try await ModelDownload.fetch($0, to: $1, progress: $2) }
    ) {
      self.directory = directory
      self.pythons = pythons
      self.speaker = speaker
      self.fetch = fetch
      // What a launch that ended in the middle of a download left.
      let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
      for name in names
      where name.hasPrefix(Self.stagingPrefix)
        || name.hasSuffix("." + ModelDownload.partialExtension)
      {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
      }
    }

    private var python: PiperPython? { lock.withLock { pythons.first } }

    // MARK: - What it is

    public var languages: [SpeechLanguage] {
      SpeechLanguage.allCases.filter { PiperRelease.voices[$0] != nil }
    }

    public var program: SpeechProgram? {
      let voice = PiperRelease.voices[lock.withLock { language }]
      return SpeechProgram(
        name: "Piper", license: "GPL-3.0", sources: "pypi.org, huggingface.co",
        voice: voice.map { "\($0.name) (\($0.license))" },
        missing: python == nil ? "Python \(PiperRelease.pythons.joined(separator: ", "))" : nil)
    }

    public func choose(_ language: SpeechLanguage) {
      lock.withLock { self.language = language }
    }

    // MARK: - On the disk

    private static let stagingPrefix = "unpacking-"
    /// In the program's folder: what it weighs, counted once.
    private static let sizeFile = "polyvibe-size"

    /// One for each version of Python: a system updated to another downloads it again.
    private func programFolder(_ python: PiperPython) -> URL {
      directory.appendingPathComponent(
        "piper-\(PiperRelease.version)-python\(python.version)", isDirectory: true)
    }

    private func programSize(_ python: PiperPython) -> Int64? {
      let file = programFolder(python).appendingPathComponent(Self.sizeFile)
      return (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int64($0) }
    }

    private func file(_ file: DownloadableFile) -> URL {
      directory.appendingPathComponent(file.url.lastPathComponent)
    }

    private func isInstalled(_ voice: PiperRelease.Voice) -> Bool {
      [voice.model, voice.configuration].allSatisfy {
        FileManager.default.fileExists(atPath: file($0).path)
      }
    }

    /// Everything of it, the voices of the other languages too: what deleting it gives back.
    public func installedSize() -> Int64? {
      guard let python, let program = programSize(python),
        let voice = PiperRelease.voices[lock.withLock { language }], isInstalled(voice)
      else { return nil }
      return PiperRelease.voices.values.filter(isInstalled).reduce(program) { $0 + $1.size }
    }

    /// All that deleting it would give back, even when it cannot read: another language chosen, or
    /// the Python it was downloaded for gone.
    public func storedSize() -> Int64? {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
      guard !names.isEmpty else { return nil }
      let programs = names.compactMap { name in
        try? String(
          contentsOf: directory.appendingPathComponent(name).appendingPathComponent(Self.sizeFile),
          encoding: .utf8)
      }
      return PiperRelease.voices.values.filter(isInstalled)
        .reduce(programs.compactMap { Int64($0) }.reduce(0, +)) { $0 + $1.size }
    }

    /// What is missing for the language chosen: the voice alone once the program is there.
    public var downloadSize: Int64 {
      missing(for: lock.withLock { language }).reduce(0) { $0 + $1.size }
    }

    private func missing(for language: SpeechLanguage) -> [DownloadableFile] {
      guard let python else { return [] }
      let packages =
        programSize(python) == nil ? PiperRelease.packages(python: python.version) ?? [] : []
      let voice = PiperRelease.voices[language].map { [$0.model, $0.configuration] } ?? []
      return packages
        + voice.filter { !FileManager.default.fileExists(atPath: file($0).path) }
    }

    public func download(progress: @escaping @Sendable (Double) -> Void) async throws {
      let python = try await workingPython()
      let language = lock.withLock {
        added = []
        return self.language
      }
      guard let voice = PiperRelease.voices[language] else { throw Failure.noVoice }
      let files = missing(for: language)
      let total = Double(max(files.reduce(0) { $0 + $1.size }, 1))
      var mine: [URL] = []
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var done: Int64 = 0
        /// One file after the other, told as one download.
        func fetchAll(_ files: [DownloadableFile], into folder: URL) async throws {
          for file in files {
            let before = Double(done)
            try await fetch(file, folder.appendingPathComponent(file.url.lastPathComponent)) {
              progress(min((before + $0 * Double(file.size)) / total, 0.999))
            }
            done += file.size
          }
        }
        let voiceFiles = files.filter {
          $0.url == voice.model.url || $0.url == voice.configuration.url
        }
        mine = voiceFiles.map(file)
        lock.withLock { added = mine }
        if programSize(python) == nil {
          let packages = files.filter { file in !voiceFiles.contains { $0.url == file.url } }
          let staging = directory.appendingPathComponent(
            Self.stagingPrefix + UUID().uuidString, isDirectory: true)
          let program = staging.appendingPathComponent("program", isDirectory: true)
          defer { try? FileManager.default.removeItem(at: staging) }
          try FileManager.default.createDirectory(at: program, withIntermediateDirectories: true)
          try await fetchAll(packages, into: staging)
          try await unpack(
            packages.map { staging.appendingPathComponent($0.url.lastPathComponent) },
            into: program, with: python)
          try Task.checkCancellation()
          // Those of another version of Piper or of Python: of no use any more.
          for name in try FileManager.default.contentsOfDirectory(atPath: directory.path)
          where name.hasPrefix("piper-") {
            throwAway(directory.appendingPathComponent(name))
          }
          let destination = programFolder(python)
          mine.append(destination)
          lock.withLock { added = mine }
          try FileManager.default.moveItem(at: program, to: destination)
        }
        try await fetchAll(voiceFiles, into: directory)
        try Task.checkCancellation()
      } catch {
        // Its own list: a cancellation may have emptied the other before the last file came.
        for item in mine { throwAway(item) }
        lock.withLock { added = [] }
        throw error
      }
      progress(1)
      // The first run is the slowest, Python compiling the packages: now rather than at the first
      // answer. If it fails, reading will say so.
      _ = try? await synthesize("1", language: language)
    }

    /// The first Python that runs; the others are forgotten, and `program` says none is left.
    private func workingPython() async throws -> PiperPython {
      while let python {
        let result = try? await BoundedProcess.run(
          BoundedProcessRequest(
            executablePath: python.path,
            arguments: PiperPython.arguments(script: PiperPython.check, [python.version]),
            environment: environment, timeout: .seconds(20)))
        try Task.checkCancellation()
        if result?.termination == .exited(0) { return python }
        lock.withLock { pythons.removeAll { $0 == python } }
      }
      throw Failure.noPython
    }

    private func unpack(_ archives: [URL], into folder: URL, with python: PiperPython) async throws
    {
      let result = try await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: python.path,
          arguments: PiperPython.arguments(
            script: PiperPython.unpack, [folder.path] + archives.map(\.path)),
          environment: environment, workingDirectoryPath: folder.path, timeout: .seconds(300)))
      guard result.termination == .exited(0) else { throw Failure.unpacking }
      let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
      var size: Int64 = 0
      let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
      while let file = files?.nextObject() as? URL {
        let values = try file.resourceValues(forKeys: Set(keys))
        if values.isRegularFile == true { size += Int64(values.fileSize ?? 0) }
      }
      guard size > 0 else { throw Failure.unpacking }
      try Data(String(size).utf8).write(to: folder.appendingPathComponent(Self.sizeFile))
    }

    /// What the last download added goes; the voices from before stay.
    private func discard() {
      let added = lock.withLock {
        defer { self.added = [] }
        return self.added
      }
      for item in added { throwAway(item) }
    }

    /// Under another name first: a program still ending cannot leave half of itself where it would
    /// be taken for whole. What could not be deleted is by the next launch.
    private func throwAway(_ item: URL) {
      let renamed = directory.appendingPathComponent(Self.stagingPrefix + UUID().uuidString)
      try? FileManager.default.moveItem(at: item, to: renamed)
      try? FileManager.default.removeItem(at: renamed)
    }

    public func removeUnfinishedDownload() async throws { discard() }

    public func remove() async throws {
      lock.withLock { added = [] }
      guard FileManager.default.fileExists(atPath: directory.path) else { return }
      for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
        throwAway(directory.appendingPathComponent(name))
      }
      try FileManager.default.removeItem(at: directory)
    }

    // MARK: - Reading

    public func prepare() async throws {
      // Nothing is kept in memory: each passage is a run of the program.
    }

    public func prepare(voice: SpeechVoice, language: SpeechLanguage) async throws {
      // The same.
    }

    public func speak(_ text: String, voice: SpeechVoice, language: SpeechLanguage) async throws {
      try await SpeechReading.read(text, through: speaker) { [self] passage in
        try await synthesize(passage, language: language)
      }
    }

    /// Cancelled, the program is stopped.
    ///
    /// - Parameter varies: `false` for a test: without its noise, Piper says a sentence the same way
    ///   each time.
    func synthesize(
      _ text: String, language: SpeechLanguage, varies: Bool = true
    ) async throws -> WaveFile {
      guard let python, programSize(python) != nil else { throw Failure.noPython }
      guard let voice = PiperRelease.voices[language], isInstalled(voice) else {
        throw Failure.noVoice
      }
      // The sound comes bare: as a WAVE file, Piper would write it to a temporary file first, which
      // a voice stopped would leave there.
      let rate = try JSONDecoder().decode(
        Configuration.self, from: Data(contentsOf: file(voice.configuration))
      ).audio.sampleRate
      guard rate > 0 else { throw Failure.failed }
      let result = try await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: python.path,
          arguments: PiperPython.arguments(
            script: PiperPython.run,
            [
              programFolder(python).path, "--model", file(voice.model).path, "--config",
              file(voice.configuration).path, "--output-raw",
            ] + (varies ? [] : ["--noise-scale", "0", "--noise-w-scale", "0"])),
          environment: environment, workingDirectoryPath: directory.path,
          // A passage takes a second or two; a processor at its limit, much more.
          timeout: .seconds(120), outputByteLimit: 1 << 26,
          standardInput: BoundedProcessInput(data: Data((Self.plain(text) + "\n").utf8))))
      guard result.termination == .exited(0), !result.outputTruncated else { throw Failure.failed }
      let bytes = [UInt8](result.standardOutput)
      return WaveFile(
        rate: rate, channels: 1,
        samples: stride(from: 0, to: bytes.count - 1, by: 2).map {
          Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
        })
    }

    /// Piper takes what is between doubled brackets for phonemes: a shell's test would be garbled.
    static func plain(_ text: String) -> String {
      // Twice, for three brackets in a row.
      (0..<2).reduce(text) { text, _ in
        text.replacingOccurrences(of: "[[", with: "[ [").replacingOccurrences(of: "]]", with: "] ]")
      }
    }

    /// What Piper's configuration of a voice says of its sound.
    private struct Configuration: Decodable {
      struct Audio: Decodable {
        let sampleRate: Int

        enum CodingKeys: String, CodingKey {
          case sampleRate = "sample_rate"
        }
      }
      let audio: Audio
    }

    /// Nothing of the user's: neither their variables nor their folder.
    private var environment: [String: String] {
      ["PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "HOME": directory.path]
    }
  }
#endif
