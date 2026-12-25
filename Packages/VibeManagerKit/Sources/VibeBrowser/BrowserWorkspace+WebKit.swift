import AppKit
import Foundation
import VibeApplication
import VibeDomain
import WebKit

// What the Mac's web view adds to the workspace (#506): its `WKWebView`s put on screen and in the
// parking window, and the watch over those that no longer draw.
extension BrowserWorkspace {
  public convenience init(
    stateStore: any BrowserStateStore = InMemoryBrowserStateStore(),
    logStore: any BrowserActionLogStore = InMemoryBrowserActionLogStore(),
    permissions: any BrowserPermissionStore = InMemoryBrowserPermissionStore(),
    preferences: any BrowserPreferences = InMemoryBrowserPreferences(),
    configuration: BrowserWebConfiguration = BrowserWebConfiguration(storeIdentifierFile: nil),
    saveDelay: Duration = .milliseconds(500)
  ) {
    self.init(
      stateStore: stateStore, logStore: logStore, permissions: permissions,
      preferences: preferences, engine: configuration, saveDelay: saveDelay)
  }

  /// The Mac's engine: its workspaces are made with no other.
  public var configuration: BrowserWebConfiguration {
    guard let configuration = engine as? BrowserWebConfiguration else {
      preconditionFailure("The Mac's web view is WebKit's.")
    }
    return configuration
  }

  @MainActor
  private final class RenderingState {
    let probe: any PageRenderingProbe
    var watch: PageRenderingWatch?
    var check: Task<Void, Never>?
    var checkAgain = false

    init(probe: any PageRenderingProbe) {
      self.probe = probe
    }
  }

  private var renderingState: RenderingState? { engineState as? RenderingState }

  /// The tab is on screen: it is loaded if it was not, and taken out of the parking window.
  public func show(_ tab: BrowserTabModel) -> WKWebView {
    let webView = tab.ensureWebView()
    // A page coming out of the parking window is looked at once it is on screen (#613).
    let comesOnScreen = webView.window is ParkingWindow
    configuration.unpark(webView)
    touch(tab)
    if comesOnScreen, renderingState != nil {
      Task { [weak self] in self?.checkRendering() }
    }
    return webView
  }

  /// The tab left the screen: its page waits in the parking window.
  public func hide(_ webView: WKWebView) {
    webView.removeFromSuperview()
    configuration.park(webView)
    pageDidLeaveScreen { $0.webView === webView }
  }

  /// Gives a new web view to the pages that no longer draw, WebKit having lost its GPU process:
  /// they stay grey otherwise (#613).
  public func watchPageRendering() {
    watchPageRendering(
      probe: SnapshotRenderingProbe(), afterScreenChange: PageRenderingWatch.afterScreenChange)
  }

  func watchPageRendering(probe: any PageRenderingProbe, afterScreenChange delays: [Duration]) {
    let state = RenderingState(probe: probe)
    engineState = state
    state.watch = PageRenderingWatch(afterScreenChange: delays) { [weak self] in
      await self?.checkRendering().value
    }
  }

  /// Looks whether the pages on screen draw. When one does not, WebKit lost its GPU process, and
  /// every page made before is in the same state: each page is looked at, and those that do not
  /// draw are replaced. A page that crashed keeps its own notice, a simulator has no page, and a
  /// page an agent is acting on is left to it until its next look. Asked while a look is under
  /// way, another follows it: the page just put on screen was not among those looked at.
  @discardableResult
  func checkRendering() -> Task<Void, Never> {
    guard let state = renderingState else { return Task { /* Nothing to look at. */  } }
    if let check = state.check {
      state.checkAgain = true
      return check
    }
    let task = Task { [weak self] in
      guard let self else { return }
      repeat {
        state.checkAgain = false
        await self.replaceBlankPages(state.probe)
      } while state.checkAgain
      state.check = nil
    }
    state.check = task
    return task
  }

  private func replaceBlankPages(_ probe: any PageRenderingProbe) async {
    let pages = everyTab.filter {
      $0.isLoaded && !$0.hasCrashed && $0.deviceUDID == nil && !$0.isAgentActing
    }
    guard await !Self.blank(pages.filter(\.isOnScreen), probe).isEmpty else { return }
    let blank = await Self.blank(pages, probe)
    // A page closed, let go or given another web view meanwhile is not the one looked at.
    let leftWithKeyboard = pageLeftWithKeyboard
    for (tab, webView) in blank where !tab.isClosed && tab.webView === webView && !tab.isAgentActing
    {
      tab.replaceWebView()
    }
    pageLeftWithKeyboard = leftWithKeyboard
  }

