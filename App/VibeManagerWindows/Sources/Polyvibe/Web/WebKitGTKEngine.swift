#if os(Linux)
  import CWebKitGtk
  import Foundation
  import VibeBrowser

  /// The web view's pages on Linux (#506): WebKitGTK 6.0, one `WebKitNetworkSession` a project, with
  /// its own data and cache folders.
  @MainActor
  final class WebKitGTKEngine: BrowserEngine {
    /// Why no page can be drawn: the library is not installed, or too old.
    struct Missing: Error {
      let reason: String
    }

    let mediaRules = BrowserMediaCapture.Rules.desktop
    let folders: BrowserProfileFolders
    private var sessions: [BrowserProject: UnsafeMutableRawPointer] = [:]
    /// WebKit's made-up camera and microphone, for the interface proof.
    let usesMockDevices: Bool
    /// The page asks for a shortcut of the application's; answers whether it was one.
    var perform: (UInt32, Int32) -> Bool = { _, _ in false }
    var focusChanged: (Bool) -> Void = { _ in }
    /// The page with the keyboard.
    private var focused: ObjectIdentifier?

    init(folders: BrowserProfileFolders, usesMockDevices: Bool = false) throws {
      var reason: UnsafePointer<CChar>?
      guard polyvibe_web_load(&reason) == 1 else {
        throw Missing(reason: reason.map { String(cString: $0) } ?? "")
      }
      self.folders = folders
      self.usesMockDevices = usesMockDevices
    }

    func makePage(in project: BrowserProject) -> any BrowserPage {
      WebKitGTKPage(engine: self, session: session(of: project), opener: nil)
    }

    fileprivate func focus(_ page: WebKitGTKPage, _ hasFocus: Bool) {
      let id = ObjectIdentifier(page)
      guard hasFocus || focused == id else { return }
      focused = hasFocus ? id : nil
      focusChanged(hasFocus)
    }

    private func session(of project: BrowserProject) -> UnsafeMutableRawPointer? {
      if let session = sessions[project] { return session }
      let data = folders.data(of: project)
      let cache = folders.cache(of: project)
      BrowserProfileFolders.make(data)
      BrowserProfileFolders.make(cache)
      let session = polyvibe_web_session_new(data.path, cache.path)
      sessions[project] = session
      return session
    }

    /// The projects read in this run are cleared by WebKit, which has their files open; the folders
    /// of the others are removed.
    func clearBrowsingData() async {
      for session in sessions.values {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          let box = Unmanaged.passRetained(CallbackBox({ continuation.resume() }))
          polyvibe_web_session_clear(session, box.toOpaque()) { context in
            guard let context else { return }
            let box = Unmanaged<CallbackBox<() -> Void>>.fromOpaque(context)
            box.takeRetainedValue().value()
          }
        }
      }
      folders.remove(keeping: Set(sessions.keys))
    }
  }

  private final class CallbackBox<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  /// A page of WebKitGTK's: the C side's page, and what it says told to its tab.
  @MainActor
  final class WebKitGTKPage: BrowserPage {
    weak var delegate: (any BrowserPageDelegate)?
    private let engine: WebKitGTKEngine
    /// `nil` once closed.
    private(set) var native: UnsafeMutableRawPointer?
    private var press = BrowserPress()
    /// The document the page holds, or its opener's while it holds none: what is asked is asked by
    /// it. WebKit's own address is already the next one while a navigation waits.
    private var committed: URL?

    init(
      engine: WebKitGTKEngine, session: UnsafeMutableRawPointer?, opener: UnsafeMutableRawPointer?
    ) {
      self.engine = engine
      var callbacks = Self.callbacks
      native = polyvibe_web_page_new(
        session, opener, PageScripts.console, PageScripts.agent, engine.usesMockDevices ? 1 : 0,
        &callbacks, Unmanaged.passUnretained(self).toOpaque())
    }

    isolated deinit {
      close()
    }

    // MARK: - The page

    var address: URL? {
      native.flatMap { polyvibe_web_page_uri($0) }.flatMap { URL(string: String(cString: $0)) }
    }

    var isLoadingPage: Bool { native.map { polyvibe_web_page_is_loading($0) != 0 } ?? false }
    var isOnScreen: Bool { native.map { polyvibe_web_page_is_on_screen($0) != 0 } ?? false }

    func load(_ url: URL) {
      guard let native else { return }
      polyvibe_web_page_load(native, url.absoluteString)
    }

    func reload(ignoringCache: Bool) {
      guard let native else { return }
      polyvibe_web_page_reload(native, ignoringCache ? 1 : 0)
    }

    func stopLoading() {
      if let native { polyvibe_web_page_stop(native) }
    }

    func goBack() {
      if let native { polyvibe_web_page_back(native) }
    }

    func goForward() {
      if let native { polyvibe_web_page_forward(native) }
    }

    func acceptCertificate(ofHost host: String) {
      if let native { _ = polyvibe_web_page_trust(native, host) }
    }

    func spendPress() { press.spend() }

    func focus() {
      if let native { polyvibe_web_page_focus(native) }
    }

    func close() {
      guard let native else { return }
      self.native = nil
      // The page tells nothing any more, its loss of the keyboard included.
      engine.focus(self, false)
      polyvibe_web_page_free(native)
    }

    // MARK: - Scripts and pictures

    func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? {
      try await run(script, arguments: nil, in: world)
    }

    /// The arguments go as one JSON text, which the function takes apart: every value a tool gives
    /// is JSON.
    func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
      -> Any?
    {
      let json = try JSONSerialization.data(withJSONObject: arguments)
      let names = arguments.keys.sorted().joined(separator: ", ")
      return try await run(
        "const { \(names) } = JSON.parse(vibeArguments);\n" + body,
        arguments: String(decoding: json, as: UTF8.self), in: world)
    }

    private typealias Finish = (Result<String?, BrowserScriptFailure>) -> Void

    private func run(_ script: String, arguments: String?, in world: BrowserScriptWorld)
      async throws -> Any?
    {
      guard let native else { throw BrowserScriptFailure(message: "The page is closed.") }
      let number: Int
      switch world {
      case .page: number = POLYVIBE_WEB_WORLD_PAGE
      case .agent: number = POLYVIBE_WEB_WORLD_AGENT
      case .application: number = POLYVIBE_WEB_WORLD_APPLICATION
      }
      let result = await withCheckedContinuation {
        (continuation: CheckedContinuation<Result<String?, BrowserScriptFailure>, Never>) in
        let finish: Finish = { continuation.resume(returning: $0) }
        let box = Unmanaged.passRetained(CallbackBox(finish)).toOpaque()
        polyvibe_web_page_run(native, script, arguments, Int32(number), box) {
          context, json, error in
          guard let context else { return }
          let finish = Unmanaged<CallbackBox<Finish>>.fromOpaque(context).takeRetainedValue().value
          if let error {
            finish(.failure(BrowserScriptFailure(message: String(cString: error))))
          } else {
            finish(.success(json.map { String(cString: $0) }))
          }
        }
      }
      return try BrowserScriptFailure.value(ofJSON: try result.get())
    }

    func capture() async throws -> Data {
      guard let native else { throw BrowserScriptFailure(message: "The page is closed.") }
      typealias FinishCapture = (Data) -> Void
      let data = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
        let finish: FinishCapture = { continuation.resume(returning: $0) }
        let box = Unmanaged.passRetained(CallbackBox(finish)).toOpaque()
        polyvibe_web_page_capture(native, box) { context, bytes, length in
          guard let context else { return }
          let finish = Unmanaged<CallbackBox<FinishCapture>>.fromOpaque(context)
            .takeRetainedValue().value
          finish(bytes.map { Data(bytes: $0, count: length) } ?? Data())
        }
      }
      guard !data.isEmpty else {
        throw BrowserScriptFailure(message: "The page could not be captured.")
      }
      return data
    }

    // MARK: - What WebKit says

    fileprivate func pressed(_ modifiers: Int32, button: Int32) {
      let keys = Self.modifiers(modifiers)
      press.note(modifiers: keys)
      if BrowserPress.handsTabBack(button: Self.button(button), modifiers: keys) {
        delegate?.userDidInteract()
      }
    }

    fileprivate func released() {
      press.release()
    }

    fileprivate func typed(_ character: UInt32, _ modifiers: Int32) {
      if BrowserPress.handsTabBack(
        typing: Unicode.Scalar(character), modifiers: Self.modifiers(modifiers))
      {
        delegate?.userDidInteract()
      }
    }

    fileprivate func committed(_ url: URL?) {
      committed = url
      delegate?.pageCommitted(url)
    }

    fileprivate func key(_ keyval: UInt32, _ modifiers: Int32) -> Bool {
      engine.perform(keyval, modifiers)
    }

    fileprivate func focusChanged(_ isFocused: Bool) {
      engine.focus(self, isFocused)
    }

    fileprivate func navigate(
      to uri: String, isLink: Bool, button: Int32, modifiers: Int32, isUserGesture: Bool
    ) -> Bool {
      guard let url = URL(string: uri), let delegate else { return true }
      let keys = Self.modifiers(modifiers)
      let page = committed
      let navigation = BrowserNavigation(
        // WebKitGTK does not say which frame navigates: taken for the page's own, the stricter.
        url: url, isMainFrame: true, isLink: isLink, modifiers: keys,
        button: Self.button(button), followsPress: isUserGesture && press.allows(keys),
        pageURL: page, sourceSite: { Self.site(of: page) })
      switch delegate.decideNavigation(navigation) {
      case .allow, .download:
        return true
      case .cancel:
        return false
      // Opens outside: the delegate asks the user, and opens it only if they allow it.
      case .openApplication(let url, let effect):
        // Opens outside: the same question.
        Task { [weak delegate] in await delegate?.openApplication(url, effect) }
        return false
      }
    }

    fileprivate func openWindow(uri: String, isLink: Bool, button: Int32, modifiers: Int32)
      -> UnsafeMutableRawPointer?
    {
      guard let native, let delegate else { return nil }
      let window = BrowserWindowRequest(
        url: URL(string: uri) ?? URL(string: "about:blank")!, isLink: isLink,
        modifiers: Self.modifiers(modifiers), button: Self.button(button))
      var made: WebKitGTKPage?
      _ = delegate.pageOpensWindow(window) {
        let page = WebKitGTKPage(engine: engine, session: nil, opener: native)
        page.committed = committed
        made = page
        return page
      }
      return made?.native
    }

    fileprivate func capture(_ request: UnsafeMutableRawPointer, audio: Bool, video: Bool) {
      let wanted: BrowserMediaRequest =
        audio && video ? .cameraAndMicrophone : video ? .camera : .microphone
      let site = Self.site(of: committed)
      let isOnScreen = isOnScreen
      Task { [weak delegate] in
        let decision = await delegate?.decideCapture(
          wanted, site: site, isOnScreen: isOnScreen)
        polyvibe_web_permission_answer(request, decision == .grant ? 1 : 0)
      }
    }

    fileprivate func download(_ download: UnsafeMutableRawPointer, name: String, asks: Bool) {
      Task { [weak delegate] in
        let destination = await delegate?.downloadDestination(suggested: name, asks: asks)
        polyvibe_web_download_answer(download, destination?.path)
      }
    }

    fileprivate func failed(_ kind: Int32, uri: String, reason: String) {
      let failure: BrowserPageFailure.Kind
      switch Int(kind) {
      case POLYVIBE_WEB_FAILURE_CANCELLED: failure = .cancelled
      case POLYVIBE_WEB_FAILURE_CANNOT_CONNECT: failure = .cannotConnect
      case POLYVIBE_WEB_FAILURE_OFFLINE: failure = .offline
      case POLYVIBE_WEB_FAILURE_INSECURE: failure = .insecure
      case POLYVIBE_WEB_FAILURE_UNREACHABLE: failure = .unreachable
      default: failure = .other
      }
      delegate?.pageFailed(
        BrowserPageFailure(failure, host: URL(string: uri)?.host, reason: reason))
    }

    private static func modifiers(_ bits: Int32) -> BrowserLinkGesture.Modifiers {
      var modifiers: BrowserLinkGesture.Modifiers = []
      if Int(bits) & POLYVIBE_WEB_CONTROL != 0 { modifiers.insert(.command) }
      if Int(bits) & POLYVIBE_WEB_SHIFT != 0 { modifiers.insert(.shift) }
      if Int(bits) & POLYVIBE_WEB_ALT != 0 { modifiers.insert(.option) }
      return modifiers
    }

    private static func button(_ number: Int32) -> BrowserLinkGesture.Button {
      switch number {
      case 1: .primary
      case 2: .middle
      default: .other
      }
    }

    private static func site(of url: URL?) -> String {
      url.map { BrowserProject.site(of: $0) } ?? ""
    }

    // MARK: - From C

    private static func page(_ context: UnsafeMutableRawPointer?) -> WebKitGTKPage? {
      context.map { Unmanaged<WebKitGTKPage>.fromOpaque($0).takeUnretainedValue() }
    }

    /// GTK calls on the main thread, which is the main actor's.
    private static let callbacks = PolyvibeWebCallbacks(
      title: { context, title in
        let title = title.map { String(cString: $0) }
        MainActor.assumeIsolated { page(context)?.delegate?.pageTitleChanged(title) }
      },
      address: { context, uri in
        let url = uri.flatMap { URL(string: String(cString: $0)) }
        MainActor.assumeIsolated { page(context)?.delegate?.pageAddressChanged(url) }
      },
      loading: { context, isLoading in
        MainActor.assumeIsolated { page(context)?.delegate?.pageLoadingChanged(isLoading != 0) }
      },
      progress: { context, progress in
        MainActor.assumeIsolated { page(context)?.delegate?.pageProgressChanged(progress) }
      },
      history: { context, back, forward in
        MainActor.assumeIsolated {
          page(context)?.delegate?.pageHistoryChanged(
            canGoBack: back != 0, canGoForward: forward != 0)
        }
      },
      started: { context in
        MainActor.assumeIsolated { page(context)?.delegate?.pageStartedNavigation() }
      },
      committed: { context, uri in
        let url = uri.flatMap { URL(string: String(cString: $0)) }
        MainActor.assumeIsolated { page(context)?.committed(url) }
      },
      finished: { context in
        MainActor.assumeIsolated { page(context)?.delegate?.pageFinishedNavigation() }
      },
      failed: { context, kind, uri, reason in
        let uri = uri.map { String(cString: $0) } ?? ""
        let reason = reason.map { String(cString: $0) } ?? ""
        MainActor.assumeIsolated { page(context)?.failed(kind, uri: uri, reason: reason) }
      },
      crashed: { context in
        MainActor.assumeIsolated { page(context)?.delegate?.pageCrashed() }
      },
      answered: { context, status in
        MainActor.assumeIsolated {
          page(context)?.delegate?.pageAnswered(status: status == 0 ? nil : Int(status))
        }
      },
      logged: { context, json in
        guard let json, let entry = BrowserConsoleEntry(json: String(cString: json)) else { return }
        MainActor.assumeIsolated { page(context)?.delegate?.pageLogged(entry) }
      },
      pressed: { context, modifiers, button in
        MainActor.assumeIsolated { page(context)?.pressed(modifiers, button: button) }
      },
      released: { context in
        MainActor.assumeIsolated { page(context)?.released() }
      },
      typed: { context, modifiers, character in
        MainActor.assumeIsolated { page(context)?.typed(character, modifiers) }
      },
      focused: { context, isFocused in
        MainActor.assumeIsolated { page(context)?.focusChanged(isFocused != 0) }
      },
      key: { context, keyval, modifiers in
        MainActor.assumeIsolated { page(context)?.key(keyval, modifiers) ?? false } ? 1 : 0
      },
      navigate: { context, uri, isLink, button, modifiers, isUserGesture in
        let uri = uri.map { String(cString: $0) } ?? ""
        let allowed = MainActor.assumeIsolated {
          page(context)?.navigate(
            to: uri, isLink: isLink != 0, button: button, modifiers: modifiers,
            isUserGesture: isUserGesture != 0) ?? true
        }
        return Int32(allowed ? POLYVIBE_WEB_ALLOW : POLYVIBE_WEB_CANCEL)
      },
      open_window: { context, uri, isLink, button, modifiers in
        let uri = uri.map { String(cString: $0) } ?? ""
        nonisolated(unsafe) var made: UnsafeMutableRawPointer?
        MainActor.assumeIsolated {
          made = page(context)?.openWindow(
            uri: uri, isLink: isLink != 0, button: button, modifiers: modifiers)
        }
        return made
      },
      closed: { context in
        MainActor.assumeIsolated { page(context)?.delegate?.pageClosedItself() }
      },
      capture: { context, request, audio, video in
        guard let request else { return }
        nonisolated(unsafe) let asked = request
        MainActor.assumeIsolated {
          page(context)?.capture(asked, audio: audio != 0, video: video != 0)
        }
      },
      download_asks: { context in
        MainActor.assumeIsolated { page(context)?.delegate?.asksBeforeEffects ?? true } ? 1 : 0
      },
      download: { context, download, name, asks in
        guard let download else { return }
        let name = name.map { String(cString: $0) } ?? ""
        nonisolated(unsafe) let asked = download
        MainActor.assumeIsolated { page(context)?.download(asked, name: name, asks: asks != 0) }
      })
  }
#endif
