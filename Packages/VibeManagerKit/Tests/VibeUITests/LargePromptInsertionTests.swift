import AppKit
import SwiftUI
import Testing

@testable import VibePresentation
@testable import VibeUI

@MainActor
@Suite("Large initial prompt insertions", .timeLimit(.minutes(1)))
struct LargePromptInsertionTests {
  @Test func thresholdAndFailure() {
    var attached: [String] = []
    var failed = false
    #expect(
      LargePromptInsertion.accept(
        String(repeating: "a", count: 999), attach: { attached.append($0) },
        report: { _ in failed = true }))
    let large = String(repeating: "a", count: 1_000)
    #expect(
      !LargePromptInsertion.accept(
        large, attach: { attached.append($0) }, report: { _ in failed = true }))
    #expect(attached == [large])
    struct Failure: Error {}
    #expect(
      !LargePromptInsertion.accept(
        large, attach: { _ in throw Failure() }, report: { _ in failed = true }))
    #expect(failed)
  }

  @Test func cumulativeSizeRespectsSelection() {
    let existing = String(repeating: "a", count: 600)
    let insertion = String(repeating: "b", count: 600)
    var attached: [String] = []
    #expect(
      LargePromptInsertion.accept(
        insertion, existing: existing, replacing: NSRange(location: 0, length: 600),
        attach: { attached.append($0) }, report: { _ in Issue.record("Unexpected failure") }))
    #expect(
      !LargePromptInsertion.accept(
        insertion, existing: existing, replacing: NSRange(location: 600, length: 0),
        attach: { attached.append($0) }, report: { _ in Issue.record("Unexpected failure") }))
    #expect(attached == [insertion])
  }

  @Test func savedTextIsExactAndUnique() throws {
    let text = String(repeating: "é👨‍👩‍👧‍👦\r\n", count: 2_000)
    let first = try LargePromptInsertion.save(text)
    let second = try LargePromptInsertion.save(text)
    defer {
      try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
    }
    #expect(first != second)
    #expect(try Data(contentsOf: first) == Data(text.utf8))
    #expect(ReceivedDropFolder.folder(of: first) == first.deletingLastPathComponent())
    let attributes = try FileManager.default.attributesOfItem(atPath: first.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
  }

  @Test func saveFailureAndDraftCleanup() throws {
    let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: blocker)
    defer { try? FileManager.default.removeItem(at: blocker) }
    #expect(throws: (any Error).self) {
      try LargePromptInsertion.save("task", temporaryDirectory: blocker)
    }
    let file = try LargePromptInsertion.save("task")
    var owner: ReceivedDropFolder? = ReceivedDropFolder(file.deletingLastPathComponent())
    #expect(owner?.url == file.deletingLastPathComponent())
    owner = nil
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func largeInsertionNeverReachesTextStorageOrBinding() throws {
    let draft = Draft()
    var attached: [String] = []
    let host = NSHostingView(
      rootView: Editor(draft: draft, attach: { attached.append($0) }).frame(width: 400))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    let textView = try #require(findTextView(host))
    let large = String(repeating: "a", count: 16_000)
    // Exercise the actual AppKit edit path, including replacing a selection.
    textView.insertText(large, replacementRange: NSRange(location: 0, length: 4))
    #expect(textView.string == "keep")
    #expect(draft.text == "keep")
    #expect(attached == [large])
    textView.insertText(large, replacementRange: NSRange(location: 4, length: 0))
    #expect(attached == [large, large])
    #expect(textView.string == "keep")
    textView.insertText("!", replacementRange: NSRange(location: 4, length: 0))
    #expect(textView.string == "keep!")
    #expect(draft.text == "keep!")
  }

  private func findTextView(_ view: NSView) -> NSTextView? {
    if let textView = view as? NSTextView { return textView }
    return view.subviews.lazy.compactMap(findTextView).first
  }

  @Observable final class Draft {
    var text = "keep"
  }

  private struct Editor: View {
    @Bindable var draft: Draft
    let attach: (String) throws -> Void

    var body: some View {
      PromptTextEditor(text: $draft.text, accessibilityLabel: "Prompt")
        .attachingLargeInsertions(attach)
    }
  }
}
