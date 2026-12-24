import Foundation
import Testing
import VibeApplication

@testable import VibeTerminal

@Suite("The sizes a terminal's history was written for (#853)")
struct TerminalHistorySizesTests {
  private static let wide = TerminalSize(columns: 97, rows: 24)
  private static let narrow = TerminalSize(columns: 70, rows: 24)

  private static func text(_ parts: [TerminalHistorySizes.Part]) -> [String] {
    parts.map { "\($0.size?.columns ?? 0):" + String(decoding: $0.bytes, as: UTF8.self) }
  }

  @Test("Each part keeps the size it was written for, and a size passed through leaves nothing")
  func noted() {
    var history = TerminalHistory(limits: .default)
    history.note(Self.wide)
    history.append(Array("a".utf8))
    history.note(Self.narrow)
    history.note(TerminalSize(columns: 80, rows: 24))
    history.append(Array("b".utf8))
    history.note(Self.wide)
    history.note(TerminalSize(columns: 80, rows: 24))
    history.append(Array("c".utf8))
    history.note(.init(columns: 0, rows: 24))
    let snapshot = history.snapshot
    #expect(snapshot.sizes.count == 2)
    #expect(Self.text(TerminalHistorySizes.parts(of: snapshot, after: 0)) == ["97:a", "80:bc"])
    #expect(Self.text(TerminalHistorySizes.parts(of: snapshot, after: 2)) == ["80:c"])
    #expect(Self.text(TerminalHistorySizes.parts(of: snapshot, after: 3)) == ["80:"])
  }

  @Test("Trimmed, a history still says the size its first bytes were written for")
  func trimmed() {
    var history = TerminalHistory(
      limits: TerminalScrollbackLimits(maximumLineCount: 10, maximumByteCount: 4))
    history.note(Self.wide)
    history.append(Array("aaa".utf8))
    history.note(Self.narrow)
    history.append(Array("bbb".utf8))
    history.append(Array("c".utf8))
    let snapshot = history.snapshot
    #expect(snapshot.sizes == [TerminalHistorySize(offset: 3, size: Self.narrow)])
    #expect(Self.text(TerminalHistorySizes.parts(of: snapshot, after: 0)) == ["70:bbbc"])
  }

  @Test("Only so many sizes are kept")
  func bounded() {
    var history = TerminalHistory(limits: .default)
    for columns in 1...(2 * TerminalHistorySizes.maximumCount) {
      history.note(TerminalSize(columns: columns, rows: 24))
      history.append([0x61])
    }
    #expect(history.snapshot.sizes.count == TerminalHistorySizes.maximumCount)
    #expect(TerminalHistorySizes.parts(of: history.snapshot, after: 0).first?.size == nil)
  }

  @Test("Written in a file with its sizes, a history is read back part by part")
  func marked() {
    let snapshot = TerminalHistorySnapshot(
      bytes: Array("before\u{1B}[mafter".utf8), droppedByteCount: 0,
      sizes: [
        TerminalHistorySize(offset: 0, size: Self.wide),
        TerminalHistorySize(offset: 6, size: Self.narrow),
      ])
    let bytes = TerminalHistorySizes.marked(snapshot)
    #expect(
      Self.text(TerminalHistorySizes.parts(ofMarked: bytes[...])) == [
        "97:before", "70:\u{1B}[mafter",
      ])
    // One a version before this one wrote, and one whose size nobody knows.
    #expect(
      Self.text(TerminalHistorySizes.parts(ofMarked: snapshot.bytes[...]))
        == ["0:before\u{1B}[mafter"])
    #expect(
      TerminalHistorySizes.marked(TerminalHistorySnapshot(bytes: [0x61], droppedByteCount: 0))
        == [0x61])
  }

  @Test(
    "What is not a size is left as it is",
    arguments: [
      "\u{1B}]7853;0;24\u{07}", "\u{1B}]7853;9999;24\u{07}", "\u{1B}]7853;80\u{07}",
      "\u{1B}]7853;80;24", "\u{1B}]7853;a;b\u{07}", "\u{1B}]7", "\u{1B}",
    ])
  func malformed(_ text: String) {
    #expect(
      Self.text(TerminalHistorySizes.parts(ofMarked: Array("a\(text)".utf8)[...])) == ["0:a\(text)"]
    )
  }

  @Test("A program that prints sizes has only so many followed")
  func flood() {
    let mark = "\u{1B}]7853;80;24\u{07}x"
    let bytes = Array(
      String(repeating: mark, count: 3 * TerminalHistorySizes.maximumCount).utf8)
    let parts = TerminalHistorySizes.parts(ofMarked: bytes[...])
    #expect(parts.count { $0.size != nil } == TerminalHistorySizes.maximumCount)
    #expect(parts.reduce(0) { $0 + $1.bytes.count } == 3 * TerminalHistorySizes.maximumCount)
  }

  @Test("The sizes of a host's history are taken with it, under the last this side gave")
  func adopted() {
    var history = TerminalHistory(limits: .default)
    history.note(Self.narrow)
    history.append(Array("abc".utf8))
    history.adopt([TerminalHistorySize(offset: 0, size: Self.wide)])
    #expect(
      history.snapshot.sizes == [
        TerminalHistorySize(offset: 0, size: Self.wide),
        TerminalHistorySize(offset: 3, size: Self.narrow),
      ])
  }
}
