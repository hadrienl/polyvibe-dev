#if os(Windows)
  import CTerminalUIA
  import CWinRT
  import Foundation
  import VibeTerminalScreen
  @_spi(WinRTInternal) import WinUI
  @_spi(WinRTInternal) import WindowsFoundation

  /// Where the peer's making stops, in the proof's log (#744).
  private let isUIAProof = ProcessInfo.processInfo.environment["POLYVIBE_PROOF_TERMINAL_UIA"] == "1"
  private func uiaLog(_ message: @autoclosure () -> String) {
    if isUIAProof { proofLog(message()) }
  }

  /// The terminal's control: a content control whose automation peer has the text a screen
  /// reader reads (#744).
  final class TerminalRootControl: WinUI.ContentControl {
    /// Makes the peer from XAML's own for the control, which it wraps.
    var makePeer: ((WinUI.AutomationPeer?) -> WinUI.AutomationPeer?)?
    /// The peer given, given again: XAML's own is made once, and not asked again while it is made.
    private var peer: WinUI.AutomationPeer?
    private var isMaking = false

    override func onCreateAutomationPeer() throws -> WinUI.AutomationPeer! {
      if let peer {
        uiaLog("uia: peer given again")
        return peer
      }
      if isMaking {
        uiaLog("uia: peer asked while XAML's is made")
        return nil
      }
      uiaLog("uia: peer asked")
      isMaking = true
      defer { isMaking = false }
      let standard = try super.onCreateAutomationPeer()
      uiaLog("uia: XAML's peer \(standard == nil ? "none" : "made")")
      let made = makePeer?(standard) ?? standard
      if made !== standard { peer = made }
      return made
    }
  }

  /// What Narrator reads of the terminal, as VoiceOver reads it on the Mac
  /// (`TerminalAccessibleText`): one text, the history then the screen, line by line, with the
  /// caret at the cursor — UI Automation's text pattern — and what a program writes, announced.
  ///
  /// swift-winui projects neither `FrameworkElementAutomationPeer` nor the text pattern's
  /// interfaces: the peer is a plain `AutomationPeer` that asks XAML's own peer for the control
  /// what it knows (its place, its parent, the keyboard), and the pattern is written in C
  /// (CTerminalUIA).
  final class TerminalAutomationPeer: WinUI.AutomationPeer {
    private let standard: WinUI.AutomationPeer?
    /// Whether XAML has a peer of its own for the control, which this one asks.
    var hasStandard: Bool { standard != nil }
    private let text: OpaquePointer
    private var hasElement = false
    /// Whether XAML is being asked for the peer's element: it asks for the pattern again meanwhile.
    private var isMakingElement = false

    init(standard: WinUI.AutomationPeer?) {
      self.standard = standard
      text = polyvibe_uia_text_new()
      super.init()
    }

    deinit {
      polyvibe_uia_text_release(text)
    }

    /// The terminal's text now: `units` UTF-16, the caret and the lines shown in them.
    func update(units: [UInt16], caret: Int, visible: Range<Int>) {
      units.withUnsafeBufferPointer {
        polyvibe_uia_text_update(
          text, $0.baseAddress, UInt32($0.count), UInt32(max(0, caret)),
          UInt32(max(0, visible.lowerBound)), UInt32(max(0, visible.upperBound)))
      }
    }

    /// A new reference to the text pattern, as XAML receives it.
    func textPattern() -> WindowsFoundation.IInspectable? {
      if !hasElement, !isMakingElement {
        uiaLog("uia: element asked")
        isMakingElement = true
        let element = try? providerFromPeer(self)
        isMakingElement = false
        uiaLog("uia: element \(element == nil ? "none" : "made")")
        let abi: UnsafeMutablePointer<
          __x_ABI_CMicrosoft_CUI_CXaml_CAutomation_CProvider_CIIRawElementProviderSimple
        >? = element?._getABI()
        if let abi {
          polyvibe_uia_text_set_element(text, UnsafeMutableRawPointer(abi))
          hasElement = true
        }
      }
      guard let raw = polyvibe_uia_text_provider(text) else { return nil }
      // The wrapper takes a reference of its own: the one the provider was made with goes.
      let object = WindowsFoundation.IInspectable(
        ComPtr(raw.assumingMemoryBound(to: C_IInspectable.self)))
      object.Release()
      return object
    }

    /// XAML's peer, asked on this thread unless it is already being asked: some of its answers ask
    /// the control's peer — this one — again, which asked it, without end (the stack overflowed).
    private func ask<T>(_ question: String, _ fallback: T, _ body: (WinUI.AutomationPeer) throws -> T?)
      -> T
    {
      guard let standard else { return fallback }
      let key = "PolyvibeTerminalPeerAsking"
      let thread = Thread.current.threadDictionary
      if let asking = thread[key] as? String {
        uiaLog("uia: \(question) asked again while XAML's peer answers \(asking)")
        return fallback
      }
      thread[key] = question
      defer { thread[key] = nil }
      return (try? body(standard)) ?? fallback
    }

    override func getPatternCore(_ patternInterface: WinUI.PatternInterface) throws -> Any! {
      if patternInterface == .text {
        uiaLog("uia: text pattern asked")
        return textPattern()
      }
      return ask("pattern", nil as Any?) { try $0.getPattern(patternInterface) }
    }

    override func getAutomationControlTypeCore() throws -> WinUI.AutomationControlType {
      // As Windows Terminal's control: text, which Narrator reads with the text pattern.
      .text
    }

    override func getClassNameCore() throws -> String { "PolyvibeTerminal" }

    override func getNameCore() throws -> String {
      ask("name", "Terminal") { try $0.getName() }
    }

    override func getAutomationIdCore() throws -> String {
      ask("automation id", "PolyvibeTerminal") { try $0.getAutomationId() }
    }

    override func getBoundingRectangleCore() throws -> WindowsFoundation.Rect {
      ask("bounds", WindowsFoundation.Rect()) { try $0.getBoundingRectangle() }
    }

    override func getClickablePointCore() throws -> WindowsFoundation.Point {
      ask("clickable point", WindowsFoundation.Point()) { try $0.getClickablePoint() }
    }

    override func hasKeyboardFocusCore() throws -> Bool {
      ask("focus", false) { try $0.hasKeyboardFocus() }
    }

    override func isKeyboardFocusableCore() throws -> Bool { true }
    override func isEnabledCore() throws -> Bool { true }
    override func isContentElementCore() throws -> Bool { true }
    override func isControlElementCore() throws -> Bool { true }

    override func isOffscreenCore() throws -> Bool {
      ask("offscreen", false) { try $0.isOffscreen() }
    }

    override func setFocusCore() throws {
      ask("set focus", ()) { try $0.setFocus() }
    }

    /// The rows' text blocks are not the screen reader's: the text pattern reads the lines.
    override func getChildrenCore() throws -> WindowsFoundation.AnyIVector<WinUI.AutomationPeer?>! {
      nil
    }

    override func navigateCore(_ direction: WinUI.AutomationNavigationDirection) throws -> Any! {
      if direction == .firstChild || direction == .lastChild { return nil }
      return ask("navigation", nil as Any?) { try $0.navigate(direction) }
    }
  }

  /// Keeps the peer's text up to date and announces what a program writes (#744).
  @MainActor
  final class WindowsTerminalAccessibility {
    private let mirror: TerminalAccessibleMirror
    private(set) var peer: TerminalAutomationPeer?
    /// When a key was typed last: a single character told just after is its echo, which Narrator
    /// already speaks as the key.
    var lastKey: ContinuousClock.Instant?
    /// Keys typed since the text was last given: what they echo is not announced.
    var keysSinceUpdate = 0
    /// Whether the text read is the first, when the peer is made: what was there already is not
    /// news, and is not announced.
    private var isFirstReading = false
    /// Announcements made, and the last few, for the proof's measures.
    private(set) var announcements = 0
    private(set) var lastAnnouncements: [String] = []

    init(screen: TerminalScreen) {
      mirror = TerminalAccessibleMirror(screen: screen)
      mirror.schedule = { delay, work in NativeHooks.afterDelay(seconds: delay.seconds, work) }
      mirror.onUpdate = { [weak self] edits, _ in
        MainActor.assumeIsolated { self?.updated(edits) }
      }
    }

    /// The peer XAML asks for, made the first time a client of UI Automation looks: nothing is
    /// read for it before.
    func makePeer(standard: WinUI.AutomationPeer?) -> WinUI.AutomationPeer? {
      if let peer { return peer }
      let peer = TerminalAutomationPeer(standard: standard)
      uiaLog("uia: terminal's peer made")
      self.peer = peer
      isFirstReading = true
      mirror.refresh()
      isFirstReading = false
      uiaLog("uia: text read")
      return peer
    }

    func screenChanged() {
      guard peer != nil else { return }
      mirror.screenChanged()
    }

    /// Reads the text at once, for the proof.
    func refresh() {
      mirror.refresh()
    }

    /// The text last read, for the proof.
    var current: TerminalAccessibleText? { mirror.current }

    private func updated(_ edits: [TerminalTextEdit]) {
      guard let peer, let current = mirror.current else { return }
      let visible = current.visibleRange
      peer.update(
        units: Array(current.string.utf16), caret: current.insertionPoint,
        visible: visible.location..<(visible.location + visible.length))
      uiaLog("uia: text given to the pattern")
      guard !edits.isEmpty else {
        try? peer.raiseAutomationEvent(.textPatternOnTextSelectionChanged)
        return
      }
      try? peer.raiseAutomationEvent(.textPatternOnTextChanged)
      try? peer.raiseAutomationEvent(.textPatternOnTextSelectionChanged)
      uiaLog("uia: text events raised")
      // What was written, announced as Windows Terminal announces a program's output — not the
      // text already there when the peer is made, nor the echo of keys just typed, which
      // Narrator speaks as the keys.
      let typed = keysSinceUpdate
      keysSinceUpdate = 0
      guard !isFirstReading else { return }
      var written = edits.map(\.inserted).joined()
      written = written.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !written.isEmpty else { return }
      if written.count <= max(1, typed), let lastKey, (ContinuousClock.now - lastKey).seconds < 0.5 {
        return
      }
      if written.count > 2000 { written = String(written.suffix(2000)) }
      do {
        try peer.raiseNotificationEvent(
          .actionCompleted, .importantAll, written, "PolyvibeTerminalOutput")
      } catch {
        uiaLog("uia: announcement refused: \(error)")
        return
      }
      announcements += 1
      lastAnnouncements = Array((lastAnnouncements + [written]).suffix(4))
    }
  }

  extension WindowsTerminalView {
    /// For the proof (#744): the text pattern asked of the peer through XAML, then read through
    /// its COM interfaces as UI Automation reads it — the document, the caret's line —, in the
    /// process: a client of UI Automation outside it kills the window (swift-cross-ui#787). And
    /// whether XAML's own text pattern, a text block's, answers the IID used for WinUI's.
    func accessibilityProbe() -> [String: Any] {
      var result: [String: Any] = ["uiaPeerMadeByXAML": accessibility.peer != nil]
      if accessibility.peer == nil { _ = try? root.onCreateAutomationPeer() }
      guard let peer = accessibility.peer else {
        result["uiaError"] = "no peer"
        return result
      }
      uiaLog("probe: peer")
      result["uiaStandardPeer"] = peer.hasStandard
      result["uiaControlType"] = (try? peer.getAutomationControlType()).map { "\($0.rawValue)" }
      accessibility.refresh()
      uiaLog("probe: control type read, text pattern asked")
      let pattern = (try? peer.getPattern(.text)) as? WindowsFoundation.IInspectable
      result["uiaTextPattern"] = pattern != nil
      if let pattern {
        var document: UnsafeMutablePointer<UInt16>?
        var documentLength: UInt32 = 0
        var line: UnsafeMutablePointer<UInt16>?
        var lineLength: UInt32 = 0
        uiaLog("probe: pattern read through COM")
        let status = polyvibe_uia_probe(
          UnsafeMutableRawPointer(pattern.pUnk.borrow), &document, &documentLength, &line,
          &lineLength)
        result["uiaStatus"] = Int(status)
        func string(_ units: UnsafeMutablePointer<UInt16>?, _ count: UInt32) -> String {
          guard let units else { return "" }
          defer { free(units) }
          return String(decoding: UnsafeBufferPointer(start: units, count: Int(count)), as: UTF16.self)
        }
        let text = string(document, documentLength)
        result["uiaDocumentLength"] = text.utf16.count
        result["uiaDocumentLastLines"] = Array(
          text.split(separator: "\n").map(String.init).filter {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
          }.suffix(8))
        result["uiaCaretLine"] = string(line, lineLength)
        // The caret's line as the Mac's `TerminalAccessibleText` has it: from the newline before
        // the cursor to the one after — empty after a last newline.
        if let current = accessibility.current {
          let units = Array(current.string.utf16)
          let caret = min(max(0, current.insertionPoint), units.count)
          let newline = UInt16(UInt8(ascii: "\n"))
          let start = units[..<caret].lastIndex(of: newline).map { $0 + 1 } ?? 0
          let end = units[caret...].firstIndex(of: newline) ?? units.count
          result["uiaExpectedCaretLine"] = String(decoding: units[start..<end], as: UTF16.self)
        }
      }
      result["uiaAnnouncements"] = accessibility.announcements
      result["uiaLastAnnouncements"] = accessibility.lastAnnouncements
      uiaLog("probe: a text block's pattern asked")
      // XAML's own text pattern, a text block's, for its IID: out of the tree, then selectable,
      // then in the tree, the first that gives one.
      var tries: [String] = []
      var matches: Bool?
      for variant in ["out of the tree", "selectable", "in the tree"] where matches == nil {
        let block = WinUI.TextBlock()
        block.text = "IID"
        if variant != "out of the tree" { block.isTextSelectionEnabled = true }
        if variant == "in the tree" { canvas.children.append(block) }
        defer {
          if variant == "in the tree", let index = canvas.children.index(of: block) {
            canvas.children.removeAt(UInt32(index))
          }
        }
        do {
          guard let blockPeer = try block.onCreateAutomationPeer() else {
            tries.append("\(variant): no peer")
            continue
          }
          guard let blockPattern = try blockPeer.getPattern(.text) else {
            tries.append("\(variant): no text pattern")
            continue
          }
          // swift-winui gives the pattern as a projected class when it knows the runtime class.
          let object: WindowsFoundation.IInspectable? =
            (blockPattern as? WindowsFoundation.IInspectable)
            ?? (blockPattern as? WindowsFoundation.WinRTClass)?._inner
          guard let object else {
            tries.append("\(variant): a pattern as \(type(of: blockPattern)), not COM")
            continue
          }
          matches = polyvibe_uia_is_text_provider(UnsafeMutableRawPointer(object.pUnk.borrow)) != 0
          tries.append(
            "\(variant): \(type(of: blockPattern)) \(matches == true ? "matches" : "differs")")
        } catch {
          tries.append("\(variant): \(error)")
        }
      }
      result["uiaTextProviderIIDTries"] = tries
      result["uiaTextProviderIIDMatchesXAML"] = matches ?? "no text pattern on a text block"
      uiaLog("probe: done")
      return result
    }
  }
#endif
