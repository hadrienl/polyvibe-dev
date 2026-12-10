import Foundation

/// A terminal's screen as text, as it shows and without its dim text (#464).
public struct TerminalScreens: Sendable, Equatable {
  public let shown: String
  public let undimmed: String

  public init(shown: String, undimmed: String) {
    self.shown = shown
    self.undimmed = undimmed
  }
}
