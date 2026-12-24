import AppKit
import SwiftTerm
import Testing

@testable import VibeTerminalUI

@Suite("A paste in the Mac's terminal", .timeLimit(.minutes(1)))
@MainActor
struct TerminalPasteTests {
  private final class Recorder: TerminalViewDelegate {
    var sent: [UInt8] = []
    var text: String { String(decoding: sent, as: UTF8.self) }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += data }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private static let pasted = "a\tb\r\nc\nd\u{1B}[31me\u{9B}0mf\u{7F}é"
  private static let cleaned = "a\tb\r\nc\nd[31me0mfé"

  private static func view(_ recorder: Recorder, pasting text: String?) -> AccessibleTerminalView {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    view.terminalDelegate = recorder
    // Never the user's own.
    view.pasteboard = NSPasteboard.withUniqueName()
    view.pasteboard.clearContents()
    if let text { view.pasteboard.setString(text, forType: .string) }
    return view
  }

  /// With the usual keys, then those of kitty's protocol, which SwiftTerm encodes apart.
  @Test(
    "Pasted text is cleaned, and bracketed once the program asks", arguments: ["", "\u{1B}[>1u"])
  func cleaned(mode: String) {
    let recorder = Recorder()
    let view = Self.view(recorder, pasting: Self.pasted)
    defer { view.pasteboard.releaseGlobally() }
    view.feed(text: mode)
    recorder.sent = []
    view.paste(self)
    #expect(recorder.text == Self.cleaned)

    view.feed(text: "\u{1B}[?2004h")
    recorder.sent = []
    view.paste(self)
    #expect(recorder.text == "\u{1B}[200~\(Self.cleaned)\u{1B}[201~")
  }

  @Test("A paste without text, an image's, is told to a program that asked for pastes")
  func empty() {
    let recorder = Recorder()
    let view = Self.view(recorder, pasting: nil)
    defer { view.pasteboard.releaseGlobally() }
    view.paste(self)
    #expect(recorder.text.isEmpty)
    view.feed(text: "\u{1B}[?2004h")
    view.paste(self)
    #expect(recorder.text == "\u{1B}[200~\u{1B}[201~")
  }
}
