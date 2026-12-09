import Foundation
import SwiftTerm
import Testing

@testable import VibeTerminalScreen

/// How fast the emulator reads a flood of output, as `cat` of a large file makes, and how long a
/// frame takes to read out (#503). The views feed output in slices and draw at most once a frame;
/// these numbers say how much of the main thread that leaves.
///
/// `VIBE_TERMINAL_SCREEN_BYTES` sets the flood: 8 MiB by default, 100 MiB in CI's measure step.
@MainActor
@Suite("A flood of output through the emulator (#503)", .timeLimit(.minutes(10)))
struct TerminalThroughputTests {
  private var floodBytes: Int {
    ProcessInfo.processInfo.environment["VIBE_TERMINAL_SCREEN_BYTES"].flatMap(Int.init)
      ?? 8 * 1_024 * 1_024
  }

  @Test("A flood is read in 64 KiB slices, a frame read between them, the history kept bounded")
  func flood() {
    // The Mac's view keeps this much history (TerminalScrollbackLimits.default).
    let terminal = TerminalScreen(columns: 120, rows: 40, scrollback: 50_000)
    var line = Array(
      "\u{1B}[32m2026-12-09\u{1B}[0m lorem ipsum dolor sit amet, 中文 😀 0123456789\r\n".utf8)
    var chunk: [UInt8] = []
    while chunk.count < 64 * 1_024 { chunk += line }
    line.removeAll()
    let clock = ContinuousClock()
    var fed = 0
    var slowestSlice = Duration.zero
    var slowestFrame = Duration.zero
    var frames = 0
    let total = clock.measure {
      while fed < floodBytes {
        let slice = clock.measure { terminal.feed(chunk[...]) }
        slowestSlice = max(slowestSlice, slice)
        fed += chunk.count
        // A frame every 16 slices: the views draw once a frame, not once a read.
        if fed % (16 * chunk.count) < chunk.count {
          let frame = clock.measure { _ = terminal.frame() }
          slowestFrame = max(slowestFrame, frame)
          frames += 1
        }
      }
    }
    let seconds = Double(total.components.seconds) + Double(total.components.attoseconds) / 1e18
    let rate = Double(fed) / 1_048_576 / seconds
    print(
      """
      terminal-flood: \(fed >> 20) MiB in \(String(format: "%.2f", seconds)) s, \
      \(String(format: "%.1f", rate)) MiB/s; slowest 64 KiB slice \(slowestSlice), \
      slowest frame \(slowestFrame) over \(frames) frames
      """)
    #expect(fed >= floodBytes)
    #expect(terminal.scrollPosition.total <= 50_000 + 40)
    let shown = terminal.frame().lines.joined(separator: "\n")
    #expect(shown.contains("lorem ipsum"))
  }
}
