import Foundation
import Observation
import VibeApplication

/// The export of a diagnostics archive, from its preview to the file the user saves.
///
/// Nothing leaves the Mac: the archive is built from exactly the text the sheet shows, and it is
/// written where the user chooses, by the user. There is no upload and no mail.
@MainActor
@Observable
public final class DiagnosticsExportModel: Identifiable {
  public enum State: Equatable {
    case collecting
    case ready
    case saved(fileName: String)
    case failed(String)
  }

  public nonisolated let id = UUID()
  public private(set) var state: State = .collecting
  public private(set) var files: [DiagnosticFile] = []
  public private(set) var preview = ""
  public private(set) var createdAt = Date()

  private let archive: @Sendable ([DiagnosticFile], Date) -> Data
  private let diagnostics: Diagnostics

  public init(
    archive: @escaping @Sendable ([DiagnosticFile], Date) -> Data,
    diagnostics: Diagnostics = .disabled
  ) {
    self.archive = archive
    self.diagnostics = diagnostics
  }

  /// Builds the files and their preview from a snapshot.
  public func load(_ snapshot: DiagnosticSnapshot) {
    createdAt = snapshot.createdAt
    files = DiagnosticArchive.files(from: snapshot)
    preview = DiagnosticArchive.preview(of: files)
    state = .ready
  }

  public var suggestedFileName: String {
    DiagnosticArchive.suggestedFileName(at: createdAt)
  }

  public var totalBytes: Int {
    files.reduce(0) { $0 + $1.contents.count }
  }

  /// Writes the archive of the files on screen to `url`, owner only.
  public func save(to url: URL) {
    write(archive(files, createdAt), to: url)
  }

  /// The same, the archive made off the main thread: outside the Mac, compressing the logs takes
  /// long enough for the window to stop answering (#905).
  public func saveInBackground(to url: URL) async {
    let (archive, files, createdAt) = (archive, files, createdAt)
    let data = await Task.detached { archive(files, createdAt) }.value
    write(data, to: url)
  }

  private func write(_ data: Data, to url: URL) {
    do {
      try data.write(to: url, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      diagnostics.record(
        .lifecycle, .notice, "diagnostics.exported",
        ["files": .count(files.count), "bytes": .bytes(data.count)])
      state = .saved(fileName: url.lastPathComponent)
    } catch {
      var fields: [(name: StaticString, value: DiagnosticValue)] = []
      if let code = DiagnosticValue.posixCode(of: error) { fields.append(("errno", code)) }
      diagnostics.log.record(
        DiagnosticEvent(.lifecycle, .error, "diagnostics.exportFailed", fields: fields))
      state = .failed(
        (error as? LocalizedError)?.errorDescription
          ?? String(localized: "The file could not be saved.", bundle: .module))
    }
  }
}
