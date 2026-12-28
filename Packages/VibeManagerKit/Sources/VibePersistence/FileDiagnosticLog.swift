import Foundation
import VibeApplication

#if canImport(Security)
  import Security
#endif
#if canImport(os)
  import os
#endif

/// Where the diagnostics of one copy of the application are written.
public struct DiagnosticsLocation: Hashable, Sendable {
  public let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  /// `~/Library/Logs/Vibe Manager`, where Console.app looks for an application's logs. Outside
  /// the Mac (#488), `Logs` in the data folder on Windows, and the application's folder of
  /// `$XDG_STATE_HOME` on Linux, `~/.local/state` by default, which is where logs go there.
  public static func standard() -> DiagnosticsLocation {
    #if os(Windows)
      return DiagnosticsLocation(
        directory: FileSessionRepository.defaultStoreURL().deletingLastPathComponent()
          .appendingPathComponent("Logs", isDirectory: true))
    #elseif !canImport(Darwin)
      let environment = ProcessInfo.processInfo.environment["XDG_STATE_HOME"] ?? ""
      // The specification ignores a value that is not an absolute path.
      let state =
        environment.hasPrefix("/")
        ? URL(fileURLWithPath: environment, isDirectory: true)
        : URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
          .appendingPathComponent(".local/state", isDirectory: true)
      let folder = FileSessionRepository.defaultStoreURL().deletingLastPathComponent()
        .lastPathComponent
      return DiagnosticsLocation(
        directory: state.appendingPathComponent(folder, isDirectory: true)
          .appendingPathComponent("logs", isDirectory: true))
    #else
      let library =
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Library", isDirectory: true)
      return DiagnosticsLocation(
        directory: library.appendingPathComponent("Logs/Vibe Manager", isDirectory: true))
    #endif
  }

  public var applicationLog: URL { directory.appendingPathComponent("app.jsonl") }
  public var hostLog: URL { directory.appendingPathComponent("host.jsonl") }
  var saltURL: URL { directory.appendingPathComponent(".salt") }

  /// Every log file there is, rotated ones included.
  public func logFiles() -> [URL] {
    ["app", "host"].flatMap { base in
      [
        directory.appendingPathComponent("\(base).1.jsonl"),
        directory.appendingPathComponent("\(base).jsonl"),
      ]
    }
    .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// The key of the session pseudonyms of this Mac: 32 random bytes in `.salt`, `0600`, created
  /// once and never exported. Without it the pseudonyms of the log lead nowhere.
  public func salt() -> Data {
    if let data = try? Data(contentsOf: saltURL), data.count == 32 { return data }
    var bytes = [UInt8](repeating: 0, count: 32)
    #if canImport(Security)
      if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
        bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
      }
    #else
      // The system's generator: `getrandom` on Linux, `BCryptGenRandom` on Windows.
      bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
    #endif
    let data = Data(bytes)
    try? FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    FileManager.default.createFile(
      atPath: saltURL.path, contents: data, attributes: [.posixPermissions: 0o600])
    // Another process may have written its own meanwhile: whichever is on disk is the salt.
    if let written = try? Data(contentsOf: saltURL), written.count == 32 { return written }
    return data
  }
}

/// Whether debug events are kept: `defaults write eu.hadrien.VibeManager DiagnosticsVerbose -bool
/// YES`. Verbose is not indiscreet: debug events are made of the same types as the others.
public enum DiagnosticsVerbosity {
  public static let defaultsKey = "DiagnosticsVerbose"

  public static func minimumLevel(defaults: UserDefaults = .standard) -> DiagnosticLevel {
    defaults.bool(forKey: defaultsKey) ? .debug : .info
  }
}

/// The diagnostics log as JSON lines, one file per process, bounded in size and in age.
///
/// Written in append from one serial queue: a caller never waits for the disk. The file is `0600`
/// in a `0700` folder, flushed to disk only for `error` and `fault`, which are the events a crash
/// that follows would make worth reading. Past `maximumFileSize`, or once its first line is a
/// week old, the file becomes `<name>.1.jsonl`, replacing the previous one, which is also removed
/// once its last line is a week old: nothing older than two weeks is ever kept, and nothing larger
/// than twice `maximumFileSize`.
///
/// A line that cannot be written is counted, and the count is written as an event of its own
/// once writing works again.
public final class FileDiagnosticLog: DiagnosticLog, @unchecked Sendable {
  public static let defaultMaximumFileSize = 5 * 1024 * 1024
  public static let rotationAge: TimeInterval = 7 * 24 * 60 * 60

  private let url: URL
  private let rotatedURL: URL
  private let origin: DiagnosticOrigin
  private let maximumFileSize: Int
  private let now: @Sendable () -> Date
  private let queue = DispatchQueue(label: "com.hadrienl.VibeManager.diagnostics")

  private let lock = NSLock()
  // Under `lock`.
  private var minimumLevel: DiagnosticLevel
  private var isDetailed = false

  // Only touched on `queue`.
  private var file: AppendOnlyFile?
  private var size = 0
  private var openedAt: Date?
  private var dropped = 0

  public init(
    url: URL,
    origin: DiagnosticOrigin,
    minimumLevel: DiagnosticLevel = .info,
    maximumFileSize: Int = FileDiagnosticLog.defaultMaximumFileSize,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.url = url
    rotatedURL = url.deletingPathExtension().appendingPathExtension("1.jsonl")
    self.origin = origin
    self.minimumLevel = minimumLevel
    self.maximumFileSize = maximumFileSize
    self.now = now
  }

  deinit {
    file?.close()
  }

