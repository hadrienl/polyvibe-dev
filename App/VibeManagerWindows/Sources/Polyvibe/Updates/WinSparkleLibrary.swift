#if os(Windows)
  import CWinSparkle
  import Foundation
  import VibeDesktopComposition

  /// WinSparkle's library, from the package (#515).
  @MainActor
  final class WinSparkleLibrary: WinSparkleEngine {
    /// What C calls has no context of its own: there is one WinSparkle in a process.
    nonisolated(unsafe) private static var events: (@Sendable (WinSparkleEvent) -> Void)?

    func start(
      _ configuration: WinSparkleConfiguration,
      events: @escaping @Sendable (WinSparkleEvent) -> Void
    ) -> Bool {
      guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else {
        return false
      }
      Self.events = events
      let library = Self.path(folder.appendingPathComponent("WinSparkle.dll").path)
      return Self.wide(library) { library in
        Self.wide(configuration.version) { version in
          Self.wide(configuration.build) { build in
            polyvibe_sparkle_start(
              library, configuration.feed.absoluteString, configuration.publicKey, version, build,
              configuration.registryPath, configuration.language
            ) { event, path in
              WinSparkleLibrary.received(event, path)
            } != 0
          }
        }
      }
    }

    nonisolated private static func received(
      _ event: PolyvibeSparkleEvent, _ path: UnsafePointer<UInt16>?
    ) {
      if event == PolyvibeSparkleInstaller, let path {
        events?(.installer(path: String(decodingCString: path, as: UTF16.self)))
      } else {
        events?(event == PolyvibeSparkleFailed ? .failed : .ended)
      }
    }

    func setFeed(_ feed: URL) { polyvibe_sparkle_set_feed(feed.absoluteString) }

    var lastCheck: Date? {
      let seconds = polyvibe_sparkle_last_check()
      return seconds > 0 ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil
    }

    func check() { polyvibe_sparkle_check() }
    func checkQuietly() { polyvibe_sparkle_check_quietly() }

    var program: String { Self.path(Bundle.main.executableURL?.path ?? "") }
    /// Its uninstaller is beside it.
    var isInstalled: Bool {
      guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else {
        return false
      }
      return FileManager.default.fileExists(
        atPath: folder.appendingPathComponent("unins000.exe").path)
    }

    func installer(at path: String) -> WinSparkleInstaller? {
      guard let product = Self.text("ProductVersion", of: path),
        let file = Self.text("FileVersion", of: path)
      else { return nil }
      return WinSparkleInstaller(product: product, file: file)
    }

    func run(installer path: String, arguments: [String]) -> Bool {
      // No path has a quote, nor does any of Polyvibe's own words, and none ends by a backslash.
      let line = ([path] + arguments).map { "\"\($0)\"" }.joined(separator: " ")
      return Self.wide(path) { path in
        Self.wide(line) { polyvibe_program_run(path, $0) != 0 }
      }
    }

    private static func text(_ name: String, of path: String) -> String? {
      var buffer = [UInt16](repeating: 0, count: 256)
      let found = wide(path) { path in
        wide(name) { polyvibe_program_text(path, $0, &buffer, Int32(buffer.count)) }
      }
      return found != 0 ? String(decodingCString: buffer, as: UTF16.self) : nil
    }

    private static func path(_ path: String) -> String {
      path.replacingOccurrences(of: "/", with: "\\")
    }

    private static func wide<Result>(
      _ text: String, _ body: (UnsafePointer<UInt16>) -> Result
    ) -> Result {
      text.withCString(encodedAs: UTF16.self, body)
    }
  }
#endif
