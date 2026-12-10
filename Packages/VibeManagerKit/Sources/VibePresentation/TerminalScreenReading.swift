import Foundation
import VibeApplication

/// How a terminal's history is read back as text (#492): the platform's terminal emulator replays
/// it, off the main actor.
public struct TerminalScreenReading: Sendable {
  /// What a terminal of the size shows once it has drawn the history, indented as drawn; a frame
  /// begun is waited on while the last argument holds.
  let screen: @Sendable ([UInt8], TerminalSize, Bool) -> String
  /// The same, and without its dim text (#464).
  let screens: @Sendable ([UInt8], TerminalSize, Bool) -> TerminalScreens
  /// The last lines that say something, out of what a program wrote, at most the number given:
  /// escape sequences removed, a line rewritten by carriage returns reduced to what it ended as.
  let lastLines: @Sendable ([UInt8], Int) -> [String]
  /// A follower, for a screen read again and again (#411).
  let follower: @Sendable () -> any TerminalScreenFollowing

  package init(
    screen: @escaping @Sendable ([UInt8], TerminalSize, Bool) -> String,
    screens: @escaping @Sendable ([UInt8], TerminalSize, Bool) -> TerminalScreens,
    lastLines: @escaping @Sendable ([UInt8], Int) -> [String],
    follower: @escaping @Sendable () -> any TerminalScreenFollowing
  ) {
    self.screen = screen
    self.screens = screens
    self.lastLines = lastLines
    self.follower = follower
  }
}

/// Reads a terminal's screen again and again without replaying its whole history each time
/// (#411): the platform's terminal emulator, kept between reads.
public protocol TerminalScreenFollowing: Actor {
  func screen(
    of history: TerminalHistorySnapshot, size: TerminalSize, waitingOnFrame: Bool
  ) -> String
}
