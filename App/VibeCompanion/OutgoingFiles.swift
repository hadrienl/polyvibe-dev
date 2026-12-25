import CompanionCore
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// The files joined in the composer that are more than a photo's few hundred kilobytes (#698): a
/// video, a document. Copied to a folder of the application's, read a chunk at a time when sent —
/// never whole in memory — and deleted once sent or removed; at launch too, as no draft outlives
/// the application.
enum OutgoingFiles {
  static var folder: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Outgoing", isDirectory: true)
  }

  /// The copies a previous run left.
  static func clearAll() {
    try? FileManager.default.removeItem(at: folder)
  }

  /// A copy of `url` under `name`, its extension kept: the picker's own file goes when it returns.
  /// Moved instead when it is the application's own to take — the camera's recording.
  static func keep(_ url: URL, named name: String, moving: Bool = false) throws
    -> RemoteOutgoingFile
  {
    let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let target = directory.appendingPathComponent(RemoteTransfer.safeName(name))
    do {
      if moving {
        try FileManager.default.moveItem(at: url, to: target)
      } else {
        try FileManager.default.copyItem(at: url, to: target)
      }
      let length = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      return RemoteOutgoingFile(name: target.lastPathComponent, file: target, length: length)
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  /// What a paste handed over as a file (#728).
  enum Pasted: Sendable {
    case kept(RemoteOutgoingFile)
    /// Heavier than a message carries: not copied.
    case tooLarge(length: Int)
    case unreadable
  }

  /// A copy, under `name`, of the file a paste hands over as `typeIdentifier`: made while the
  /// clipboard's own copy is there, which goes once read. None above `limit` bytes. Asked from
  /// the main actor, where the paste gave it; copied away from it.
  @MainActor static func keep(
    _ provider: NSItemProvider, as typeIdentifier: String, named name: String, upTo limit: Int
  ) async -> Pasted {
    await withCheckedContinuation { continuation in
      _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
        guard let url, let length = length(of: url) else {
          continuation.resume(returning: .unreadable)
          return
        }
        guard length <= limit else {
          continuation.resume(returning: .tooLarge(length: length))
          return
        }
        continuation.resume(
          returning: (try? keep(url, named: name)).map { .kept($0) } ?? .unreadable)
      }
    }
  }

  /// The size of a file the user picked, before it is copied.
  static func length(of url: URL) -> Int? {
    try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
  }

  /// Deletes the copies of files no longer joined to anything.
  static func discard(_ files: some Sequence<RemoteOutgoingFile>) {
    for file in files {
      guard case .file(let url) = file.content, url.path.hasPrefix(folder.path) else { continue }
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
  }
}

/// A video of the photo library, handed over as a file under its own name and extension: never
/// decoded, never loaded in memory whole.
struct PickedMovie: Transferable {
  let file: RemoteOutgoingFile

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .movie) { received in
      PickedMovie(
        file: try OutgoingFiles.keep(received.file, named: received.file.lastPathComponent))
    }
  }
}
