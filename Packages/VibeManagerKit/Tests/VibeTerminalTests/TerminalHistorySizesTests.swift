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
    // The first is that of all that came before.
    #expect(history.snapshot.sizes.first?.size.columns == 1)
    #expect(history.snapshot.sizes.last?.size.columns == 2 * TerminalHistorySizes.maximumCount)
  }

  @Test("Past that many, the size the least was written for goes first")
  func briefest() {
    var history = TerminalHistory(limits: .default)
    for columns in 1...(TerminalHistorySizes.maximumCount + 1) {
      history.note(TerminalSize(columns: columns, rows: 24))
      history.append([UInt8](repeating: 0x61, count: columns == 20 ? 1 : 3))
    }
    let columns = history.snapshot.sizes.map(\.size.columns)
    #expect(columns == (1...(TerminalHistorySizes.maximumCount + 1)).filter { $0 != 20 })
  }

  @Test("A history cut short still says the size its first bytes were written for")
  func cut() {
    let snapshot = TerminalHistorySnapshot(
      bytes: Array((String(repeating: "a", count: 50) + String(repeating: "b", count: 50)).utf8),
      droppedByteCount: 0,
      sizes: [
        TerminalHistorySize(offset: 0, size: Self.wide),
        TerminalHistorySize(offset: 50, size: Self.narrow),
      ])
    let bytes = TerminalHistorySizes.marked(snapshot)
    #expect(TerminalHistorySizes.trimmed(marked: bytes, to: bytes.count) == bytes)
    for limit in 20..<bytes.count {
      let kept = TerminalHistorySizes.trimmed(marked: bytes, to: limit)
      #expect(kept.count <= limit)
      let parts = TerminalHistorySizes.parts(ofMarked: kept[...])
      #expect(!parts.contains { $0.size == nil || $0.bytes.contains(0x1B) })
      #expect(parts.last?.size == Self.narrow)
      #expect(parts.allSatisfy { $0.size == Self.narrow || $0.bytes.allSatisfy { $0 == 0x61 } })
    }
    let unmarked = [UInt8](repeating: 0x61, count: 50)
    #expect(TerminalHistorySizes.trimmed(marked: unmarked, to: 30).count == 30)
  }

  @Test("The parts of a history stop where they are told to")
  func through() {
    let snapshot = TerminalHistorySnapshot(
      bytes: Array("abcd".utf8), droppedByteCount: 0,
      sizes: [
        TerminalHistorySize(offset: 0, size: Self.wide),
        TerminalHistorySize(offset: 2, size: Self.narrow),
      ])
    let parts = { TerminalHistorySizes.parts(of: snapshot, after: $0, through: $1) }
    #expect(Self.text(parts(0, 3)) == ["97:ab", "70:c"])
    #expect(Self.text(parts(0, 2)) == ["97:ab"])
    #expect(Self.text(parts(3, 1)) == ["70:"])
    #expect(Self.text(parts(3, 9)) == ["70:d"])
  }

  @Test("A size nothing follows is kept, for what comes next")
  func trailing() {
    let parts = TerminalHistorySizes.parts(ofMarked: Array("a\u{1B}]7853;80;24\u{07}".utf8)[...])
    #expect(Self.text(parts) == ["0:a", "80:"])
    #expect(TerminalHistorySizes.parts(ofMarked: []).isEmpty)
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
      "\u{1B}]7853;0;24\u{07}", "\u{1B}]7853;1001;24\u{07}", "\u{1B}]7853;80;501\u{07}",
      "\u{1B}]7853;80\u{07}",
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
