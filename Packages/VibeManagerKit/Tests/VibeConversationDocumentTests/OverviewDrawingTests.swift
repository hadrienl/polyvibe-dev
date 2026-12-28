import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeConversationDocument

/// The small drawing of the conversation on Windows and Linux (#903), in rectangles and in pixels.
@MainActor
@Suite("The overview's drawing")
struct OverviewDrawingTests {
  private static let theme = ConversationTheme.desktop(isDark: false)

  private static func drawing(_ model: ConversationModel, height: Double = 600)
    -> OverviewDrawing
  {
    let layout = ConversationOverviewLayout(
      blocks: model.blocks, measured: [:],
      metrics: .init(
        columnWidth: 720, textSize: 14, lineHeight: 1.4, blockSpacing: 16, paragraphSpacing: 8),
      shapes: model.overview.shapes)
    return OverviewDrawing(
      layout: layout, scale: layout.scale(forHeight: height, logarithmic: false),
      moments: model.shownMoments, theme: theme, width: 120, height: height)
  }

  @Test("Questions stand on the right in the bubble's colour, and everything stays inside")
  func blocks() {
    let drawing = Self.drawing(ConversationSample.model(count: 200))
    let bubbles = drawing.rects.filter { $0.color == Self.theme.bubble }

    #expect(!bubbles.isEmpty)
    for rect in bubbles { #expect(abs(rect.x + rect.width - 114) < 0.01) }
    for rect in drawing.rects {
      #expect(rect.x >= OverviewGeometry.tagMargin - 2 && rect.x + rect.width <= 120.01)
    }
    #expect(!drawing.icons.isEmpty)
  }

  @Test("Thousands of messages are no more rectangles than the height has room for")
  func bounded() {
    let drawing = Self.drawing(ConversationSample.model(count: 20_000))
    #expect(drawing.rects.count < 600 * 2 * 5 + drawing.icons.count)
  }

  @Test("2,000 messages are laid out, drawn and painted in a tenth of a second at most")
  func fast() {
    let model = ConversationSample.model(count: 2_000)
    _ = Self.drawing(model)
    let elapsed = ContinuousClock().measure {
      _ = Self.drawing(model).pixels(scale: 2)
    }
    print("The overview of 2,000 messages drawn in \(elapsed)")
    #expect(elapsed < .milliseconds(isDebug ? 1_000 : 100))
  }

  private var isDebug: Bool {
    #if DEBUG
      true
    #else
      false
    #endif
  }

  @Test("A bookmark is a line of the accent across the drawing, and an icon in the margin")
  func bookmark() throws {
    let model = ConversationSample.model(count: 200)
    model.toggleBookmark(model.blocks[80])
    let drawing = Self.drawing(model)

    let line = try #require(drawing.rects.last)
    #expect(line.color == Self.theme.accent.faded(0.6))
    #expect(line.height == 1.5 && line.width > 90)
  }

  @Test("Pixels are premultiplied, blue lowest, and an edge between two is shared")
  func pixels() throws {
    let model = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] })
    let empty = Self.drawing(model, height: 10)
    #expect(empty.pixelSize(scale: 1.5) == (180, 15))
    #expect(empty.pixels(scale: 1.5).allSatisfy { $0 == 0 })

    var drawing = empty
    drawing.paint(
      .init(x: 1, y: 1, width: 1.5, height: 1, color: ThemeColor(red: 1, green: 0, blue: 0)))
    let pixels = drawing.pixels(scale: 1)
    #expect(pixels[120 + 1] == 0xFFFF_0000)
    #expect(pixels[120 + 2] == 0x8080_0000)
    #expect(pixels[120 + 3] == 0)
    #expect(pixels[1] == 0)

    // Half of white over red: neither is lost.
    drawing.paint(
      .init(
        x: 1, y: 1, width: 1, height: 1,
        color: ThemeColor(red: 1, green: 1, blue: 1, opacity: 0.5)))
    #expect(
      drawing.pixels(scale: 1)[120 + 1] == 0xFFFF_7F7F
        || drawing.pixels(scale: 1)[120 + 1] == 0xFFFF_8080)
  }
}
