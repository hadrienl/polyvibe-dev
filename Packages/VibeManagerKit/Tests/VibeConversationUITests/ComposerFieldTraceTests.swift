import AppKit
import SwiftUI
import Testing

@testable import VibeConversationUI

@Suite("The composer's field and its draft parting ways (#965)")
@MainActor
struct ComposerFieldTraceTests {
  @Test func tellsTheTwoGapsApart() {
    #expect(ComposerFieldTrace.gap(shown: "a", draft: "", rendered: "") == .draftMissed)
    #expect(ComposerFieldTrace.gap(shown: "a", draft: "a", rendered: "") == .viewStale)
    #expect(ComposerFieldTrace.gap(shown: "a", draft: "a", rendered: "a") == nil)
  }

  /// A trace whose field is ahead of its draft, and what it reports.
  @MainActor private final class Probe {
    let trace = ComposerFieldTrace(delay: .milliseconds(5))
    let textView = NSTextView()
    var draft = ""
    var gaps: [ComposerFieldGap] = []
    var logs: [String] = []

    init() {
      trace.draft = { [unowned self] in draft }
      trace.report = { [unowned self] in gaps.append($0) }
      trace.log = { [unowned self] in logs.append($0) }
      trace.follow(textView)
    }

    func type(_ text: String) {
      textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
    }

    func wait(for condition: () -> Bool) async throws {
      while !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }
  }

  @Test("A missed edit is reported once, with its recovery, never with the text")
  func reportsOnceAndRecovers() async throws {
    let probe = Probe()
    probe.type("secret")
    try await probe.wait { !probe.logs.isEmpty }
    #expect(probe.gaps.isEmpty)
    probe.draft = "secret"
    probe.trace.rendered = "secret"
    try await probe.wait { !probe.gaps.isEmpty }
    #expect(probe.gaps.count == 1)
    #expect(probe.gaps[0].kind == "draftMissed")
    #expect(probe.gaps[0].details.contains("shown=6 draft=0"))
    #expect(probe.gaps[0].details.contains("recovered after"))
    #expect(!(probe.gaps[0].details + probe.logs.joined()).contains("secret"))
    #expect(probe.trace.gap == nil)
  }

  @Test("One that lasts is reported without its end, and once")
  func lastingGap() async throws {
    let probe = Probe()
    probe.type("secret")
    try await probe.wait { !probe.gaps.isEmpty }
    #expect(probe.gaps[0].details.contains("still there after"))
    probe.draft = "secret"
    probe.trace.rendered = "secret"
    try await probe.wait { probe.trace.gap == nil }
    #expect(probe.gaps.count == 1)
  }

  @Test("A field put away in the middle of it is reported, a view one look late is not")
  func goneAndLate() async throws {
    let probe = Probe()
    probe.type("secret")
    try await probe.wait { !probe.logs.isEmpty }
    probe.trace.stop()
    #expect(probe.gaps.count == 1)
    #expect(probe.gaps[0].details.contains("the field is gone"))

    let late = Probe()
    late.draft = "a"
    late.type("a")
    try await late.wait { late.trace.gap == .viewStale }
    late.trace.rendered = "a"
    try await late.wait { late.trace.gap == nil }
    #expect(late.gaps.isEmpty)
    #expect(late.logs.isEmpty)
  }

  @Test("In SwiftUI's own field, nothing is reported while it works, and a lost delegate is")
  func followsSwiftUIsField() async throws {
    let box = Box()
    let host = NSHostingView(rootView: Field(box: box).frame(width: 300, height: 100))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
      (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
    var proxy: HiddenFieldGate.GateView.InsertionDelegate?
    while proxy == nil {
      host.layoutSubtreeIfNeeded()
      proxy =
        find(NSTextView.self, in: host)?.delegate as? HiddenFieldGate.GateView.InsertionDelegate
      try await Task.sleep(for: .milliseconds(5))
    }
    let textView = try #require(find(NSTextView.self, in: host))
    let gate = try #require(find(HiddenFieldGate.GateView.self, in: host))
    var reports: [String] = []
    gate.trace.log = { reports.append($0) }
    textView.insertText("ab", replacementRange: NSRange(location: 0, length: 0))
    while box.text != "ab" || gate.trace.rendered != "ab" {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: gate.trace.delay * 2)
    #expect(reports.isEmpty)
    // Without any delegate, the text is still inserted; with a proxy that lost SwiftUI's, AppKit
    // raises before inserting it.
    textView.delegate = nil
    textView.insertText("c", replacementRange: NSRange(location: 2, length: 0))
    while reports.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(reports[0].hasPrefix("draftMissed shown=3 draft=2"))
    #expect(textView.string == "abc")
  }

  @Test("A field its gate does not know is still heard, where the gate is; another is not")
  func unknownField() async throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let place = NSRect(x: 10, y: 10, width: 200, height: 40)
    func field(_ frame: NSRect) -> (NSScrollView, NSTextView) {
      let scroll = NSScrollView(frame: frame)
      let text = NSTextView(frame: NSRect(origin: .zero, size: frame.size))
      scroll.documentView = text
      return (scroll, text)
    }
    let (mine, text) = field(place)
    let (other, otherText) = field(place.offsetBy(dx: 0, dy: 100))
    // Below its gate: the gate looks for its field above it only.
    let gate = HiddenFieldGate.GateView(frame: place)
    for view in [mine, other, gate] { window.contentView?.addSubview(view) }
    var draft = ""
    gate.trace.draft = { draft }
    gate.trace.isMine = { gate.isInPlace($0) }
    otherText.insertText("b", replacementRange: NSRange(location: 0, length: 0))
    #expect(gate.trace.textView == nil)
    text.insertText("a", replacementRange: NSRange(location: 0, length: 0))
    #expect(gate.trace.textView === text)
    while gate.trace.gap == nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(gate.trace.gap == .draftMissed)
    draft = "a"
    gate.trace.rendered = "a"
    gate.trace.isMine = nil
  }

  @Observable final class Box { var text = "" }
  private struct Field: View {
    @Bindable var box: Box
    var body: some View {
      ReplaceableTextEditor(text: $box.text)
        .background(
          HiddenFieldGate(
            isShown: true, acceptsInsertion: { _, _ in true }, rendered: box.text,
            draft: { box.text }))
    }
  }
}
