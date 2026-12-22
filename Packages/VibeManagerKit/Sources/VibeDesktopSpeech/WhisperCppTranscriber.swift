import CWhisper
import Foundation
import VibeApplication

/// Whisper on this computer, through whisper.cpp (#511): what WhisperKit does on the Mac, on the
/// processor, nothing sent away.
///
/// The models are those whisper.cpp publishes, at a revision of their repository written here with
/// the hash of each: downloaded into the application's own folder when the user asks, checked, and
/// kept. A model in the folder is a model whole.
public final class WhisperCppTranscriber: SpeechTranscribing, @unchecked Sendable {
  enum Failure: Error {
    case notInstalled
    /// The file is there, and Whisper cannot read it.
    case unreadable
    case failed
  }

  /// The models of `ggerganov/whisper.cpp` on Hugging Face (MIT), as they were on 2024-10-29: the
  /// weights of the Mac's variants, compressed to 5 bits.
  static func published(_ variant: DictationModelVariant) -> DownloadableFile {
    let (name, sha256) =
      switch variant {
      case .small:
        (
          "ggml-small-q5_1.bin",
          "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        )
      case .largeTurbo:
        (
          "ggml-large-v3-turbo-q5_0.bin",
          "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
        )
      }
    let revision = "5359861c739e955e79d9a303bcbc70fb988958b1"
    let address = "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(revision)/\(name)"
    guard let url = URL(string: address) else { preconditionFailure("Not an address: \(address)") }
    return DownloadableFile(url: url, size: variant.downloadSize, sha256: sha256)
  }

  /// Whether this computer's processor runs it: AVX2, on x86-64. Without it there is no dictation.
  public static var isSupported: Bool { polyvibe_whisper_is_supported() }

  /// As the Mac's: a longer prompt slows every dictation down.
  private static let promptTokenLimit: Int32 = 48

  /// In seconds. The large model takes the processor several times what it takes the Mac's Neural
  /// Engine: a long dictation is waited for rather than lost, and past this given up on.
  public static let longestTranscription = 600.0

  private let directory: URL
  private let file: @Sendable (DictationModelVariant) -> DownloadableFile
  /// Whisper computes for seconds, out of Swift's own threads; one thing at a time, in order, which
  /// also keeps `loaded` to itself.
  private let queue = DispatchQueue(label: "polyvibe.whisper", qos: .userInitiated)
  private var loaded: (variant: DictationModelVariant, whisper: OpaquePointer)?

  public convenience init(directory: URL) {
    self.init(directory: directory, file: Self.published)
  }

  init(directory: URL, file: @escaping @Sendable (DictationModelVariant) -> DownloadableFile) {
    self.directory = directory
    self.file = file
    // What a download interrupted with the application left: hundreds of megabytes nobody sees.
    for left in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    where left.hasSuffix("." + ModelDownload.partialExtension) {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(left))
    }
  }

  deinit {
    if let loaded { polyvibe_whisper_close(loaded.whisper) }
  }

  func location(of variant: DictationModelVariant) -> URL {
    directory.appendingPathComponent(file(variant).url.lastPathComponent, isDirectory: false)
  }

  public func installedSize(of variant: DictationModelVariant) -> Int64? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: location(of: variant).path)
    guard let size = (attributes?[.size] as? NSNumber)?.int64Value, size == file(variant).size
    else { return nil }
    return size
  }

  public func download(
    _ variant: DictationModelVariant, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try await ModelDownload.fetch(file(variant), to: location(of: variant), progress: progress)
    // Loaded now, as on the Mac: the preparation the user sees next.
    progress(1)
    do {
      try await prepare(variant)
    } catch {
      try? await remove(variant)
      throw error
    }
  }

  public func prepare(_ variant: DictationModelVariant) async throws {
    try await onQueue { _ = try self.whisper(variant) }
  }

  public func transcribe(
    _ samples: [Float], with variant: DictationModelVariant, language: String?, prompt: String
  ) async throws -> String {
    try await onQueue {
      let whisper = try self.whisper(variant)
      guard
        let text = polyvibe_whisper_transcribe(
          whisper, samples, samples.count, language, prompt, Self.promptTokenLimit, Self.threads,
          Self.longestTranscription)
      else { throw Failure.failed }
      defer { polyvibe_whisper_free_text(text) }
      return String(cString: text)
    }
  }

  public func remove(_ variant: DictationModelVariant) async throws {
    try await onQueue {
      if let loaded = self.loaded, loaded.variant == variant {
        polyvibe_whisper_close(loaded.whisper)
        self.loaded = nil
      }
      let file = self.location(of: variant)
      if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.removeItem(at: file)
      }
    }
  }

  /// The model, loaded if it is not: one at a time, the one before let go of first.
  private func whisper(_ variant: DictationModelVariant) throws -> OpaquePointer {
    if let loaded, loaded.variant == variant { return loaded.whisper }
    guard installedSize(of: variant) != nil else { throw Failure.notInstalled }
    if let loaded {
      polyvibe_whisper_close(loaded.whisper)
      self.loaded = nil
    }
    guard let whisper = polyvibe_whisper_open(location(of: variant).path) else {
      throw Failure.unreadable
    }
    loaded = (variant, whisper)
    return whisper
  }

  /// The processor's cores rather than its threads, of which there are twice as many: two threads
  /// on a core compute no faster than one. A few are left to the agents at work.
  private static var threads: Int32 {
    let count = ProcessInfo.processInfo.activeProcessorCount
    return Int32(count <= 4 ? max(count, 1) : min(max(count / 2, 4), 8))
  }

  private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result(catching: work)) }
    }
  }
}
