import AppKit
import Foundation
import SwiftTerm
import Testing

@testable import VibeTerminalUI

@Suite("The Mac's editing keys in a terminal", .timeLimit(.minutes(1)))
@MainActor
struct TerminalEditingKeysTests {
  private let left: UInt16 = 123
  private let right: UInt16 = 124
  private let down: UInt16 = 125
  private let up: UInt16 = 126
  private let delete: UInt16 = 51
  private let forwardDelete: UInt16 = 117

  @Test("Option moves and deletes by word, with what a shell binds")
  func byWord() {
    #expect(TerminalEditingKeys.bytes(keyCode: left, modifiers: .option) == [0x1b, 0x62])
    #expect(TerminalEditingKeys.bytes(keyCode: right, modifiers: .option) == [0x1b, 0x66])
    #expect(TerminalEditingKeys.bytes(keyCode: delete, modifiers: .option) == [0x1b, 0x7f])
    #expect(TerminalEditingKeys.bytes(keyCode: forwardDelete, modifiers: .option) == [0x1b, 0x64])
  }

  @Test("Command moves and deletes by line")
  func byLine() {
    #expect(TerminalEditingKeys.bytes(keyCode: left, modifiers: .command) == [0x01])
    #expect(TerminalEditingKeys.bytes(keyCode: right, modifiers: .command) == [0x05])
    #expect(TerminalEditingKeys.bytes(keyCode: delete, modifiers: .command) == [0x15])
    #expect(TerminalEditingKeys.bytes(keyCode: forwardDelete, modifiers: .command) == [0x0b])
  }

  @Test("Option-Return is Meta-Return, the new line of an agent's prompt")
  func optionReturn() {
    #expect(TerminalEditingKeys.bytes(keyCode: 36, modifiers: .option) == [0x1b, 0x0d])
    #expect(TerminalEditingKeys.bytes(keyCode: 76, modifiers: .option) == [0x1b, 0x0d])
  }

