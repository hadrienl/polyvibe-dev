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
  /// seconds. `POLYVIBE_PROOF_TERMINAL_END` names another text to wait for, for a program that
  /// fills the screen and prints no marker, as vim does.
  ///
  /// For the view's speed (#763), `POLYVIBE_PROOF_TERMINAL_SYNTHETIC` makes that many bytes of the
  /// flood's lines in the process instead of starting a shell, and, on Windows,
  /// `POLYVIBE_PROOF_TERMINAL_RESIZE` drags the window's edge that many steps in and out once the
  /// marker shows, before the measures are written.
  @MainActor
  final class ProofTerminal {
    static let shared = ProofTerminal()

    private static let input = ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_INPUT"]
    private static let measurePath =
      ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_MEASURE"]
    private static let wait =
      ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_WAIT"].flatMap(Double.init)
      ?? 120
    static let endMarker =
      ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_END"] ?? "POLYVIBE-END-OK"
    private static let syntheticBytes =
      ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_SYNTHETIC"].flatMap(Int.init)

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
      /// XAML's own frames on the window's thread, from `Rendering` to `Rendered` (#763).
      var xamlFrames = 0
      var xamlFrameSeconds = 0.0
      var slowestXamlFrame = 0.0
      var renderingAt: ContinuousClock.Instant?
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
      if let bytes = Self.syntheticBytes {
        model.startSynthetic(bytes: bytes)
      } else {
        model.start(input: Self.input)
      }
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
      #if os(Windows)
        observeXamlFrames()
      #endif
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
      // The flood starts once 16 KiB came: before it, the shell's prompt and the command. A screen
      // that keeps up reads the flood in slices smaller than that, as the console sends them.
      if measures.firstByte == nil {
        if measures.bytes + bytes >= 16 * 1024 {
          measures.firstByte = now - .seconds(seconds)
        } else {
          measures.bytesBeforeFlood += bytes
        }
      }
      measures.lastSlice = now
      measures.bytes += bytes
      measures.slices += 1
      measures.slowestSlice = max(measures.slowestSlice, seconds)
      measures.sliceSeconds += seconds
    }

    private var lastMarkerLook: ContinuousClock.Instant?
    private var markerLookScheduled = false

    /// All the output so far is on the screen: done if it shows the end's marker. Looked for at
    /// most every 100 ms, and once more after: in a flood the screen catches up with each read,
    /// and reading its whole frame each time would weigh on what is measured (#763).
    private func caughtUp() {
      guard Self.measurePath != nil, !written else { return }
      let now = ContinuousClock.now
      if let last = lastMarkerLook, (now - last).seconds < 0.1 {
        guard !markerLookScheduled else { return }
        markerLookScheduled = true
        NativeHooks.afterDelay(seconds: 0.1) { [weak self] in
          self?.markerLookScheduled = false
          self?.caughtUp()
        }
        return
      }
      lastMarkerLook = now
      if model.screen.frame().lines.contains(where: { $0.contains(Self.endMarker) }) {
        #if os(Windows)
          if let steps = Self.resizeSteps {
            if resize == nil { startResize(steps: steps) }
            return
          }
        #endif
        writeMeasures(reason: "marker")
      }
    }

    #if os(Windows)
      private static let resizeSteps =
        ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_RESIZE"].flatMap(Int.init)
        .flatMap { (1...50).contains($0) ? $0 : nil }

      /// The window's edge dragged (#763): what the view and the window did meanwhile.
      private struct ResizeMeasure {
        var began: ContinuousClock.Instant
        var lastStep: ContinuousClock.Instant
        var stepsEnded: ContinuousClock.Instant?
        var longestStepGap = 0.0
        var view: WindowsTerminalView.Counters
        var frames: Int
        var frameSeconds: Double
        var xamlFrames: Int
        var xamlFrameSeconds: Double
        var feedSeconds: Double
      }
      private var resize: ResizeMeasure?
      private var resizeReport: [String: Any] = [:]

      /// `steps` of 8 pixels narrower and lower, one every 16 ms as a mouse drags the window's
      /// corner, then as many back. The terminal's panel keeps its width: the height is what
      /// changes its grid, the width the conversation beside it.
      private func startResize(steps: Int) {
        let base = ProofRun.shared.windowSize
        let offsets = Array(1...steps) + Array((0..<steps).reversed())
        let sizes = offsets.map { (width: base.width - 8 * $0, height: base.height - 8 * $0) }
        proofLog("terminal: resize from \(base.width)x\(base.height), \(sizes.count) steps")
        resize = ResizeMeasure(
          began: .now, lastStep: .now, view: view.counters, frames: measures.frames,
          frameSeconds: measures.frameSeconds, xamlFrames: measures.xamlFrames,
          xamlFrameSeconds: measures.xamlFrameSeconds, feedSeconds: measures.sliceSeconds)
        var index = 0
        NativeHooks.every(milliseconds: 16) { [weak self] in
          guard let self, var measure = self.resize else { return false }
          let now = ContinuousClock.now
          measure.longestStepGap = max(measure.longestStepGap, (now - measure.lastStep).seconds)
          measure.lastStep = now
          if index >= sizes.count { measure.stepsEnded = now }
          self.resize = measure
          guard index < sizes.count else {
            // The last step's grid and frame, then the measures.
            NativeHooks.afterDelay(seconds: 1.5) { [weak self] in self?.finishResize() }
            return false
          }
          ProofRun.shared.resize(width: sizes[index].width, height: sizes[index].height)
          index += 1
          return true
        }
      }

      private func finishResize() {
        guard let resize, let ended = resize.stepsEnded else { return }
        // The last grid may still be on its way, after a slow reflow of the history.
        guard !view.regridScheduled else {
          NativeHooks.afterDelay(seconds: 0.25) { [weak self] in self?.finishResize() }
          return
        }
        let counters = view.counters
        let fitted = view.fittedGrid
        resizeReport = [
          "resizeSteps": (Self.resizeSteps ?? 0) * 2,
          "resizeSeconds": (ended - resize.began).seconds,
          "resizeLongestStepGapSeconds": resize.longestStepGap,
          "resizeSizeEvents": counters.sizeEvents - resize.view.sizeEvents,
          "resizeGridChanges": counters.gridChanges - resize.view.gridChanges,
          "resizeRegridSeconds": counters.regridSeconds - resize.view.regridSeconds,
          "resizeRowsBuilt": counters.rowsBuilt - resize.view.rowsBuilt,
          "resizeFrames": measures.frames - resize.frames,
          "resizeFrameSeconds": measures.frameSeconds - resize.frameSeconds,
          "resizeXamlFrames": measures.xamlFrames - resize.xamlFrames,
          "resizeXamlFrameSeconds": measures.xamlFrameSeconds - resize.xamlFrameSeconds,
          "resizeFeedSeconds": measures.sliceSeconds - resize.feedSeconds,
          // The grid fits the view once the drag is over: the last size was not skipped.
          "resizeGridFits": fitted.map {
            $0.columns == model.screen.terminal.cols && $0.rows == model.screen.terminal.rows
          } ?? false,
        ]
        writeMeasures(reason: "marker")
      }

      /// XAML's frames on the window's thread: its layout and its rendering of what the view made.
      private func observeXamlFrames() {
        CompositionTarget.rendering.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated { self?.measures.renderingAt = .now }
        }
        CompositionTarget.rendered.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated {
            guard let self, let began = self.measures.renderingAt else { return }
            self.measures.renderingAt = nil
            let seconds = (ContinuousClock.now - began).seconds
            self.measures.xamlFrames += 1
            self.measures.xamlFrameSeconds += seconds
            self.measures.slowestXamlFrame = max(self.measures.slowestXamlFrame, seconds)
          }
        }
      }
    #endif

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
      // The output's way to the screen (#763).
      let counters = model.counters
      report["behindSeconds"] = counters.behindSeconds
      report["wakes"] = counters.wakes
      report["throttledSeconds"] = counters.throttledSeconds
      report["largestBacklog"] = counters.largestBacklog
      report["synthetic"] = Self.syntheticBytes != nil
      #if os(Windows)
        report["xamlFrames"] = measures.xamlFrames
        report["xamlFrameSeconds"] = measures.xamlFrameSeconds
        report["slowestXamlFrameSeconds"] = measures.slowestXamlFrame
        report["rowsBuilt"] = view.counters.rowsBuilt
        report["elementsMade"] = view.counters.elementsMade
        report.merge(resizeReport) { _, new in new }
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
