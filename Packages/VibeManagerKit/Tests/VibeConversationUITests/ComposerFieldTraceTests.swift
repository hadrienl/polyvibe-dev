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

  @Test("A missed edit is reported once, then its recovery, never with the text")
  func reportsOnceAndRecovers() async throws {
    let trace = ComposerFieldTrace(delay: .milliseconds(5))
    let textView = NSTextView()
    var draft = ""
    var reports: [String] = []
    trace.draft = { draft }
    trace.report = { reports.append($0) }
    trace.follow(textView)
    textView.insertText("secret", replacementRange: NSRange(location: 0, length: 0))
    while reports.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(trace.gap == .draftMissed)
    draft = "secret"
    trace.rendered = "secret"
    while reports.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(reports[0].hasPrefix("draftMissed shown=6 draft=0"))
    #expect(reports[1].hasPrefix("recovered"))
    #expect(!reports.joined().contains("secret"))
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
    gate.trace.report = { reports.append($0) }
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
