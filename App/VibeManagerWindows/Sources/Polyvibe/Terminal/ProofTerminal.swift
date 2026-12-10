#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeTerminalScreen

  #if os(Linux)
    import CGtk
    import Gtk
    import GtkBackend

    typealias PlatformTerminalView = LinuxTerminalView
  #else
    import WinUI
    import WinUIBackend

    typealias PlatformTerminalView = WindowsTerminalView
  #endif

  /// The proof window's terminal (#503): one shell for the life of the window, shown in the
  /// Terminal panel each time it opens.
  ///
  /// For the CI, `POLYVIBE_PROOF_TERMINAL=1` opens the panel at the launch,
  /// `POLYVIBE_PROOF_TERMINAL_INPUT` is typed into the shell, and the measures go to
  /// `POLYVIBE_PROOF_TERMINAL_MEASURE` once the screen shows `POLYVIBE-END-OK` — which the input
  /// prints, computed, so that its echo does not count — or after `POLYVIBE_PROOF_TERMINAL_WAIT`
  /// seconds.
  @MainActor
  final class ProofTerminal {
    static let shared = ProofTerminal()

    private static let input = ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_INPUT"]
    private static let measurePath =
      ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_MEASURE"]
    private static let wait =
      ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_WAIT"].flatMap(Double.init)
      ?? 120
    static let endMarker = "POLYVIBE-END-OK"

    let model: TerminalPanelModel
    let view: PlatformTerminalView
    private var measures = Measures()
    private var written = false

    private struct Measures {
      var firstByte: ContinuousClock.Instant?
      var bytesBeforeFlood = 0
      var droppedBytes = 0
      var replays = 0
      var lastSlice: ContinuousClock.Instant?
      var bytes = 0
      var slices = 0
      var slowestSlice = 0.0
      var sliceSeconds = 0.0
      var frameSeconds = 0.0
      var frames = 0
      var slowestFrame = 0.0
      var latestTick: ContinuousClock.Instant?
      var longestTickGap = 0.0
    }

    private init() {
      model = TerminalPanelModel(palette: .light)
      view = PlatformTerminalView(model: model)
      model.onSliceRead = { [weak self] bytes, seconds in self?.sliceRead(bytes, seconds) }
      model.onCaughtUp = { [weak self] in self?.caughtUp() }
      model.onReplay = { [weak self] dropped in
        self?.measures.droppedBytes += dropped
        self?.measures.replays += 1
      }
      view.onDraw = { [weak self] seconds in self?.frameDrawn(seconds) }
    }

    /// The panel shows: the shell starts the first time.
    func shown() {
      if !model.isStarted { proofLog("terminal: shown") }
      model.start(input: Self.input)
      view.focus()
      #if os(Windows)
        // The terminal's peer from the start, as when a screen reader looks: what the program
        // writes is then announced, and counted (#744).
        if ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_UIA"] == "1",
          view.accessibility.peer == nil
        {
          _ = try? view.root.onCreateAutomationPeer()
        }
      #endif
      guard Self.measurePath != nil, measures.latestTick == nil else { return }
      measures.latestTick = .now
      startTicks()
      NativeHooks.afterDelay(seconds: Self.wait) { [weak self] in
        self?.writeMeasures(reason: "wait")
      }
    }

    /// Light or dark as the system is, as the Mac's view follows its appearance.
    func apply(colorScheme: ColorScheme) {
      view.follow(dark: colorScheme == .dark)
    }

    // MARK: Measures

    private func sliceRead(_ bytes: Int, _ seconds: Double) {
      let now = ContinuousClock.now
      // The flood starts with the first slice of 16 KiB or more: before it, the shell's prompt.
      if measures.firstByte == nil, bytes >= 16 * 1024 {
        measures.firstByte = now
      }
      measures.lastSlice = now
      if measures.firstByte == nil { measures.bytesBeforeFlood += bytes }
      measures.bytes += bytes
      measures.slices += 1
      measures.slowestSlice = max(measures.slowestSlice, seconds)
      measures.sliceSeconds += seconds
    }

    /// All the output so far is on the screen: done if it shows the end's marker.
    private func caughtUp() {
      if Self.measurePath != nil,
        model.screen.frame().lines.contains(where: { $0.contains(Self.endMarker) })
      {
        writeMeasures(reason: "marker")
      }
    }

    private func frameDrawn(_ seconds: Double) {
      measures.frames += 1
      measures.slowestFrame = max(measures.slowestFrame, seconds)
      measures.frameSeconds += seconds
    }

    /// A tick every 10 ms from the main loop, at the default priority: the longest gap between two
    /// is how long the window could not answer.
    private func startTicks() {
      NativeHooks.every(milliseconds: 10) { [weak self] in
        guard let self, !self.written else { return false }
        let now = ContinuousClock.now
        if let latest = self.measures.latestTick {
          self.measures.longestTickGap = max(self.measures.longestTickGap, (now - latest).seconds)
        }
        self.measures.latestTick = now
        return true
      }
    }

    private func writeMeasures(reason: String) {
      guard let path = Self.measurePath, !written else { return }
      written = true
      let frame = model.screen.frame()
      var report: [String: Any] = [
        "reason": reason,
        "bytes": measures.bytes,
        "slices": measures.slices,
        "slowestSliceSeconds": measures.slowestSlice,
        "frames": measures.frames,
        "slowestFrameSeconds": measures.slowestFrame,
        "longestMainLoopGapSeconds": measures.longestTickGap,
        "columns": frame.columns,
        "rows": frame.rows.count,
        "scale": view.currentScale,
        "screen": frame.lines,
        "background": String(
          format: "#%02x%02x%02x", frame.background.red, frame.background.green,
          frame.background.blue),
        "droppedBytes": measures.droppedBytes,
        "replays": measures.replays,
        "floodBytes": 0,
        // The window's own work: what the screen took to read the output, and to draw it.
        "totalSliceSeconds": measures.sliceSeconds,
        "totalFrameSeconds": measures.frameSeconds,
        // The cursor's blinking (#744): whether it blinks as the measures are written, with the
        // keyboard or without, and how many times it showed or hid.
        "focused": model.screen.isFocused,
        "cursorBlinks": frame.cursor?.blinks ?? false,
        "cursorBlinking": view.blink.isBlinking,
        "blinkPhases": view.blinkPhases,
      ]
      #if os(Linux)
        report["slowestBlinkDrawSeconds"] = view.slowestBlinkDraw
      #endif
      #if os(Windows)
        // The terminal's text as UI Automation reads it (#744).
        if ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_UIA"] == "1" {
          report.merge(view.accessibilityProbe()) { _, new in new }
        }
      #endif
      if let first = measures.firstByte, let last = measures.lastSlice {
        let seconds = (last - first).seconds
        let flood = measures.bytes - measures.bytesBeforeFlood
        report["floodBytes"] = flood
        report["floodSeconds"] = seconds
        if seconds > 0 { report["floodMebibytesPerSecond"] = Double(flood) / seconds / 1_048_576 }
      }
      if let data = try? JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      {
        FileManager.default.createFile(atPath: path, contents: data)
      }
      proofLog("terminal: measures written (\(reason))")
    }
  }

  #if os(Linux)
    /// The Terminal panel's content on Linux: the terminal view, as large as the panel.
    struct TerminalPanelContent: GtkWidgetRepresentable {
      func makeGtkWidget(context: Context) -> Gtk.DrawingArea {
        let terminal = ProofTerminal.shared
        terminal.apply(colorScheme: context.environment.colorScheme)
        NativeHooks.postToMain { ProofTerminal.shared.shown() }
        return terminal.view.area
      }

      func updateGtkWidget(_: Gtk.DrawingArea, context: Context) {
        ProofTerminal.shared.apply(colorScheme: context.environment.colorScheme)
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, gtkWidget _: Gtk.DrawingArea, context _: Context
      ) -> ViewSize {
        ViewSize(proposal.width ?? 640, proposal.height ?? 400)
      }
    }
  #else
    /// The Terminal panel's content on Windows: the terminal view, as large as the panel.
    struct TerminalPanelContent: WinUIElementRepresentable {
      /// The host of the panel shown last, whose terminal the next one takes back: an element
      /// has one parent, and appending it to another while it has one fails.
      @MainActor private static weak var lastHost: WinUI.ContentControl?

      func makeWinUIElement(context: Context) -> WinUI.ContentControl {
        let terminal = ProofTerminal.shared
        terminal.apply(colorScheme: context.environment.colorScheme)
        NativeHooks.postToMain { ProofTerminal.shared.shown() }
        Self.lastHost?.content = nil
        let host = WinUI.ContentControl()
        host.isTabStop = false
        host.horizontalContentAlignment = .stretch
        host.verticalContentAlignment = .stretch
        host.content = terminal.view.root
        Self.lastHost = host
        return host
      }

      func updateWinUIElement(_: WinUI.ContentControl, context: Context) {
        ProofTerminal.shared.apply(colorScheme: context.environment.colorScheme)
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, winUIElement _: WinUI.ContentControl, context _: Context
      ) -> ViewSize {
        ViewSize(proposal.width ?? 640, proposal.height ?? 400)
      }
    }
  #endif
#endif
