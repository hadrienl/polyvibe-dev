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
              configuration.registryPath, configuration.language,
              configuration.checksAutomatically ? 1 : 0, Int32(configuration.interval)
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

    func setChecks(automatically: Bool, interval: Int) {
      polyvibe_sparkle_set_checks(automatically ? 1 : 0, Int32(interval))
    }

    var lastCheck: Date? {
      let seconds = polyvibe_sparkle_last_check()
      return seconds > 0 ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil
    }

    func check() { polyvibe_sparkle_check() }

    func installer(at path: String) -> WinSparkleInstaller? {
      guard let product = Self.text("ProductVersion", of: path),
        let comments = Self.text("Comments", of: path)
      else { return nil }
      return WinSparkleInstaller(product: product, comments: comments)
    }

    func run(installer path: String, arguments: [String]) -> Bool {
      // The arguments are Polyvibe's own words, without a space or a quote.
      let line = (["\"\(path)\""] + arguments).joined(separator: " ")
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
