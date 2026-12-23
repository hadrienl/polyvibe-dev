import AppKit
import Foundation
import VibeApplication
import VibeDomain
import WebKit

/// A page of the Mac's web view: a `WKWebView`, and what WebKit says of it, told to its tab (#506).
@MainActor
final class WebKitPage: NSObject, BrowserPage {
  let webView: SessionWebView
  weak var delegate: (any BrowserPageDelegate)?
  private let configuration: BrowserWebConfiguration
  private var observations: [NSKeyValueObservation] = []
  /// Hosts whose untrusted certificate the user accepted, for the page's life.
  private var acceptedInsecureHosts: Set<String> = []

  init(_ webView: SessionWebView, configuration: BrowserWebConfiguration) {
    self.webView = webView
    self.configuration = configuration
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    configuration.attachConsole(to: webView, handler: ConsoleMessageHandler(page: self))
    connectLinks()
    observe()
  }

  private var tab: BrowserTabModel? { delegate as? BrowserTabModel }

  // MARK: - The page

  var address: URL? { webView.url }
  var isLoadingPage: Bool { webView.isLoading }

  var isOnScreen: Bool {
    guard let window = webView.window, !(window is ParkingWindow) else { return false }
    return window.isVisible
  }

  func load(_ url: URL) {
    if url.isFileURL {
      webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    } else {
      webView.load(URLRequest(url: url))
    }
  }

  func reload(ignoringCache: Bool) {
    if ignoringCache { webView.reloadFromOrigin() } else { webView.reload() }
  }

  func stopLoading() { webView.stopLoading() }
  func goBack() { webView.goBack() }
  func goForward() { webView.goForward() }
  func acceptCertificate(ofHost host: String) { acceptedInsecureHosts.insert(host) }
  func spendPress() { webView.spendPress() }

  func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? {
    do {
      return try await webView.evaluateJavaScript(
        script, in: nil, contentWorld: configuration.contentWorld(world))
    } catch {
      throw Self.scriptFailure(error)
    }
  }

  func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
    -> Any?
  {
    do {
      return try await webView.callAsyncJavaScript(
        body, arguments: arguments, in: nil, contentWorld: configuration.contentWorld(world))
    } catch {
      throw Self.scriptFailure(error)
    }
  }

  /// WebKit's own message for a script that threw carries what the script said.
  private static func scriptFailure(_ error: any Error) -> any Error {
    guard let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
    else { return error }
    return BrowserScriptFailure(message: message)
  }

  func capture() async throws -> Data {
    try await BrowserWorkspace.screenshot(of: webView)
  }

  func close() {
    observations = []
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.removeFromSuperview()
  }

  /// A three-finger tap on a link, and the menu of one, open a tab behind this one or the external
  /// browser (#186); the middle button, a tab in front (#536).
  private func connectLinks() {
    configuration.attachHoveredLink(to: webView)
    webView.onUserInput = { [weak self] in self?.delegate?.userDidInteract() }
    webView.openInBackgroundTab = { [weak self] url in
      self?.tab?.openInNewTab?(url, false, false)
    }
    webView.openInFrontTab = { [weak self] url in
      self?.tab?.openInNewTab?(url, false, true)
    }
    webView.openExternally = { url in
      guard LinkRouting.isPage(url) else { return }
      ExternalOpening.open(url)
    }
  }

