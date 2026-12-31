import Testing

@testable import VibeConversationDocument

@Suite("The columns of a table on Linux (#913)")
struct ConversationTableColumnsTests {
  private func widths(_ natural: [Int], in available: Int) -> [Int] {
    ConversationTableColumns.widths(natural: natural, available: available, spacing: 20)
  }

  @Test("A table that fits keeps the width of its words")
  func fits() {
    #expect(widths([100, 200], in: 320) == [100, 200])
    #expect(widths([], in: 320) == [])
  }

  @Test("The narrow columns keep theirs, the others share what is left")
  func shares() {
    #expect(widths([60, 900, 800], in: 700) == [60, 300, 300])
    #expect(widths([60, 250, 800], in: 700) == [60, 250, 350])
  }

  @Test("Never wider than the page: too many columns are left to wrap as text")
  func minimum() {
    let many = Array(repeating: 200, count: 12)
    #expect(widths(many, in: 300) == many)
    #expect(widths(many, in: 12 * 48 + 11 * 20) == Array(repeating: 48, count: 12))
  }
}
