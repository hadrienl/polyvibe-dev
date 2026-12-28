import SwiftCrossUI
import Testing

@testable import Polyvibe

/// What a part that fills its room answers the stacks around it (#924).
@Suite("The size of what fills its room")
struct FillingTests {
  private let least = ViewSize(300, 200)

  @Test func roomsOnlyAskedAbout() {
    #expect(
      FillingSize.known(for: ProposedViewSize(0, 700), least: least) == ViewSize(300, 700))
    #expect(
      FillingSize.known(for: ProposedViewSize(900, 0), least: least) == ViewSize(900, 200))
    #expect(
      FillingSize.known(for: ProposedViewSize(.infinity, 700), least: least)
        == ViewSize(.infinity, 700))
    #expect(
      FillingSize.known(for: ProposedViewSize(0, .infinity), least: least)
        == ViewSize(300, .infinity))
  }

  /// Never narrower or lower than its content.
  @Test func leastSizeIsKept() {
    #expect(FillingSize.known(for: ProposedViewSize(100, 0), least: least) == least)
  }

  /// One that may be drawn is laid out.
  @Test func roomsDrawnAreNotAssumed() {
    #expect(FillingSize.known(for: ProposedViewSize(900, 700), least: least) == nil)
    #expect(FillingSize.known(for: ProposedViewSize(nil, 0), least: least) == nil)
    #expect(FillingSize.known(for: .unspecified, least: least) == nil)
  }
}
