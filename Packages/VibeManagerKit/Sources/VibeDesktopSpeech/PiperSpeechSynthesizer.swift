#if os(Linux)
  import Foundation
  import VibeApplication
  import VibeProcess

  /// The voices of Piper (#511), a program of its own run by the system's Python: the text goes in,
  /// a WAVE file comes out. Nothing of it is part of Polyvibe; it is downloaded when the user asks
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
    private let python: PiperPython?
    private let speaker: any SpeechPlaying
    private let fetch: Fetch
    private let lock = NSLock()
    private var language = SpeechLanguage.english
    /// What the download under way, or the last one, put on the disk.
    private var added: [URL] = []

    public convenience init(directory: URL, environment: [String: String]) {
      self.init(
        directory: directory,
        python: PiperPython.find(in: PiperPython.folders(environment: environment)),
        speaker: SystemSpeaker())
    }

    init(
      directory: URL, python: PiperPython?, speaker: any SpeechPlaying,
      fetch: @escaping Fetch = { try await ModelDownload.fetch($0, to: $1, progress: $2) }
    ) {
      self.directory = directory
      self.python = python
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
      guard let python else { throw Failure.noPython }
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
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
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
        for item in mine { try? FileManager.default.removeItem(at: item) }
        lock.withLock { added = [] }
        throw error
      }
      progress(1)
      // The first run is the slowest, Python compiling the packages: now rather than at the first
      // answer. If it fails, reading will say so.
      _ = try? await synthesize("1", language: language)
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
      for item in added { try? FileManager.default.removeItem(at: item) }
    }

    public func removeUnfinishedDownload() async throws { discard() }

    public func remove() async throws {
      lock.withLock { added = [] }
      guard FileManager.default.fileExists(atPath: directory.path) else { return }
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
    func synthesize(_ text: String, language: SpeechLanguage) async throws -> WaveFile {
      guard let python, programSize(python) != nil else { throw Failure.noPython }
      guard let voice = PiperRelease.voices[language], isInstalled(voice) else {
        throw Failure.noVoice
      }
      let result = try await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: python.path,
          arguments: PiperPython.arguments(
            script: PiperPython.run,
            [
              programFolder(python).path, "--model", file(voice.model).path, "--config",
              file(voice.configuration).path, "--output-file", "-",
            ]),
          environment: environment, workingDirectoryPath: directory.path,
          // A passage takes a second or two; a processor at its limit, much more.
          timeout: .seconds(120), outputByteLimit: 1 << 26,
          standardInput: BoundedProcessInput(data: Data((text + "\n").utf8))))
      guard result.termination == .exited(0), !result.outputTruncated,
        let wave = WaveFile(result.standardOutput)
      else { throw Failure.failed }
      return wave
    }

    /// Nothing of the user's: neither their variables nor their folder.
    private var environment: [String: String] {
      ["PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "HOME": directory.path]
    }
  }
#endif