  /// The detailed log (#905): debug events are kept as well, and each line is handed to the system
  /// before `record` returns, so that the last step before a crash is in the file. Slower, hence
  /// only for as long as the user asks.
  public func setDetailed(_ detailed: Bool) {
    lock.withLock {
      minimumLevel = detailed ? .debug : .info
      isDetailed = detailed
    }
  }

  public func record(_ event: DiagnosticEvent) {
    let (minimumLevel, isDetailed) = lock.withLock { (self.minimumLevel, self.isDetailed) }
    guard event.level >= minimumLevel else { return }
    let line = DiagnosticLine.encode(event, origin: origin)
    let durable = event.level >= .error
    if isDetailed {
      queue.sync { self.write(line, durable: durable) }
    } else {
      queue.async { self.write(line, durable: durable) }
    }
  }

  /// Waits for every line recorded so far to be written. For tests and for the export.
  public func flush() {
    queue.sync {}
  }

  private func write(_ line: Data, durable: Bool) {
    guard prepare(for: line.count) else {
      dropped += 1
      return
    }
    if dropped > 0 {
      let report = DiagnosticLine.encode(
        DiagnosticEvent(
          at: now(), .lifecycle, .notice, "diagnostics.linesDropped", ["count": .count(dropped)]),
        origin: origin)
      if append(report) { dropped = 0 }
    }
    guard append(line) else {
      dropped += 1
      return
    }
    if durable { file?.synchronize() }
  }

  private func append(_ data: Data) -> Bool {
    guard let file else { return false }
    let written = file.append(data)
    guard written == data.count else { return false }
    size += written
    return true
  }

  /// Opens the file if needed, and rotates it when this line would take it past its bounds.
  private func prepare(for count: Int) -> Bool {
    if file == nil, !open() { return false }
    let tooOld = openedAt.map { now().timeIntervalSince($0) > Self.rotationAge } ?? false
    if size > 0, size + count > maximumFileSize || tooOld {
      file?.close()
      file = nil
      _ = PlatformFiles.rename(url.path, to: rotatedURL.path)
      if !open() { return false }
    }
    return true
  }

  private func open() -> Bool {
    let directory = url.deletingLastPathComponent()
    try? FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    removeStaleRotation()
    guard let file = AppendOnlyFile.open(url) else { return false }
    self.file = file
    if let (size, birth) = file.sizeAndBirth() {
      self.size = size
      // The first line's date is the file's birth: a file carried over from last week rotates at
      // its first write. Only the Mac's file system keeps a birth date the system call gives; the
      // others read it from the first line.
      openedAt = size == 0 ? now() : birth ?? Self.firstLineDate(of: url) ?? now()
    } else {
      size = 0
      openedAt = now()
    }
    return true
  }

  /// The date the first line of `url` was written: its `at`.
  static func firstLineDate(of url: URL) -> Date? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let head = try? handle.read(upToCount: 4096),
      let line = head.split(separator: 0x0A, maxSplits: 1).first,
      let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
      let at = object["at"] as? String
    else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: at)
  }

  private func removeStaleRotation() {
    guard
      let attributes = try? FileManager.default.attributesOfItem(atPath: rotatedURL.path),
      let modified = attributes[.modificationDate] as? Date,
      now().timeIntervalSince(modified) > Self.rotationAge
    else { return }
    try? FileManager.default.removeItem(at: rotatedURL)
  }
}

#if canImport(os)
  /// Every event in the unified log as well, under `eu.hadrien.VibeManager`, one category per
  /// module, for Console.app and Instruments. Marked public: its content is safe by construction.
  public struct OSLogDiagnosticLog: DiagnosticLog {
    public static let subsystem = "eu.hadrien.VibeManager"

    private let minimumLevel: DiagnosticLevel

    public init(minimumLevel: DiagnosticLevel = .info) {
      self.minimumLevel = minimumLevel
    }

    public func record(_ event: DiagnosticEvent) {
      guard event.level >= minimumLevel else { return }
      let logger = Logger(subsystem: Self.subsystem, category: event.category.rawValue)
      let name = event.nameText
      let fields = DiagnosticLine.summary(event)
      switch event.level {
      case .debug: logger.debug("\(name, privacy: .public) \(fields, privacy: .public)")
      case .info: logger.info("\(name, privacy: .public) \(fields, privacy: .public)")
      case .notice: logger.notice("\(name, privacy: .public) \(fields, privacy: .public)")
      case .error: logger.error("\(name, privacy: .public) \(fields, privacy: .public)")
      case .fault: logger.fault("\(name, privacy: .public) \(fields, privacy: .public)")
      }
    }
  }
#endif

extension Diagnostics {
  /// The diagnostics of one process of the application: a file in `location`, the unified log,
  /// and pseudonyms keyed by the salt of this Mac.
  public static func standard(
    location: DiagnosticsLocation,
    origin: DiagnosticOrigin,
    minimumLevel: DiagnosticLevel = DiagnosticsVerbosity.minimumLevel()
  ) -> (Diagnostics, FileDiagnosticLog) {
    let file = FileDiagnosticLog(
      url: origin == .app ? location.applicationLog : location.hostLog,
      origin: origin,
      minimumLevel: minimumLevel)
    #if canImport(os)
      let log = FanOutDiagnosticLog([file, OSLogDiagnosticLog(minimumLevel: minimumLevel)])
    #else
      // No unified log outside the Mac: the file is the diagnostics (#488).
      let log = FanOutDiagnosticLog([file])
    #endif
    return (
      Diagnostics(log: log, pseudonym: SessionPseudonymizer(salt: location.salt())), file
    )
  }
}
