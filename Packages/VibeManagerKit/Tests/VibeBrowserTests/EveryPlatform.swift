import Foundation
import VibeApplication

@testable import VibeBrowser

// What the tests that need no page of WebKit's share between the Mac, Windows and Linux (#507).

/// What the engine wants before a page is made: on the Mac, the application's object.
@MainActor
func prepareEngine() {
  #if canImport(AppKit)
    _ = NSApplication.shared
  #endif
}

#if canImport(AppKit)
  import AppKit
#else
  /// An engine whose pages load nothing.
  @MainActor
  private final class StillEngine: BrowserEngine {
    let mediaRules = BrowserMediaCapture.Rules.desktop
    func makePage(in project: BrowserProject) -> any BrowserPage { StillPage() }
    func clearBrowsingData() async { /* Nothing is kept. */  }
  }

  @MainActor
  private final class StillPage: BrowserPage {
    weak var delegate: (any BrowserPageDelegate)?
    let address: URL? = nil
    let isLoadingPage = false
    let isOnScreen = false
    func load(_ url: URL) { /* Nothing is loaded. */  }
    func reload(ignoringCache: Bool) { /* Nothing is loaded. */  }
    func stopLoading() { /* Nothing is loaded. */  }
    func goBack() { /* Nothing is loaded. */  }
    func goForward() { /* Nothing is loaded. */  }
    func acceptCertificate(ofHost host: String) { /* Nothing is loaded. */  }
    func spendPress() { /* Nothing is pressed. */  }
    func close() { /* Nothing is open. */  }
    func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? { nil }
    func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
      -> Any?
    { nil }
    func capture() async throws -> Data { Data() }
  }

  extension BrowserWorkspace {
    /// As on the Mac, where the engine is WebKit when none is named.
    convenience init(
      stateStore: any BrowserStateStore = InMemoryBrowserStateStore(),
      permissions: any BrowserPermissionStore = InMemoryBrowserPermissionStore(),
      saveDelay: Duration = .milliseconds(500)
    ) {
      self.init(
        stateStore: stateStore, permissions: permissions, engine: StillEngine(),
        saveDelay: saveDelay)
    }
  }
#endif