  @Test("The other arrows with Option keep xterm's modified form")
  func modifiedArrows() {
    #expect(TerminalEditingKeys.bytes(keyCode: up, modifiers: .option) == Array("\u{1b}[1;3A".utf8))
    #expect(
      TerminalEditingKeys.bytes(keyCode: down, modifiers: .option) == Array("\u{1b}[1;3B".utf8))
    #expect(
      TerminalEditingKeys.bytes(keyCode: left, modifiers: [.option, .shift])
        == Array("\u{1b}[1;4D".utf8))
    #expect(
      TerminalEditingKeys.bytes(keyCode: right, modifiers: [.option, .control])
        == Array("\u{1b}[1;7C".utf8))
  }

  @Test("Home, End and the page keys keep Option too")
  func modifiedMovingKeys() {
    #expect(
      TerminalEditingKeys.bytes(keyCode: 115, modifiers: .option) == Array("\u{1b}[1;3H".utf8))
    #expect(
      TerminalEditingKeys.bytes(keyCode: 119, modifiers: .option) == Array("\u{1b}[1;3F".utf8))
    #expect(
      TerminalEditingKeys.bytes(keyCode: 116, modifiers: .option) == Array("\u{1b}[5;3~".utf8))
    #expect(
      TerminalEditingKeys.bytes(keyCode: 121, modifiers: .option) == Array("\u{1b}[6;3~".utf8))
    #expect(TerminalEditingKeys.bytes(keyCode: 116, modifiers: []) == nil)
  }

  @Test("Shift changes nothing to Option-Return and Option-Delete: never a bare Return")
  func shiftedEditingKeys() {
    #expect(TerminalEditingKeys.bytes(keyCode: 36, modifiers: [.option, .shift]) == [0x1b, 0x0d])
    #expect(
      TerminalEditingKeys.bytes(keyCode: delete, modifiers: [.option, .shift]) == [0x1b, 0x7f])
    #expect(
      TerminalEditingKeys.bytes(keyCode: forwardDelete, modifiers: [.option, .shift])
        == [0x1b, 0x64])
  }

  @Test("⌥⌘O, SwiftTerm's hidden switch back to Meta, is recognised whatever else is held")
  func optionAsMetaToggle() {
    #expect(TerminalEditingKeys.togglesOptionAsMeta(key(31, [.option, .command], "o")))
    #expect(!TerminalEditingKeys.togglesOptionAsMeta(key(31, [.command], "o")))
    #expect(!TerminalEditingKeys.togglesOptionAsMeta(key(35, [.option, .command], "p")))
  }

  @Test("The release of a key sent here is kept from SwiftTerm, once")
  func releaseIsKept() {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
    let typed = Typed()
    view.terminalDelegate = typed

    #expect(!view.releaseEditingKey(key(left, .option)))
    #expect(view.sendEditingKey(key(left, .option)))
    // Option is often let go first.
    #expect(view.releaseEditingKey(key(left, [])))
    #expect(!view.releaseEditingKey(key(left, [])))
  }

  @Test("An editing key clears the selection, as every key does")
  func clearsTheSelection() {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
    let typed = Typed()
    view.terminalDelegate = typed
    view.feed(text: "hello world")
    view.selectAll(nil)
    #expect(view.selectionActive)

    #expect(view.sendEditingKey(key(left, .option)))
    #expect(!view.selectionActive)
  }

  @Test("The flags an arrow always carries change nothing")
  func ignoresTheFlagsOfTheKeyItself() {
    #expect(
      TerminalEditingKeys.bytes(keyCode: left, modifiers: [.option, .numericPad, .function])
        == [0x1b, 0x62])
  }

  @Test("Every other key is SwiftTerm's")
  func leavesTheRest() {
    #expect(TerminalEditingKeys.bytes(keyCode: left, modifiers: []) == nil)
    #expect(TerminalEditingKeys.bytes(keyCode: left, modifiers: .shift) == nil)
    #expect(TerminalEditingKeys.bytes(keyCode: left, modifiers: .control) == nil)
    #expect(TerminalEditingKeys.bytes(keyCode: delete, modifiers: []) == nil)
    #expect(TerminalEditingKeys.bytes(keyCode: 36, modifiers: []) == nil)
    // ⌥⌘← and ⌥⌘→ are the application's menu.
    #expect(TerminalEditingKeys.bytes(keyCode: left, modifiers: [.option, .command]) == nil)
    // ⌥5 on a French layout: `{`, written by the layout.
    #expect(TerminalEditingKeys.bytes(keyCode: 23, modifiers: .option) == nil)
  }

  @Test("Option writes the layout's characters: it is not Meta")
  func optionComposes() {
    #expect(!AccessibleTerminalView().optionAsMetaKey)
  }

  @Test("Option and a key of a French layout write its character, in the program's own keys")
  func optionWritesTheCharacter() {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
    let typed = Typed()
    view.terminalDelegate = typed
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0,
      context: nil, characters: "{", charactersIgnoringModifiers: "(", isARepeat: false,
      keyCode: 23)!

    #expect(!view.sendEditingKey(event))
    view.keyDown(with: event)
    #expect(typed.bytes == Array("{".utf8))
  }

  @Test("The view sends an editing key to the program, and leaves the others")
  func viewSends() {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
    let typed = Typed()
    view.terminalDelegate = typed

    #expect(view.sendEditingKey(key(left, .option)))
    #expect(typed.bytes == [0x1b, 0x62])
    #expect(!view.sendEditingKey(key(left, [])))
    #expect(typed.bytes == [0x1b, 0x62])
  }

  @Test("A dead key waiting for its letter keeps every key")
  func composingKeepsTheKeys() {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
    let typed = Typed()
    view.terminalDelegate = typed
    view.setMarkedText(
      "~", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))

    #expect(!view.sendEditingKey(key(delete, .option)))
    #expect(typed.bytes.isEmpty)
  }

  private func key(
    _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags, _ characters: String = ""
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: keyCode)!
  }
}

/// What the view sent to its program.
private final class Typed: TerminalViewDelegate {
  var bytes: [UInt8] = []

  func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes += data }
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