  private func observe() {
    observations = [
      webView.observe(\.title, options: [.new]) { [weak self] view, _ in
        MainActor.assumeIsolated { self?.delegate?.pageTitleChanged(view.title) }
      },
      webView.observe(\.url, options: [.new]) { [weak self] view, _ in
        MainActor.assumeIsolated { self?.delegate?.pageAddressChanged(view.url) }
      },
      webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
        MainActor.assumeIsolated { self?.delegate?.pageLoadingChanged(view.isLoading) }
      },
      webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
        MainActor.assumeIsolated { self?.delegate?.pageProgressChanged(view.estimatedProgress) }
      },
      webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
        MainActor.assumeIsolated {
          self?.delegate?.pageHistoryChanged(
            canGoBack: view.canGoBack, canGoForward: view.canGoForward)
        }
      },
      webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
        MainActor.assumeIsolated {
          self?.delegate?.pageHistoryChanged(
            canGoBack: view.canGoBack, canGoForward: view.canGoForward)
        }
      },
    ]
  }

  private static func failure(_ error: any Error) -> BrowserPageFailure {
    let error = error as NSError
    let kind: BrowserPageFailure.Kind
    switch (error.domain, error.code) {
    case (NSURLErrorDomain, NSURLErrorCancelled), (WKError.errorDomain, 102):
      kind = .cancelled
    case (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
      kind = .cannotConnect
    case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet):
      kind = .offline
    case (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
      (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
      (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
      (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid),
      (NSURLErrorDomain, NSURLErrorSecureConnectionFailed):
      kind = .insecure
    case (NSURLErrorDomain, NSURLErrorCannotFindHost),
      (NSURLErrorDomain, NSURLErrorTimedOut),
      (NSURLErrorDomain, NSURLErrorDNSLookupFailed),
      (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
      kind = .unreachable
    default:
      kind = .other
    }
    return BrowserPageFailure(
      kind, host: (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host,
      reason: error.localizedDescription)
  }
}

// MARK: - WebKit delegates

// Every navigation is allowed on purpose: the tab is a browser (ADR 0023). Top-level schemes are
// filtered by `BrowserTabModel.decideNavigation` and by `BrowserActionPolicy`; what an agent does
// on a page is decided there. SonarCloud's swift:S7485 (unrestricted navigation) is accepted
// for that reason: the rule is for an application showing its own pages. Its Swift analysis ignores
// NOSONAR.
extension WebKitPage: WKNavigationDelegate, WKUIDelegate {
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    delegate?.pageStartedNavigation()
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    self.webView.hoveredLink = nil
    delegate?.pageCommitted(webView.url)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    delegate?.pageFinishedNavigation()
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
  ) {
    delegate?.pageFailed(Self.failure(error))
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    delegate?.pageFailed(Self.failure(error))
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    delegate?.pageCrashed()
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    preferences: WKWebpagePreferences
  ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
    guard let target = navigationAction.request.url, let delegate else {
      return (.allow, preferences)
    }
    let navigation = BrowserNavigation(
      url: target, isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
      hasTarget: navigationAction.targetFrame != nil,
      isLink: navigationAction.navigationType == .linkActivated,
      modifiers: BrowserLinkGesture.Modifiers(navigationAction.modifierFlags),
      button: BrowserLinkGesture.Button(webKitButtonNumber: navigationAction.buttonNumber),
      followsPress: self.webView.followsPress(
        with: navigationAction.modifierFlags, now: ProcessInfo.processInfo.systemUptime),
      isDownload: navigationAction.shouldPerformDownload, pageURL: webView.url,
      sourceSite: { Self.site(of: navigationAction.sourceFrame.securityOrigin) })
    switch delegate.decideNavigation(navigation) {
    case .allow: return (.allow, preferences)
    case .download: return (.download, preferences)
    case .cancel: return (.cancel, preferences)
    // Opens outside: the delegate asks the user, and opens it only if they allow it.
    case .openApplication(let url, let effect):
      // Opens outside: the same question.
      await delegate.openApplication(url, effect)
      return (.cancel, preferences)
    }
  }

  private static func site(of origin: WKSecurityOrigin) -> String {
    BrowserOrigin(
      scheme: origin.protocol, host: origin.host, port: origin.port == 0 ? nil : origin.port
    ).description
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
  ) async -> WKNavigationResponsePolicy {
    if navigationResponse.isForMainFrame {
      delegate?.pageAnswered(
        status: (navigationResponse.response as? HTTPURLResponse)?.statusCode)
    }
    // Whether a download is the agent's doing is decided once, where its destination is: every way
    // a download starts — this response, a `download` link, a `blob:` — ends up there (#241).
    return navigationResponse.canShowMIMEType ? .allow : .download
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    guard let tab else { return }
    BrowserDownloads.shared.track(download, from: tab, page: webView.url)
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    guard let tab else { return }
    BrowserDownloads.shared.track(download, from: tab, page: webView.url)
  }

  func webView(
    _ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge
  ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    let space = challenge.protectionSpace
    if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      acceptedInsecureHosts.contains(space.host), let trust = space.serverTrust
    {
      return (.useCredential, URLCredential(trust: trust))
    }
    return (.performDefaultHandling, nil)
  }

  /// `target="_blank"` and `window.open`: a tab of the same session, never a window of its own.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    let window = BrowserWindowRequest(
      url: navigationAction.request.url ?? URL(string: "about:blank")!,
      isLink: navigationAction.navigationType == .linkActivated,
      modifiers: BrowserLinkGesture.Modifiers(navigationAction.modifierFlags),
      button: BrowserLinkGesture.Button(webKitButtonNumber: navigationAction.buttonNumber))
    var popup: SessionWebView?
    _ = delegate?.pageOpensWindow(window) {
      // WebKit must be handed a view made with the configuration it gives: that is what ties the
      // pop-up to its opener. Its scripts are its own, so that its console reaches its own tab.
      configuration.userContentController = self.configuration.makeContentController()
      let view = SessionWebView(frame: webView.bounds, configuration: configuration)
      view.allowsBackForwardNavigationGestures = true
      view.allowsMagnification = true
      popup = view
      let page = WebKitPage(view, configuration: self.configuration)
      self.configuration.park(view)
      return page
    }
    return popup
  }

  func webViewDidClose(_ webView: WKWebView) {
    delegate?.pageClosedItself()
  }

  func webView(
    _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
    initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
  ) async -> WKPermissionDecision {
    let window = webView.window
    // The site that asks, not the tab's: a frame of another site may ask.
    return await tab?.decideMediaCapture(
      type, site: Self.site(of: origin), isOnScreen: window != nil && !(window is ParkingWindow))
      ?? .deny
  }
}

/// Receives the console lines the page script posts.
private final class ConsoleMessageHandler: NSObject, WKScriptMessageHandler {
  weak var page: WebKitPage?

  init(page: WebKitPage) {
    self.page = page
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let body = message.body as? [String: Any], let text = body["text"] as? String else {
      return
    }
    let level = (body["level"] as? String).flatMap(BrowserConsoleEntry.Level.init) ?? .log
    MainActor.assumeIsolated {
      page?.delegate?.pageLogged(BrowserConsoleEntry(level: level, text: text))
    }
  }
}
