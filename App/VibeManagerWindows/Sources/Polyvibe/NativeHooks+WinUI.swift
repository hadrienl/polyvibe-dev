#if os(Windows)
  import CMainQueue
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeApplication
  import VibeDesktopComposition
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  typealias NativeWindow = WinUI.Window
  typealias NativeScrollView = WinUI.ScrollViewer
  typealias NativeTextField = WinUI.TextBox

  /// What the proof window asks of WinUI 3 directly, where SwiftCrossUI has no API for it.
  @MainActor
  enum NativeHooks {
    /// The window's dispatcher queue, kept for the driver's thread, which hands it its steps.
    nonisolated(unsafe) private static var queue: WinAppSDK.DispatcherQueue?

    /// Whether WinUI's accent button style was found for the main actions.
    private static var accentStyle = "not looked for"

    /// Keeps the window's queue, which the driver's thread posts its steps to, and has the message
    /// loop serve the main actor at once, which swift-winui does every 50 ms at best.
    static func prepare(window: NativeWindow) {
      queue = window.dispatcherQueue
      if polyvibe_main_queue_serve() == 0 { proofLog("the main queue is served by a timer only") }
    }

    /// WinUI's title bar is left as SwiftCrossUI sets it.
    static func decorate(window _: NativeWindow) {
      // Nothing: SwiftCrossUI has no toolbar, and the proof keeps WinUI's own title bar.
    }

    /// Nothing: the loop of #848 is GTK's alone.
    static func fitContent(of _: NativeWindow) {}

    /// Calls `handler` each time WinUI has rendered a frame.
    static func observeFrames(of _: NativeWindow, _ handler: @escaping @MainActor () -> Void) {
      CompositionTarget.rendered.addHandler { _, _ in
        MainActor.assumeIsolated { handler() }
      }
    }

    /// Calls `began` when the window receives `WM_SIZE`, before WinUI handles it, and `ended` once
    /// it has: SwiftCrossUI lays the window out from WinUI's `SizeChanged`, raised meanwhile. The
    /// window's procedure is replaced by one that calls the previous one between the two.
    static func observeResizes(
      of window: NativeWindow, began: @escaping @MainActor () -> Void,
      ended: @escaping @MainActor () -> Void
    ) {
      guard previousProcedure == nil, let hwnd = window.getHWND() else { return }
      resizeBegan = began
      resizeEnded = ended
      let procedure: WNDPROC = { hwnd, message, wParam, lParam in
        let isResize = message == UINT(WM_SIZE) && wParam != WPARAM(SIZE_MINIMIZED)
        if isResize { MainActor.assumeIsolated { NativeHooks.resizeBegan?() } }
        let result = CallWindowProcW(NativeHooks.previousProcedure, hwnd, message, wParam, lParam)
        if isResize { MainActor.assumeIsolated { NativeHooks.resizeEnded?() } }
        return result
      }
      let previous = SetWindowLongPtrW(
        hwnd, GWLP_WNDPROC, unsafeBitCast(procedure, to: LONG_PTR.self))
      previousProcedure = unsafeBitCast(previous, to: WNDPROC.self)
    }

    nonisolated(unsafe) private static var previousProcedure: WNDPROC?
    nonisolated(unsafe) private static var resizeBegan: (@MainActor () -> Void)?
    nonisolated(unsafe) private static var resizeEnded: (@MainActor () -> Void)?

    /// Sets the field's text as typing does: WinUI raises `TextChanged`, which SwiftCrossUI hands
    /// to the field's binding.
    static func setText(of field: NativeTextField, to text: String) {
      field.text = text
    }

    /// Runs `work` on the window's thread once it has nothing more urgent to do; dropped if the
    /// window's queue is not there yet or refuses it.
    nonisolated static func afterIdle(_ work: @escaping @MainActor @Sendable () -> Void) {
      _ = try? queue?.tryEnqueue(.low) {
        MainActor.assumeIsolated { work() }
      }
    }

    /// Runs `work` on the window's thread, after what is more urgent, rendering included.
    nonisolated static func postToMain(_ work: @escaping @MainActor @Sendable () -> Void) {
      let posted =
        (try? queue?.tryEnqueue(.low) {
          MainActor.assumeIsolated { work() }
        }) ?? false
      if posted != true {
        // The driver waits for every step: a step never run would hold it for ever.
        proofLog("could not post to the window's queue")
        exit(3)
      }
    }

    /// Runs `work` on the window's thread in `seconds` (#503).
    static func afterDelay(seconds: Double, _ work: @escaping @MainActor () -> Void) {
      every(milliseconds: UInt32(max(0, seconds * 1000)), repeats: false) {
        work()
        return false
      }
    }

    /// Runs `work` on the window's thread every `milliseconds` while it returns true (#503).
    static func every(
      milliseconds: UInt32, repeats: Bool = true, _ work: @escaping @MainActor () -> Bool
    ) {
      guard let timer = try? queue?.createTimer() else { return }
      // A TimeSpan counts 100 ns.
      timer.interval = WindowsFoundation.TimeSpan(duration: Int64(milliseconds) * 10_000)
      timer.isRepeating = repeats
      let id = ObjectIdentifier(timer)
      timers[id] = timer
      timer.tick.addHandler { timer, _ in
        MainActor.assumeIsolated {
          guard work(), repeats else {
            try? timer?.stop()
            NativeHooks.timers[id] = nil
            return
          }
        }
      }
      try? timer.start()
    }

    /// The timers running, kept until they end.
    private static var timers: [ObjectIdentifier: WinAppSDK.DispatcherQueueTimer] = [:]

    static func scroll(_ scrollView: NativeScrollView, to fraction: Double) {
      _ = try? scrollView.changeView(nil, scrollView.scrollableHeight * fraction, nil, true)
    }

    static func contentHeight(of scrollView: NativeScrollView) -> Double {
      scrollView.extentHeight
    }

    /// To the end: WinUI clamps the offset to the content it has measured by the time it scrolls.
    static func scrollToEnd(_ scrollView: NativeScrollView) {
      _ = try? scrollView.changeView(nil, Double(Int32.max), nil, true)
    }

    /// Calls `action` when the window closes: the measures' last write.
    static func observeClose(of window: NativeWindow, _ action: @escaping @MainActor () -> Void) {
      window.closed.addHandler { _, _ in
        MainActor.assumeIsolated { action() }
      }
    }

    static func verticalOffset(of scrollView: NativeScrollView) -> Double {
      scrollView.verticalOffset
    }

    static func scroll(_ scrollView: NativeScrollView, toOffset offset: Double) {
      _ = try? scrollView.changeView(
        nil, min(max(offset, 0), scrollView.scrollableHeight), nil, true)
    }

    /// Calls `action` each time the scroll view arrives at its top, moved there by a person.
    static func observeScrolledToTop(
      _ scrollView: NativeScrollView, _ action: @escaping @MainActor () -> Void
    ) {
      let state = TopWatch()
      scrollView.viewChanged.addHandler { [weak scrollView] _, _ in
        MainActor.assumeIsolated {
          guard let scrollView else { return }
          let atTop = scrollView.verticalOffset <= 1
          if !atTop {
            state.wasAway = true
          } else if state.wasAway && !ProofRun.shared.scrolledByProgramRecently {
            state.wasAway = false
            action()
          }
        }
      }
    }

    /// Opens WinUI's split view at the sidebar's width before SwiftCrossUI first lays it out.
    /// SwiftCrossUI lays the sidebar out at the split view's pane width, WinUI's default 320, then
    /// sets that width to the sidebar's least width, 280, while it commits, and lays out again only
    /// at the next resize: the first image showed the sidebar shifted out of its pane and the
    /// detail out of the window. `element` is the split view, or a panel holding it.
    static func prepareSplitView(
      _ element: WinUI.FrameworkElement, sidebarWidth: Int = ProofLayout.sidebarWidth
    ) {
      guard let splitView = findSplitView(in: element, depth: 4) else {
        splitViewPreparation = "split view not found under \(type(of: element))"
        return
      }
      splitView.openPaneLength = Double(sidebarWidth)
      // The window's own surface shows through (#881).
      splitView.paneBackground = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      splitViewPreparation = "pane width set to \(sidebarWidth) before the first layout"
    }

    /// Nothing: what GTK remembers of the keyboard is GTK's alone.
    static func prepareColumns(_: WinUI.FrameworkElement) {}

    /// What `prepareSplitView` did, for the measures.
    private(set) static var splitViewPreparation = "not tried"

    private static func findSplitView(in element: WinUI.UIElement?, depth: Int) -> WinUI.SplitView?
    {
      if let splitView = element as? WinUI.SplitView { return splitView }
      guard depth > 0, let panel = element as? WinUI.Panel, let children = panel.children else {
        return nil
      }
      for index in 0..<children.count {
        if let found = findSplitView(in: children[index], depth: depth - 1) { return found }
      }
      return nil
    }

    /// Shows the file in Explorer, selected: one that exists, its path quoted whole — a quote in it
    /// would end the argument and add one of its own (`ConversationFileLink` refuses them too).
    static func reveal(path: String) {
      guard !path.contains("\""), FileManager.default.fileExists(atPath: path) else { return }
      _ = "explorer.exe".withCString(encodedAs: UTF16.self) { file in
        "/select,\"\(path)\"".withCString(encodedAs: UTF16.self) { parameters in
          ShellExecuteW(nil, nil, file, parameters, nil, SW_SHOWNORMAL)
        }
      }
    }

    /// The primary screen's work area — less the taskbar — in the points SwiftCrossUI sizes
    /// windows in. Before WinUI starts, the process is not yet aware of the screen's scale and
    /// Windows gives both in points; after, both in pixels: the ratio is the same.
    nonisolated static func workAreaInPoints() -> (width: Int, height: Int)? {
      var area = RECT()
      guard SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &area, 0) else { return nil }
      let scale = Double(GetDpiForSystem()) / Double(USER_DEFAULT_SCREEN_DPI)
      guard scale > 0 else { return nil }
      return (
        Int(Double(area.right - area.left) / scale), Int(Double(area.bottom - area.top) / scale)
      )
    }

    /// The Windows App Runtime 1.5, which WinUI 3 needs. The installer puts it on the computer; when
    /// it is missing, as it may be for the portable archive, Polyvibe says so, offers Microsoft's page
    /// and leaves: it carries no program of Microsoft's to install it with (#514). swift-winui would
    /// otherwise have the bootstrapper say it, in English. Returns what was found, for the measures.
    nonisolated static func requireWindowsAppRuntime() -> [String: Any]? {
      guard let packages = packageNames() else { return ["state": "not checked"] }
      // As installer.iss looks for them. The framework alone, which an application of the Store
      // brings, is not enough for a program that is not one: Microsoft's bootstrapper also needs the
      // package that keeps it in use (DDLM), 5001 being 1.5's number.
      if ["Microsoft.WindowsAppRuntime.1.5_", "Microsoft.WinAppRuntime.DDLM.5001."].allSatisfy({
        needed in packages.contains { $0.hasPrefix(needed) && $0.contains("_x64_") }
      }) {
        return ["state": "present"]
      }
      proofLog("Windows App Runtime 1.5 missing: Microsoft's page is offered")
      let text = WindowsAppRuntimeMissing.message + "\n\n" + WindowsAppRuntimeMissing.question
      let answer = text.withCString(encodedAs: UTF16.self) { text in
        WindowsAppRuntimeMissing.title.withCString(encodedAs: UTF16.self) { title in
          MessageBoxW(nil, text, title, UINT(MB_YESNO | MB_ICONWARNING | MB_SETFOREGROUND))
        }
      }
      if answer == IDYES {
        // The application starts on the main thread, which is the main actor's.
        MainActor.assumeIsolated {
          _ = SystemActions.Opener().open(.inBrowser(WindowsAppRuntimeMissing.page))
        }
      }
      exit(1)
    }

    /// The full names of this user's packages, as Windows keeps them; nil when it does not say.
    nonisolated private static func packageNames() -> [String]? {
      let path =
        #"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages"#
      var key: HKEY?
      let status = path.withCString(encodedAs: UTF16.self) {
        RegOpenKeyExW(HKEY_CURRENT_USER, $0, 0, REGSAM(KEY_ENUMERATE_SUB_KEYS), &key)
      }
      guard status == ERROR_SUCCESS, let key else { return nil }
      defer { RegCloseKey(key) }
      var names: [String] = []
      while true {
        // A key's name has 255 characters at most.
        var buffer = [WCHAR](repeating: 0, count: 256)
        var length = DWORD(buffer.count)
        guard
          RegEnumKeyExW(key, DWORD(names.count), &buffer, &length, nil, nil, nil, nil)
            == ERROR_SUCCESS
        else { return names }
        names.append(String(decoding: buffer.prefix(Int(length)), as: UTF16.self))
      }
    }

    /// The window's client area, in pixels, which are points at 100 %.
    static func resize(_ window: NativeWindow, width: Int, height: Int) {
      guard let appWindow = window.appWindow else { return }
      try? appWindow.resizeClient(UWP.SizeInt32(width: Int32(width), height: Int32(height)))
      // Windows adds a title bar of its own, though the application draws in it: taken back.
      let extra = appWindow.clientSize.height - Int32(height)
      guard extra > 0, extra < Int32(height) else { return }
      try? appWindow.resizeClient(
        UWP.SizeInt32(width: Int32(width), height: Int32(height) - extra))
    }

    static func size(of window: NativeWindow) -> WindowSize {
      let size = window.appWindow.clientSize
      return WindowSize(width: Int(size.width), height: Int(size.height))
    }

    /// The process's age, from its creation time as Windows recorded it.
    nonisolated static func processAgeSeconds() -> Double? {
      var creation = FILETIME()
      var exit = FILETIME()
      var kernel = FILETIME()
      var user = FILETIME()
      guard GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user) else {
        return nil
      }
      var now = FILETIME()
      GetSystemTimePreciseAsFileTime(&now)
      return Double(ticks(now) - ticks(creation)) / 10_000_000
    }

    /// The machine the measures were taken on: its name, processor, graphics adapters and screen,
    /// so that a runner without a GPU (« Microsoft Basic Display Adapter ») is never taken for a
    /// person's computer.
    static func machineDescription(window: NativeWindow?) -> [String: Any] {
      var description: [String: Any] = [
        "backend": "WinUIBackend",
        "swiftCrossUI": ProofBuild.swiftCrossUICommit,
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "processorCount": ProcessInfo.processInfo.activeProcessorCount,
        "memoryGiB": Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824,
        "graphicsAdapters": graphicsAdapters(),
        "screen": "\(GetSystemMetrics(SM_CXSCREEN))x\(GetSystemMetrics(SM_CYSCREEN)) px",
        "accentButtonStyle": accentStyle,
        "splitView": splitViewPreparation,
      ]
      if let processor = registryString(
        #"HARDWARE\DESCRIPTION\System\CentralProcessor\0"#, "ProcessorNameString")
      {
        description["processor"] = processor.trimmingCharacters(in: .whitespaces)
      }
      if let build = registryString(
        #"SOFTWARE\Microsoft\Windows NT\CurrentVersion"#, "ProductName")
      {
        // Windows 11 still calls itself « Windows 10 » here; the build number tells them apart.
        description["productName"] = build
      }
      if let scale = window?.content?.xamlRoot?.rasterizationScale {
        description["scaleFactor"] = scale
      }
      return description
    }

    /// The display adapters Windows lists, by name, each once.
    private static func graphicsAdapters() -> [String] {
      var names: [String] = []
      var index: DWORD = 0
      while true {
        var device = DISPLAY_DEVICEW()
        device.cb = DWORD(MemoryLayout<DISPLAY_DEVICEW>.size)
        guard EnumDisplayDevicesW(nil, index, &device, 0) else { break }
        let name = withUnsafeBytes(of: device.DeviceString) { raw in
          String(decoding: raw.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
        }
        if !name.isEmpty && !names.contains(name) { names.append(name) }
        index += 1
      }
      return names
    }

    /// A string value under `HKEY_LOCAL_MACHINE`.
    private static func registryString(_ key: String, _ value: String) -> String? {
      var buffer = [UInt16](repeating: 0, count: 512)
      var size = DWORD(buffer.count * 2)
      let status = key.withCString(encodedAs: UTF16.self) { key in
        value.withCString(encodedAs: UTF16.self) { value in
          RegGetValueW(HKEY_LOCAL_MACHINE, key, value, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size)
        }
      }
      guard status == ERROR_SUCCESS else { return nil }
      return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// WinUI's `AccentButtonStyle`, the accent-coloured button of the main action, when the
    /// application's resources hold it.
    static func applyAccentStyle(to button: WinUI.Button) {
      guard let resources = Application.current?.resources,
        resources.hasKey("AccentButtonStyle"),
        let style = resources.lookup("AccentButtonStyle") as? WinUI.Style
      else {
        accentStyle = "missing from the application's resources"
        return
      }
      button.style = style
      accentStyle = "applied"
    }

    nonisolated private static func ticks(_ time: FILETIME) -> Int64 {
      Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime)
    }
  }

  /// Whether a scroll view has left its top since it last arrived there.
  private final class TopWatch {
    var wasAway = false
  }

  extension View {
    /// A message's box, as Windows 11 draws a card: a faint fill with rounded corners.
    func proofCard() -> some View {
      background(Color(white: 0.5, opacity: 0.12)).cornerRadius(8)
    }
  }

  extension SwiftCrossUI.Button {
    func proofSuggestedAction() -> some View {
      inspect { button in NativeHooks.applyAccentStyle(to: button) }
    }
  }
#endif