  /// The pages among `tabs` that give no picture of themselves, all asked at once, with the web
  /// view each was asked through.
  private static func blank(_ tabs: [BrowserTabModel], _ probe: any PageRenderingProbe) async
    -> [(BrowserTabModel, WKWebView)]
  {
    let asks = tabs.compactMap { tab -> (BrowserTabModel, WKWebView, Task<Bool, Never>)? in
      guard let webView = tab.webView else { return nil }
      return (tab, webView, Task { await probe.draws(webView) })
    }
    var blank: [(BrowserTabModel, WKWebView)] = []
    for (tab, webView, ask) in asks where await !ask.value { blank.append((tab, webView)) }
    return blank
  }
}

// MARK: - Screenshot

extension BrowserWorkspace {
  static let screenshotSide: CGFloat = 1_568

  static func screenshot(of webView: WKWebView) async throws -> Data {
    let configuration = WKSnapshotConfiguration()
    let bounds = webView.bounds
    let longest = max(bounds.width, bounds.height)
    if longest > screenshotSide {
      configuration.snapshotWidth = NSNumber(value: Double(bounds.width * screenshotSide / longest))
    }
    let image = try await webView.takeSnapshot(configuration: configuration)
    guard let png = png(of: image, maximumSide: screenshotSide) else {
      throw BrowserToolFailure("The page could not be captured.")
    }
    return png
  }

  static func png(of image: NSImage, maximumSide: CGFloat) -> Data? {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let scale = min(1, maximumSide / max(size.width, size.height))
    let width = Int((size.width * scale).rounded())
    let height = Int((size.height * scale).rounded())
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
  }
}

extension BrowserTabModel {
  convenience init(
    url: URL, openedBy: BrowserTab.Opener, configuration: BrowserWebConfiguration
  ) {
    self.init(url: url, openedBy: openedBy, engine: configuration)
  }

  /// The web view, once the page exists.
  public var webView: WKWebView? {
    (page as? WebKitPage)?.webView
  }

  /// The web view, created and loaded on first use.
  @discardableResult
  public func ensureWebView() -> WKWebView {
    guard let page = ensurePage() as? WebKitPage else {
      preconditionFailure("The Mac's web view is WebKit's.")
    }
    return page.webView
  }

  /// The page no longer draws, WebKit having lost its GPU process (#613): a new web view takes its
  /// place, at the same address. One on screen is replaced where it is, with the keyboard if it
  /// had it; one waiting in the parking window is let go, and loads again when it is next shown.
  func replaceWebView() {
    // A page in full screen belongs to WebKit's full-screen window until it leaves it.
    guard let old = webView, old.fullscreenState == .notInFullscreen else { return }
    let holder = old.window is ParkingWindow ? nil : old.superview
    let window = old.window
    let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: old) ?? false
    discard()
    guard let holder else { return }
    let fresh = ensureWebView()
    fresh.removeFromSuperview()
    holder.addSubview(fresh)
    if hadKeyboard { window?.makeFirstResponder(fresh) }
  }

  func decideMediaCapture(_ type: WKMediaCaptureType, site: String? = nil, isOnScreen: Bool) async
    -> WKPermissionDecision
  {
    switch await decideCapture(
      BrowserMediaRequest(type), site: site, isOnScreen: isOnScreen)
    {
    case .prompt: .prompt
    case .grant: .grant
    case .deny: .deny
    }
  }
}

extension BrowserMediaRequest {
  init(_ type: WKMediaCaptureType) {
    switch type {
    case .microphone: self = .microphone
    case .camera: self = .camera
    default: self = .cameraAndMicrophone
    }
  }
}

extension BrowserMediaCapture {
  static func decide(_ type: WKMediaCaptureType, asksBeforeEffects: Bool, isOnScreen: Bool)
    -> Decision
  {
    decide(
      request: BrowserMediaRequest(type), asksBeforeEffects: asksBeforeEffects,
      isOnScreen: isOnScreen)
  }
}
