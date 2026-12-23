#if os(Windows)
  import Foundation
  import UWP
  import VibeBrowser
  import WebView2Core
  import WinSDK
  import WinUI
  import WindowsFoundation

  /// The web view's pages on Windows (#506): WebView2, one browser process for the application, one
  /// profile a project in the same data folder.
  @MainActor
  final class WebView2Engine: BrowserEngine {
    let mediaRules = BrowserMediaCapture.Rules.desktop
    /// Every page is in it, the one in front visible: a page waiting its turn keeps running.
    let holder = WinUI.Grid()
    /// Under the session and the web view, unseen: where a page that is not shown is drawn for its
    /// picture (#507).
    static weak var studio: WinUI.Grid?
    /// The page the panel shows, or would once it is in the window.
    fileprivate private(set) weak var front: WebView2Page?
    private let folder: URL
    private var environment: Task<CoreWebView2Environment?, Never>?
    /// Counts the environments made: a page says which one it lost.
    fileprivate private(set) var generation = 0
    /// A page of each profile read in this run, whose core clears it.
    private var profiles: [BrowserProject: CoreWebView2Profile] = [:]
    /// Chromium's made-up camera and microphone, for the interface proof.
    private let usesMockDevices: Bool
    /// A shortcut of the application's, typed in the page: `Alt+Left`.
    var perform: (String) -> Void = { _ in /* Wired by `WebEngine`. */ }
    /// The shortcuts a page leaves to the application, as `WebView2Page.keyScript` names them.
    let shortcuts: [String]
    var focusChanged: (Bool) -> Void = { _ in /* Wired by `WebEngine`. */ }
    /// The page with the keyboard.
    private var focused: ObjectIdentifier?

    init(folder: URL, shortcuts: [String], usesMockDevices: Bool = false) {
      self.folder = folder
      self.shortcuts = shortcuts
      self.usesMockDevices = usesMockDevices
    }

    /// Whether the WebView2 runtime is on this machine, as Microsoft documents finding it: the
    /// version its installer writes, for the machine or for the user. Asked of the registry
    /// because the projection of `GetAvailableBrowserVersionString` ends the process where the
    /// runtime is missing.
    static var isRuntimeInstalled: Bool {
      let client = #"Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"#
      return [
        (HKEY_LOCAL_MACHINE, #"SOFTWARE\WOW6432Node\"# + client),
        (HKEY_LOCAL_MACHINE, #"SOFTWARE\"# + client),
        (HKEY_CURRENT_USER, #"Software\"# + client),
      ].contains { root, key in
        guard let version = registryString(root, key, "pv") else { return false }
        return !version.isEmpty && version != "0.0.0.0"
      }
    }

    private static func registryString(_ root: HKEY?, _ key: String, _ name: String) -> String? {
      var buffer = [WCHAR](repeating: 0, count: 256)
      var size = DWORD(buffer.count * MemoryLayout<WCHAR>.size)
      let status = key.withCString(encodedAs: UTF16.self) { key in
        name.withCString(encodedAs: UTF16.self) { name in
          RegGetValueW(root, key, name, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size)
        }
      }
      guard status == ERROR_SUCCESS else { return nil }
      return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
    }

    func makePage(in project: BrowserProject) -> any BrowserPage {
      WebView2Page(engine: self, project: project)
    }

    fileprivate func readyEnvironment() async -> CoreWebView2Environment? {
      if let environment { return await environment.value }
      let folder = folder
      let mock = usesMockDevices
      let task = Task { @MainActor () -> CoreWebView2Environment? in
        BrowserProfileFolders.make(folder)
        let options = CoreWebView2EnvironmentOptions()
        if mock { options.additionalBrowserArguments = "--use-fake-device-for-media-stream" }
        return try? await CoreWebView2Environment.createWithOptionsAsync("", folder.path, options)
          .get()
      }
      environment = task
      generation += 1
      let made = generation
      let ready = await task.value
      // Not kept: the next page, or Try Again, starts over.
      if ready == nil { lost(made) }
      return ready
    }

    /// The browser's process stopped, or never started: the next page starts another.
    fileprivate func lost(_ generation: Int) {
      guard generation == self.generation else { return }
      environment = nil
      profiles = [:]
    }

    fileprivate func focus(_ page: WebView2Page, _ hasFocus: Bool) {
      let id = ObjectIdentifier(page)
      guard hasFocus || focused == id else { return }
      focused = hasFocus ? id : nil
      focusChanged(hasFocus)
    }

    fileprivate func opened(_ core: CoreWebView2, in project: BrowserProject) {
      if profiles[project] == nil { profiles[project] = core.profile }
    }

    /// The profiles read in this run are cleared by WebView2, which has their files open; those
    /// of the others are removed.
    func clearBrowsingData() async {
      for profile in profiles.values {
        try? await profile.clearBrowsingDataAsync().get()
      }
      let kept = Set(profiles.keys.map { $0.identifier.lowercased() })
      let root = folder.appendingPathComponent("EBWebView", isDirectory: true)
      let folders =
        (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))
        ?? []
      for folder in folders {
        let name = folder.lastPathComponent.lowercased()
        // A profile's folder has its name; the others are the browser's own.
        guard name.hasPrefix("project-") || name == BrowserProject.none.identifier,
          !kept.contains(name)
        else { continue }
        try? FileManager.default.removeItem(at: folder)
      }
    }

    /// Shows `page` in the panel, the others out of sight; `nil` shows none.
    func show(_ page: WebView2Page?) {
      front = page
      page?.leaveStudio()
      for child in 0..<(holder.children?.size ?? 0) {
        guard let element = holder.children.getAt(child) else { continue }
        element.visibility = .collapsed
      }
      page?.element.visibility = .visible
      page?.shown()
    }
  }

  /// The picture, or the end of the wait for it: whichever comes first.
  @MainActor
  private final class PictureRace {
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }

    func finish(_ picture: String?) {
      continuation?.resume(returning: picture)
      continuation = nil
    }
  }

  /// A page of WebView2's: the XAML element, its core once it is ready, and what it says told to
  /// its tab.
  @MainActor
  final class WebView2Page: BrowserPage {
    /// Another one once the browser's process stopped, which closes it for good.
    private(set) var element = WinUI.WebView2()
    weak var delegate: (any BrowserPageDelegate)?
    let engine: WebView2Engine
    private let project: BrowserProject
    private var core: CoreWebView2?
    private var isClosed = false
    private var isLoading = false
    /// A load was asked for and WebView2 has not said it started: a tab is not settled yet.
    private var isAboutToLoad = false
    /// It has the size of a page no window shows.
    private var isSizedOutOfSight = false
    /// Its element is in the studio, for the pictures being taken.
    private var isInStudio = false
    private var pictures = 0
    /// It did not start, or its process stopped: the next load starts over.
    private var isDead = false
    private var generation = 0
    /// The navigation under way: one it replaced still says how it ended.
    private var navigation: UInt64?
    /// What was asked before the core was ready, done in order once it is.
    private var waiting: [@MainActor (CoreWebView2?) -> Void] = []
    private var acceptedHosts: Set<String> = []
    private var press = BrowserPress()
    /// The microphone and the camera of one `getUserMedia` come as two requests: asked as one.
    private var captures:
      [(arguments: CoreWebView2PermissionRequestedEventArgs, deferral: Deferral)] = []
    /// Kept: its event comes from it.
    private var bindings: CoreWebView2DevToolsProtocolEventReceiver?
    private var failures: CoreWebView2DevToolsProtocolEventReceiver?
    /// Why Chromium could not load the document of the navigation under way: `net::ERR_…`.
    private var netError: String?

    init(engine: WebView2Engine, project: BrowserProject) {
      self.engine = engine
      self.project = project
      element.visibility = .collapsed
      start()
    }

    private func start() {
      engine.holder.children.append(element)
      element.gotFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { if let self { self.engine.focus(self, true) } }
      }
      element.lostFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { if let self { self.engine.focus(self, false) } }
      }
      Task { [weak self] in await self?.open() }
    }

    /// A new element in the place of the one that is dead.
    private func startOver() {
      guard isDead, !isClosed else { return }
      isDead = false
      let visibility = element.visibility
      removeElement()
      element = WinUI.WebView2()
      element.visibility = visibility
      start()
    }

    private func removeElement() {
      isInStudio = false
      takeOut()
      try? element.close()
    }

    /// Takes the element out of the grid it is in: two parents would end Polyvibe.
    private func takeOut() {
      for grid in [engine.holder, WebView2Engine.studio] {
        var index: UInt32 = 0
        if let children = grid?.children, children.indexOf(element, &index) {
          children.removeAt(index)
        }
      }
    }

    private func processExited() {
      core = nil
      bindings = nil
      navigation = nil
      isAboutToLoad = false
      isSizedOutOfSight = false
      isDead = true
      dropCaptures()
      engine.focus(self, false)
      engine.lost(generation)
    }

    private func open() async {
      guard let environment = await engine.readyEnvironment(), !isClosed,
        let options = try? environment.createCoreWebView2ControllerOptions()
      else {
        failedToOpen()
        return
      }
      generation = engine.generation
      options.profileName = project.identifier
      do {
        try await element.ensureCoreWebView2Async(environment, options).get()
      } catch {
        failedToOpen(String(describing: error))
        return
      }
      guard !isClosed, let core = element.coreWebView2 else {
        failedToOpen()
        return
      }
      engine.opened(core, in: project)
      configure(core)
      connect(core)
      await installScripts(core)
      await sizeOutOfSight(core)
      guard !isClosed else {
        failedToOpen()
        return
      }
      self.core = core
      let waiting = waiting
      self.waiting = []
      for action in waiting { action(core) }
    }

    private func failedToOpen(_ reason: String = "WebView2 did not start.") {
      isDead = true
      isAboutToLoad = false
      let waiting = waiting
      self.waiting = []
      for action in waiting { action(nil) }
      delegate?.pageFailed(BrowserPageFailure(.other, reason: reason))
    }

    /// Now if the core is ready, once it is otherwise; with `nil` if it never is.
    fileprivate func whenReady(_ action: @escaping @MainActor (CoreWebView2?) -> Void) {
      if let core {
        action(core)
      } else if isClosed || isDead {
        action(nil)
      } else {
        waiting.append(action)
      }
    }

    private func readyCore() async throws -> CoreWebView2 {
      let core = await withCheckedContinuation { continuation in
        whenReady { continuation.resume(returning: $0) }
      }
      guard let core else { throw BrowserScriptFailure(message: "The page is closed.") }
      return core
    }

    private func configure(_ core: CoreWebView2) {
      guard let settings = core.settings else { return }
      // Polyvibe says what failed in the panel, and has its own shortcuts.
      settings.isBuiltInErrorPageEnabled = false
      settings.areBrowserAcceleratorKeysEnabled = false
      settings.isStatusBarEnabled = false
      settings.areHostObjectsAllowed = false
      settings.isPasswordAutosaveEnabled = false
      settings.isGeneralAutofillEnabled = false
      // As on the Mac: `alert` returns, `confirm` says no. WebView2's own dialog would hold the page
      // of a session that is not on screen, and the tool that waits for it (#507).
      settings.areDefaultScriptDialogsEnabled = false
    }

    // MARK: - The page

    var address: URL? {
      core.flatMap { URL(string: $0.source) }.flatMap {
        $0.absoluteString == "about:blank" ? nil : $0
      }
    }

    var isLoadingPage: Bool { isLoading || isAboutToLoad }

    var isOnScreen: Bool {
      !isInStudio && element.visibility == .visible && element.isLoaded && engine.holder.isLoaded
    }

    func load(_ url: URL) {
      startOver()
      isAboutToLoad = true
      whenReady { [weak self] core in
        do { try core?.navigate(url.absoluteString) } catch { self?.isAboutToLoad = false }
      }
    }

    func reload(ignoringCache: Bool) {
      whenReady { [weak self] core in
        guard let core else { return }
        if ignoringCache {
          Task { [weak self] in
            _ = try? await self?.protocolCall(core, "Page.reload", ["ignoreCache": true])
          }
        } else {
          try? core.reload()
        }
      }
    }

    func stopLoading() {
      isAboutToLoad = false
      try? core?.stop()
    }

    func goBack() {
      try? core?.goBack()
    }

    func goForward() {
      try? core?.goForward()
    }

    func acceptCertificate(ofHost host: String) {
      acceptedHosts.insert(host)
    }

    func spendPress() {
      press.spend()
    }

    func focus() {
      _ = try? element.focus(.programmatic)
    }

    func close() {
      guard !isClosed else { return }
      isClosed = true
      dropCaptures()
      engine.focus(self, false)
      let waiting = waiting
      self.waiting = []
      for action in waiting { action(nil) }
      removeElement()
      core = nil
      bindings = nil
    }

    private func dropCaptures() {
      for capture in captures {
        capture.arguments.state = .deny
        try? capture.deferral.complete()
      }
      captures = []
    }

    // MARK: - Scripts and pictures, through the DevTools protocol

    private func protocolCall(
      _ core: CoreWebView2, _ method: String, _ parameters: [String: Any] = [:]
    ) async throws -> [String: Any] {
      let json = try JSONSerialization.data(withJSONObject: parameters)
      let answer = try await core.callDevToolsProtocolMethodAsync(
        method, String(decoding: json, as: UTF8.self)
      ).get()
      return
        (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] ?? [:]
    }

    func evaluate(_ script: String, in world: BrowserScriptWorld) async throws -> Any? {
      try await run(script, in: world)
    }

    func call(_ body: String, arguments: [String: Any], in world: BrowserScriptWorld) async throws
      -> Any?
    {
      let json = try JSONSerialization.data(withJSONObject: arguments)
      let names = arguments.keys.sorted()
      let object = String(decoding: json, as: UTF8.self)
      return try await run(
        "(async ({ \(names.joined(separator: ", ")) }) => {\n\(body)\n})(\(object))", in: world)
    }

    private func run(_ expression: String, in world: BrowserScriptWorld) async throws -> Any? {
      let core = try await readyCore()
      var parameters: [String: Any] = [
        "expression": expression, "awaitPromise": true, "returnByValue": true,
        // As WebKit takes what the agent's tools run: a link it clicks may open its window.
        "userGesture": world != .application,
      ]
      if let name = Self.name(of: world) {
        let tree = try await protocolCall(core, "Page.getFrameTree")
        guard let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any],
          let id = frame["id"] as? String
        else { throw BrowserScriptFailure(message: "The page has no document.") }
        // The world of that name if the document has it: the agent's script is there already.
        let made = try await protocolCall(
          core, "Page.createIsolatedWorld", ["frameId": id, "worldName": name])
        guard let context = made["executionContextId"] as? Int else {
          throw BrowserScriptFailure(message: "The page has no document.")
        }
        parameters["contextId"] = context
      }
      let answer = try await protocolCall(core, "Runtime.evaluate", parameters)
      if let details = answer["exceptionDetails"] as? [String: Any] {
        throw BrowserScriptFailure(devTools: details)
      }
      let value = (answer["result"] as? [String: Any])?["value"]
      return value is NSNull ? nil : value
    }

    private static func name(of world: BrowserScriptWorld) -> String? {
      switch world {
      case .page: nil
      case .agent: PageScripts.agentWorldName
      case .application: "vibe-application"
      }
    }

    func capture() async throws -> Data {
      let core = try await readyCore()
      pictures += 1
      defer {
        pictures -= 1
        if pictures == 0 { leaveStudio() }
      }
      await enterStudio()
      let laidOut = try await visiblePart(core)
      // Shown, but not laid out yet: it is given a size for the picture.
      let isSized = laidOut.width > 0 && laidOut.height > 0
      if !isSized {
        _ = try await protocolCall(
          core, "Emulation.setDeviceMetricsOverride", Self.outOfSightSize)
      }
      let picture: Data
      do {
        picture = try await self.picture(core)
      } catch {
        if !isSized { _ = try? await protocolCall(core, "Emulation.clearDeviceMetricsOverride") }
        throw error
      }
      if !isSized { _ = try? await protocolCall(core, "Emulation.clearDeviceMetricsOverride") }
      return picture
    }

    /// The size of a page no window shows, that of the Mac's parking window.
    private static let outOfSightSize: [String: Any] = [
      "width": 1_280, "height": 800, "deviceScaleFactor": 1, "mobile": false,
    ]

    /// A page an agent opens in a session that is not on screen has no size (#507): it is given
    /// one until it is shown, so that it is read as it is captured.
    private func sizeOutOfSight(_ core: CoreWebView2) async {
      guard element.visibility != .visible else { return }
      isSizedOutOfSight = true
      _ = try? await protocolCall(
        core, "Emulation.setDeviceMetricsOverride", Self.outOfSightSize)
      // Shown meanwhile, before its core was there to be told.
      if element.visibility == .visible { clearSize(core) }
    }

    /// It is in the panel, which gives it its size.
    fileprivate func shown() {
      if let core { clearSize(core) }
    }

    private func clearSize(_ core: CoreWebView2) {
      guard isSizedOutOfSight else { return }
      isSizedOutOfSight = false
      Task { _ = try? await protocolCall(core, "Emulation.clearDeviceMetricsOverride") }
    }

    /// WebView2 draws only a page that is visible in a window: one that is not, behind another tab
    /// or in a session that is not on screen, is put in the studio, fully transparent.
    private func enterStudio() async {
      guard !isOnScreen, !isInStudio, let studio = WebView2Engine.studio, studio.isLoaded else {
        return
      }
      isInStudio = true
      takeOut()
      element.opacity = 0
      element.isTabStop = false
      element.horizontalAlignment = .left
      element.verticalAlignment = .top
      // The size it has in the panel, so that its page is not laid out again.
      let room = engine.holder
      element.width = room.actualWidth > 0 ? room.actualWidth : 1_280
      element.height = room.actualHeight > 0 ? room.actualHeight : 800
      studio.children.append(element)
      element.visibility = .visible
      for _ in 0..<40 where isInStudio && !element.isLoaded {
        try? await Task.sleep(for: .milliseconds(25))
      }
      // The browser hears a moment later that it is visible.
      try? await Task.sleep(for: .milliseconds(100))
    }

    /// Back among the pages, as the panel has it.
    fileprivate func leaveStudio() {
      guard isInStudio else { return }
      isInStudio = false
      takeOut()
      element.visibility = engine.front === self ? .visible : .collapsed
      element.opacity = 1
      element.isTabStop = true
      element.horizontalAlignment = .stretch
      element.verticalAlignment = .stretch
      element.width = .nan
      element.height = .nan
      engine.holder.children.append(element)
    }

    /// The visible part of the page, at most 1568 pixels on its longer side, as on the Mac.
    private func picture(_ core: CoreWebView2) async throws -> Data {
      let data = try await screenshot(core, ["format": "png"])
      guard let size = BrowserPicture.size(ofPNG: data) else { return data }
      let longest = max(size.width, size.height)
      guard longest > BrowserPicture.maximumSide else { return data }
      let part = try await visiblePart(core)
      return try await screenshot(
        core,
        [
          "format": "png",
          "clip": [
            "x": part.x, "y": part.y, "width": part.width, "height": part.height,
            // A pixel less: the browser rounds the picture's sides up.
            "scale": Double(BrowserPicture.maximumSide - 1) / Double(longest),
          ],
        ])
    }

    private func screenshot(_ core: CoreWebView2, _ parameters: [String: Any]) async throws
      -> Data
    {
      // Limited: a page Windows does not draw may never give its picture.
      let answer: String? = await withCheckedContinuation { continuation in
        let race = PictureRace(continuation)
        Task {
          let answer = try? await protocolCall(core, "Page.captureScreenshot", parameters)
          race.finish(answer?["data"] as? String)
        }
        Task {
          try? await Task.sleep(for: .seconds(15))
          race.finish(nil)
        }
      }
      guard let text = answer, let data = Data(base64Encoded: text) else {
        throw BrowserScriptFailure(
          message:
            "The page could not be captured. Windows draws no page while Polyvibe's window is"
            + " minimized.")
      }
      return data
    }

    /// Where the page is scrolled to, and how much of it shows, in its own pixels.
    private func visiblePart(_ core: CoreWebView2) async throws
      -> (x: Double, y: Double, width: Double, height: Double)
    {
      let metrics = try await protocolCall(core, "Page.getLayoutMetrics")
      let view = metrics["cssVisualViewport"] as? [String: Any] ?? [:]
      let number = { (name: String) in (view[name] as? NSNumber)?.doubleValue ?? 0 }
      return (number("pageX"), number("pageY"), number("clientWidth"), number("clientHeight"))
    }

    /// The name of the function, in a world the page does not see, by which it says what the user
    /// did in it: WebView2 draws in another process, and Windows tells the application nothing.
    private static let inputBinding = "vibeInput"
    private static let inputWorld = "vibe-input"

    private func installScripts(_ core: CoreWebView2) async {
      let console = PageScripts.console(
        handler: "window.chrome && window.chrome.webview")
      _ = try? await core.addScriptToExecuteOnDocumentCreatedAsync(console).get()
      _ = try? await protocolCall(core, "Page.enable")
      _ = try? await protocolCall(core, "Runtime.enable")
      _ = try? await protocolCall(
        core, "Page.addScriptToEvaluateOnNewDocument",
        ["source": PageScripts.agent, "worldName": PageScripts.agentWorldName])
      bindings = try? core.getDevToolsProtocolEventReceiver("Runtime.bindingCalled")
      bindings?.devToolsProtocolEventReceived.addHandler { [weak self] _, arguments in
        guard let json = arguments?.parameterObjectAsJson else { return }
        MainActor.assumeIsolated { self?.bindingCalled(json) }
      }
      failures = try? core.getDevToolsProtocolEventReceiver("Network.loadingFailed")
      failures?.devToolsProtocolEventReceived.addHandler { [weak self] _, arguments in
        guard let json = arguments?.parameterObjectAsJson,
          let said = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          said["type"] as? String == "Document", let error = said["errorText"] as? String
        else { return }
        MainActor.assumeIsolated { self?.netError = error }
      }
      // Only the failures are read: nothing of what is loaded is kept for them.
      _ = try? await protocolCall(
        core, "Network.enable", ["maxTotalBufferSize": 0, "maxResourceBufferSize": 0])
      _ = try? await protocolCall(
        core, "Runtime.addBinding",
        ["name": Self.inputBinding, "executionContextName": Self.inputWorld])
      _ = try? await protocolCall(
        core, "Page.addScriptToEvaluateOnNewDocument",
        ["source": Self.inputScript(shortcuts: engine.shortcuts), "worldName": Self.inputWorld])
    }

    /// Says each press of the user's with the keys held, and keeps the application's shortcuts from
    /// the page. Only what the user did: `isTrusted`.
    private static func inputScript(shortcuts: [String]) -> String {
      let list =
        (try? JSONSerialization.data(withJSONObject: shortcuts)).map {
          String(decoding: $0, as: UTF8.self)
        } ?? "[]"
      return #"""
        (() => {
          const shortcuts = new Set(\#(list));
          const keys = (event) => [event.ctrlKey ? 'Ctrl' : '', event.altKey ? 'Alt' : '',
            event.shiftKey ? 'Shift' : ''].filter(Boolean).join('+');
          const say = (kind, value) => { try { vibeInput(kind + ' ' + value); } catch (error) {} };
          window.addEventListener('pointerdown', (event) => {
            if (event.isTrusted) { say('press' + event.button, keys(event)); }
          }, true);
          window.addEventListener('pointerup', (event) => {
            if (event.isTrusted) { say('release', ''); }
          }, true);
          window.addEventListener('keydown', (event) => {
            if (!event.isTrusted) { return; }
            const held = keys(event);
            const key = event.key.length === 1 ? event.key.toUpperCase() : event.key;
            const name = (held ? held + '+' : '') + key;
            if (shortcuts.has(name)) {
              event.preventDefault();
              event.stopImmediatePropagation();
              if (!event.repeat) { say('key', name); }
              return;
            }
            say('type' + (event.key.length === 1 ? event.key : ''), held);
          }, true);
        })();
        """#
    }

    private func bindingCalled(_ json: String) {
      guard
        let event = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
        event["name"] as? String == Self.inputBinding, let payload = event["payload"] as? String
      else { return }
      // The keys held have no space in them; what was typed may be one.
      guard let space = payload.lastIndex(of: " ") else { return }
      let kind = payload[..<space]
      let value = String(payload[payload.index(after: space)...])
      if kind == "key" {
        engine.perform(value)
        return
      }
      var modifiers: BrowserLinkGesture.Modifiers = []
      for key in value.split(separator: "+") {
        switch key {
        case "Ctrl": modifiers.insert(.command)
        case "Alt": modifiers.insert(.option)
        case "Shift": modifiers.insert(.shift)
        default: break
        }
      }
      let handsBack: Bool
      if kind == "release" {
        press.release()
        return
      } else if kind.hasPrefix("type") {
        handsBack = BrowserPress.handsTabBack(
          typing: kind.dropFirst("type".count).unicodeScalars.first, modifiers: modifiers)
      } else {
        press.note(modifiers: modifiers)
        switch kind {
        case "press0": handsBack = BrowserPress.handsTabBack(button: .primary, modifiers: modifiers)
        case "press1": handsBack = BrowserPress.handsTabBack(button: .middle, modifiers: modifiers)
        default: handsBack = BrowserPress.handsTabBack(button: .other, modifiers: modifiers)
        }
      }
      if handsBack { delegate?.userDidInteract() }
    }

    // MARK: - What WebView2 says

    // Its events are raised on the window's thread, which is the main actor's.
    private func connect(_ core: CoreWebView2) {
      core.documentTitleChanged.addHandler { [weak self] core, _ in
        let title = core?.documentTitle
        MainActor.assumeIsolated { self?.delegate?.pageTitleChanged(title) }
      }
      core.sourceChanged.addHandler { [weak self] core, _ in
        let url = core.flatMap { URL(string: $0.source) }
        MainActor.assumeIsolated { self?.delegate?.pageAddressChanged(url) }
      }
      core.historyChanged.addHandler { [weak self] core, _ in
        let back = core?.canGoBack ?? false
        let forward = core?.canGoForward ?? false
        MainActor.assumeIsolated {
          self?.delegate?.pageHistoryChanged(canGoBack: back, canGoForward: forward)
        }
      }
      core.navigationStarting.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.navigationStarting(arguments, isMainFrame: true) }
      }
      core.frameNavigationStarting.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.navigationStarting(arguments, isMainFrame: false) }
      }
      core.contentLoading.addHandler { [weak self] core, arguments in
        guard arguments?.isErrorPage == false else { return }
        let url = core.flatMap { URL(string: $0.source) }
        MainActor.assumeIsolated {
          self?.delegate?.pageProgressChanged(0.6)
          self?.delegate?.pageCommitted(url)
        }
      }
      core.navigationCompleted.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.navigationCompleted(arguments) }
      }
      core.processFailed.addHandler { [weak self] _, arguments in
        guard let kind = arguments?.processFailedKind,
          kind == .browserProcessExited || kind == .renderProcessExited
        else { return }
        MainActor.assumeIsolated {
          if kind == .browserProcessExited { self?.processExited() }
          self?.setLoading(false)
          self?.delegate?.pageCrashed()
        }
      }
      core.webMessageReceived.addHandler { [weak self] _, arguments in
        guard let json = arguments?.webMessageAsJson, let entry = BrowserConsoleEntry(json: json)
        else { return }
        MainActor.assumeIsolated { self?.delegate?.pageLogged(entry) }
      }
      core.scriptDialogOpening.addHandler { _, arguments in
        // A page left as asked, whatever it would say first. The others are answered no.
        if arguments?.kind == .beforeunload { try? arguments?.accept() }
      }
      core.windowCloseRequested.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.delegate?.pageClosedItself() }
      }
      core.serverCertificateErrorDetected.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        let host = URL(string: arguments.requestUri)?.host ?? ""
        let accepted = MainActor.assumeIsolated { self?.acceptedHosts.contains(host) ?? false }
        arguments.action = accepted ? .alwaysAllow : .cancel
      }
      core.newWindowRequested.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.newWindowRequested(arguments) }
      }
      core.launchingExternalUriScheme.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.launchingApplication(arguments) }
      }
      core.permissionRequested.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.permissionRequested(arguments) }
      }
      core.downloadStarting.addHandler { [weak self] _, arguments in
        guard let arguments else { return }
        MainActor.assumeIsolated { self?.downloadStarting(arguments) }
      }
    }

    private func setLoading(_ isLoading: Bool) {
      self.isLoading = isLoading
      delegate?.pageLoadingChanged(isLoading)
    }

    private func navigationStarting(
      _ arguments: CoreWebView2NavigationStartingEventArgs, isMainFrame: Bool
    ) {
      if isMainFrame { isAboutToLoad = false }
      guard let url = URL(string: arguments.uri), let delegate else { return }
      // Another application's address comes again when it is about to open: decided there.
      if BrowserPageSchemes.contains(url) {
        // Ctrl and the middle button open a window here, never a navigation: no keys to read.
        let navigation = BrowserNavigation(
          url: url, isMainFrame: isMainFrame, isLink: arguments.isUserInitiated,
          followsPress: arguments.isUserInitiated, pageURL: address,
          sourceSite: { [address] in address.map { BrowserProject.site(of: $0) } ?? "" })
        if delegate.decideNavigation(navigation) == .cancel {
          arguments.cancel = true
          return
        }
      }
      guard isMainFrame else { return }
      navigation = arguments.navigationId
      netError = nil
      setLoading(true)
      delegate.pageProgressChanged(0.1)
      delegate.pageStartedNavigation()
    }

    private func navigationCompleted(_ arguments: CoreWebView2NavigationCompletedEventArgs) {
      let ended = arguments.navigationId
      guard ended == navigation else { return }
      let status = Int(arguments.httpStatusCode)
      // An answer of 404 is a page like another: WebView2 counts it as a failure.
      if arguments.isSuccess || status != 0 {
        return navigationEnded(status: status == 0 ? nil : status, failure: nil)
      }
      let failure = Self.failure(arguments.webErrorStatus)
      guard failure.kind == .other else { return navigationEnded(status: nil, failure: failure) }
      // WebView2 says "unknown" of a connection refused. Chromium's own word for it comes by
      // another way, maybe a moment later.
      Task { [weak self] in
        for _ in 0..<20 where self?.netError == nil && self?.navigation == ended {
          try? await Task.sleep(for: .milliseconds(50))
        }
        guard let self, self.navigation == ended, !self.isClosed else { return }
        self.navigationEnded(
          status: nil, failure: self.netError.map(BrowserPageFailure.init(netError:)) ?? failure)
      }
    }

    private func navigationEnded(status: Int?, failure: BrowserPageFailure?) {
      setLoading(false)
      delegate?.pageProgressChanged(1)
      delegate?.pageAnswered(status: status)
      if let failure {
        delegate?.pageFailed(failure)
      } else {
        delegate?.pageFinishedNavigation()
      }
    }

    private static func failure(_ status: CoreWebView2WebErrorStatus) -> BrowserPageFailure {
      switch status {
      case .operationCanceled, .connectionAborted:
        BrowserPageFailure(.cancelled, reason: "")
      case .cannotConnect:
        BrowserPageFailure(.cannotConnect, reason: "ERR_CONNECTION_REFUSED")
      case .disconnected:
        BrowserPageFailure(.offline, reason: "ERR_INTERNET_DISCONNECTED")
      case .certificateCommonNameIsIncorrect, .certificateExpired, .certificateRevoked,
        .certificateIsInvalid, .clientCertificateContainsErrors:
        BrowserPageFailure(.insecure, reason: "ERR_CERT_INVALID")
      case .serverUnreachable:
        BrowserPageFailure(.unreachable, reason: "ERR_ADDRESS_UNREACHABLE")
      case .hostNameNotResolved:
        BrowserPageFailure(.unreachable, reason: "ERR_NAME_NOT_RESOLVED")
      case .timeout:
        BrowserPageFailure(.unreachable, reason: "ERR_TIMED_OUT")
      case .connectionReset:
        BrowserPageFailure(.unreachable, reason: "ERR_CONNECTION_RESET")
      default:
        BrowserPageFailure(.other, reason: "WebView2 error \(status.rawValue)")
      }
    }

    // MARK: - What a page asks

    /// The window opens in a tab: WebView2 is given that tab's page, which keeps its opener — a
    /// sign-in page tells the page that opened it, then closes itself.
    private func newWindowRequested(_ arguments: CoreWebView2NewWindowRequestedEventArgs) {
      arguments.handled = true
      // As on the Mac: a window opens after a press of the user's, never by itself.
      guard arguments.isUserInitiated else { return }
      guard let delegate, let deferral = try? arguments.getDeferral() else { return }
      let window = BrowserWindowRequest(
        url: URL(string: arguments.uri) ?? URL(string: "about:blank")!,
        isLink: arguments.isUserInitiated, modifiers: Self.heldKeys(),
        button: Self.isHeld(VK_MBUTTON) ? .middle : .primary)
      var made: WebView2Page?
      _ = delegate.pageOpensWindow(window) {
        let page = WebView2Page(engine: engine, project: project)
        made = page
        return page
      }
      guard let made else {
        try? deferral.complete()
        return
      }
      made.whenReady { core in
        if let core { arguments.newWindow = core }
        try? deferral.complete()
      }
    }

    private static func isHeld(_ key: Int32) -> Bool { GetAsyncKeyState(key) < 0 }

    private static func heldKeys() -> BrowserLinkGesture.Modifiers {
      var modifiers: BrowserLinkGesture.Modifiers = []
      if isHeld(VK_CONTROL) { modifiers.insert(.command) }
      if isHeld(VK_SHIFT) { modifiers.insert(.shift) }
      if isHeld(VK_MENU) { modifiers.insert(.option) }
      return modifiers
    }

    private func launchingApplication(
      _ arguments: CoreWebView2LaunchingExternalUriSchemeEventArgs
    ) {
      // Never by WebView2, whose question is not the session's.
      arguments.cancel = true
      guard let url = URL(string: arguments.uri), let delegate else { return }
      let origin = arguments.initiatingOrigin
      let page = address
      let navigation = BrowserNavigation(
        url: url, isMainFrame: true, isLink: arguments.isUserInitiated,
        followsPress: arguments.isUserInitiated && press.isRecent, pageURL: page,
        sourceSite: {
          (URL(string: origin) ?? page).map { BrowserProject.site(of: $0) } ?? origin
        })
      // Opens outside: the delegate asks the user, and opens it only if they allow it.
      guard case .openApplication(let url, let effect) = delegate.decideNavigation(navigation)
      else { return }
      // Opens outside: the same question.
      Task { [weak delegate] in await delegate?.openApplication(url, effect) }
    }

    private func permissionRequested(_ arguments: CoreWebView2PermissionRequestedEventArgs) {
      // Asked again for each document, as on the Mac: nothing is kept in the profile.
      arguments.savesInProfile = false
      switch arguments.permissionKind {
      case .microphone, .camera:
        break
      case .autoplay, .multipleAutomaticDownloads:
        arguments.state = .allow
        return
      default:
        // As on the Mac: a place, a notification, the clipboard are not given to pages.
        arguments.state = .deny
        return
      }
      guard let deferral = try? arguments.getDeferral() else {
        arguments.state = .deny
        return
      }
      captures.append((arguments, deferral))
      guard captures.count == 1 else { return }
      Task { [weak self] in
        // The camera's request follows the microphone's: both are in the question.
        try? await Task.sleep(for: .milliseconds(50))
        await self?.answerCaptures()
      }
    }

    private func answerCaptures() async {
      let asked = captures
      captures = []
      // One question a site: a frame of another site does not get what the page is given.
      var sites: [String] = []
      var requests: [String: [(CoreWebView2PermissionRequestedEventArgs, Deferral)]] = [:]
      for capture in asked {
        let uri = capture.arguments.uri
        let site = URL(string: uri).map { BrowserProject.site(of: $0) } ?? uri
        if requests[site] == nil { sites.append(site) }
        requests[site, default: []].append((capture.arguments, capture.deferral))
      }
      for site in sites {
        let asked = requests[site] ?? []
        let kinds = Set(asked.map { $0.0.permissionKind.rawValue })
        let camera = kinds.contains(CoreWebView2PermissionKind.camera.rawValue)
        let single: BrowserMediaRequest = camera ? .camera : .microphone
        let request = kinds.count > 1 ? .cameraAndMicrophone : single
        let decision = await delegate?.decideCapture(request, site: site, isOnScreen: isOnScreen)
        for (arguments, deferral) in asked {
          arguments.state = decision == .grant ? .allow : .deny
          try? deferral.complete()
        }
      }
    }

    private func downloadStarting(_ arguments: CoreWebView2DownloadStartingEventArgs) {
      // No download window of WebView2's.
      arguments.handled = true
      guard let delegate, let deferral = try? arguments.getDeferral() else {
        arguments.cancel = true
        return
      }
      let name =
        arguments.resultFilePath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last
        .map(String.init) ?? ""
      let asks = delegate.asksBeforeEffects
      Task { [weak delegate] in
        if let destination = await delegate?.downloadDestination(suggested: name, asks: asks) {
          arguments.resultFilePath = destination.path.replacingOccurrences(of: "/", with: "\\")
        } else {
          arguments.cancel = true
        }
        try? deferral.complete()
      }
    }
  }
#endif
