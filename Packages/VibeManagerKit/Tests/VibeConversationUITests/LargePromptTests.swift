import AppKit
import SwiftUI
import Testing
import VibeApplication
import VibeDomain

@testable import VibeConversationUI
import VibePresentation

@MainActor
@Suite("Large conversation prompt insertions", .timeLimit(.minutes(1)))
struct LargePromptTests {
  private func model() -> ConversationModel {
    let model = ConversationModel(sessionID: SessionID())
    model.write = { _ in }
    model.processRunning = { true }
    model.apply(ConversationSnapshot(availability: .available))
    return model
  }

  @Test func savesBeforeSendingAndReportsFailures() async throws {
    let model = model()
    model.draft = "keep"
    let file = URL(fileURLWithPath: "/tmp/prompt.txt")
    var saved: [String] = []
    model.saveLargePrompt = { text in
      saved.append(text)
      return file
    }
    let large = String(repeating: "a", count: 16_000)
    #expect(!model.acceptsInsertion(large))
    #expect(!model.canSend)
    while model.pendingLargeInsertions > 0 {
      try Task.checkCancellation()
      await Task.yield()
    }
    #expect(saved == [large])
    #expect(model.attachments == [file])
    #expect(model.draft == "keep")
    #expect(model.canSend)
    #expect(model.acceptsInsertion("short"))
    struct Failure: Error {}
    var reported = false
    model.saveLargePrompt = { _ in throw Failure() }
    model.reportLargePromptError = { _ in reported = true }
    #expect(!model.acceptsInsertion(large))
    while model.pendingLargeInsertions > 0 {
      try Task.checkCancellation()
      await Task.yield()
    }
    #expect(reported)
    #expect(model.draft == "keep")
    #expect(model.attachments == [file])
  }

  @Test func swiftUIEditorInterceptsBeforePublishing() async throws {
    let model = model()
    model.draft = "keep"
    let file = URL(fileURLWithPath: "/tmp/prompt.txt")
    model.saveLargePrompt = { _ in file }
    let host = NSHostingView(rootView: Editor(model: model).frame(width: 400, height: 120))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    var field: NSTextView?
    while field == nil {
      try Task.checkCancellation()
      host.layoutSubtreeIfNeeded()
      field = findTextView(host)
      if !(field?.delegate is HiddenFieldGate.GateView.InsertionDelegate) { field = nil }
      await Task.yield()
    }
    let textView = try #require(field)
    textView.insertText(
      String(repeating: "a", count: 16_000), replacementRange: NSRange(location: 0, length: 4))
    #expect(textView.string == "keep")
    #expect(model.draft == "keep")
    while model.pendingLargeInsertions > 0 {
      try Task.checkCancellation()
      await Task.yield()
    }
    #expect(model.attachments == [file])
    textView.insertText("!", replacementRange: NSRange(location: 4, length: 0))
    while model.draft != "keep!" {
      try Task.checkCancellation()
      await Task.yield()
    }
    #expect(textView.string == "keep!")
    let chunk = String(repeating: "x", count: 600)
    textView.insertText(chunk, replacementRange: NSRange(location: 5, length: 0))
    while model.draft != "keep!" + chunk {
      try Task.checkCancellation()
      await Task.yield()
    }
    textView.insertText(chunk, replacementRange: NSRange(location: 605, length: 0))
    #expect(textView.string == "keep!" + chunk)
    #expect(model.draft == "keep!" + chunk)
    while model.pendingLargeInsertions > 0 {
      try Task.checkCancellation()
      await Task.yield()
    }
    #expect(model.attachments.count == 2)
  }

  private func findTextView(_ view: NSView) -> NSTextView? {
    if let textView = view as? NSTextView { return textView }
    return view.subviews.lazy.compactMap(findTextView).first
  }

  private struct Editor: View {
    @Bindable var model: ConversationModel
    var body: some View {
      ReplaceableTextEditor(text: $model.draft)
        .background(
          HiddenFieldGate(
            isShown: true, acceptsInsertion: { model.acceptsInsertion($0, replacing: $1) }))
    }
  }

  @Test func cumulativeSizeRespectsReplacementAndTyping() async throws {
    let model = model()
    model.draft = String(repeating: "a", count: 600)
    let pasted = String(repeating: "b", count: 600)
    var saved: [String] = []
    model.saveLargePrompt = { text in
      saved.append(text)
      return URL(fileURLWithPath: "/tmp/prompt.txt")
    }
    #expect(model.acceptsInsertion(pasted, replacing: NSRange(location: 0, length: 600)))
    #expect(model.acceptsInsertion("x"))
    #expect(
      !LargePromptPolicy.shouldAttach(
        "🙂", in: String(repeating: "a", count: 999), replacing: NSRange(location: 999, length: 0)))
    #expect(model.acceptsInsertion("", replacing: NSRange(location: 0, length: 600)))
    #expect(!model.acceptsInsertion(pasted))
    while model.pendingLargeInsertions > 0 {
      try Task.checkCancellation()
      await Task.yield()
    }
    #expect(saved == [pasted])
    #expect(model.draft == String(repeating: "a", count: 600))
  }

  @Test func delegatesPreserveNormalEdits() {
    let view = NSTextView()
    let original = Delegate()
    let proxy = HiddenFieldGate.GateView.InsertionDelegate()
    proxy.original = original
    proxy.acceptsInsertion = { text, _ in text.utf16.count < LargePromptPolicy.threshold }
    #expect(proxy.textView(view, shouldChangeTextIn: NSRange(), replacementString: "ok"))
    #expect(original.edits == 1)
    #expect(
      !proxy.textView(
        view, shouldChangeTextIn: NSRange(),
        replacementString: String(repeating: "x", count: 16_000)))
    #expect(original.edits == 1)
    original.accepts = false
    #expect(!proxy.textView(view, shouldChangeTextIn: NSRange(), replacementString: "no"))
  }

  private final class Delegate: NSObject, NSTextViewDelegate {
    var edits = 0
    var accepts = true
    func textView(
      _ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?
    ) -> Bool {
      edits += 1
      return accepts
    }
  }
}
