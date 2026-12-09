#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend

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

    /// Keeps the window's queue, which the driver's thread posts its steps to.
    static func prepare(window: NativeWindow) {
      queue = window.dispatcherQueue
    }

    /// WinUI's title bar is left as SwiftCrossUI sets it.
    static func decorate(window _: NativeWindow) {
      // Nothing: SwiftCrossUI has no toolbar, and the proof keeps WinUI's own title bar.
    }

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
      let previous = SetWindowLongPtrW(hwnd, GWLP_WNDPROC, unsafeBitCast(procedure, to: LONG_PTR.self))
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

    static func scroll(_ scrollView: NativeScrollView, to fraction: Double) {
      _ = try? scrollView.changeView(nil, scrollView.scrollableHeight * fraction, nil, true)
    }

    static func contentHeight(of scrollView: NativeScrollView) -> Double {
      scrollView.extentHeight
    }

    /// The window's client area, in pixels, which are points at 100 %.
    static func resize(_ window: NativeWindow, width: Int, height: Int) {
      try? window.appWindow.resizeClient(UWP.SizeInt32(width: Int32(width), height: Int32(height)))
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
        "computerName": ProcessInfo.processInfo.hostName,
        "processorCount": ProcessInfo.processInfo.activeProcessorCount,
        "memoryGiB": Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824,
        "graphicsAdapters": graphicsAdapters(),
        "screen": "\(GetSystemMetrics(SM_CXSCREEN))x\(GetSystemMetrics(SM_CYSCREEN)) px",
        "accentButtonStyle": accentStyle,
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
