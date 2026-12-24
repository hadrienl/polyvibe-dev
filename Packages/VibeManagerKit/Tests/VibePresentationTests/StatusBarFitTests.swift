import Foundation
import Testing
import VibeDomain

@testable import VibePresentation

/// The steps of the bar under a session on Windows and Linux (#857).
@Suite("The status bar outside the Mac gives up words, never a line")
struct StatusBarFitTests {
  private static func bar(cost: String = "$4.82") -> InspectorStatusBar {
    InspectorStatusBar(
      sessionID: SessionID(),
      agent: .init(
        title: "Claude Code · Opus 5.5", shortTitle: "Opus 5.5", help: "", items: [],
        isEnabled: true),
      effort: .init(
        title: "Effort: High", shortTitle: "High", help: "", items: [], isEnabled: true),
      usage: .init(
        title: "◑ 55% · \(cost)", titleWithoutCost: "◑ 55%", gauge: "◑", help: "", spoken: ""),
      state: "Ended",
      process: .init(command: .restart, title: "Restart", isEnabled: true))
  }

  /// Draws the bar until it keeps its step, as the view does. Returns the steps it went through.
  private static func settle(
    _ fit: inout StatusBarFit, _ widths: [Double], in available: Double, shape: String = "bar"
  ) -> [StatusBarFit.Density] {
    var steps = [fit.density(of: shape)]
    for _ in 0..<10 {
      let drawn = steps[steps.count - 1]
      fit.note(width: widths[drawn.rawValue], of: shape, at: drawn, available: available)
      guard fit.density(of: shape) != drawn else { return steps }
      steps.append(fit.density(of: shape))
    }
    Issue.record("The bar never settles: \(steps)")
    return steps
  }

  private static let widths = [600.0, 500, 400, 300]

  @Test("Each step leaves out what the Mac's does, the button that closes stays whole")
  func titles() {
    let bar = Self.bar()
    #expect(
      bar.titles(at: .full)
        == .init(
          agent: "Claude Code · Opus 5.5", effort: "Effort: High", state: "Ended",
          usage: "◑ 55% · $4.82", process: "Restart"))
    #expect(bar.titles(at: .model).agent == "Opus 5.5")
    #expect(bar.titles(at: .model).effort == "Effort: High")
    #expect(
      bar.titles(at: .level)
        == .init(
          agent: "Opus 5.5", effort: "High", state: "Ended", usage: "◑ 55%", process: "Restart"))
    #expect(
      bar.titles(at: .gauge)
        == .init(agent: "Opus 5.5", effort: "High", state: nil, usage: "◑", process: "Restart"))
  }

  @Test("Figures that take the same room do not have the bar measured again")
  func shape() {
    #expect(Self.bar(cost: "$4.82").shape == Self.bar(cost: "$4.91").shape)
    #expect(Self.bar(cost: "$9.99").shape != Self.bar(cost: "$10.00").shape)
  }

  @Test("The bar takes the widest step that fits, and settles whatever its width")
  func settles() {
    for (available, expected) in [
      (700.0, StatusBarFit.Density.full), (600, .full), (599, .model), (450, .level), (350, .gauge),
      (100, .gauge),
    ] {
      var fit = StatusBarFit()
      #expect(Self.settle(&fit, Self.widths, in: available).last == expected, "\(available)")
    }
  }

  @Test("Made wide again, the bar goes straight back to the step that fits")
  func widens() {
    var fit = StatusBarFit()
    _ = Self.settle(&fit, Self.widths, in: 350)
    #expect(Self.settle(&fit, Self.widths, in: 550) == [.gauge, .model])
    #expect(Self.settle(&fit, Self.widths, in: 550) == [.model])
  }

  @Test("A larger text has every step measured again")
  func textSize() {
    var fit = StatusBarFit()
    _ = Self.settle(&fit, Self.widths, in: 550)
    #expect(Self.settle(&fit, Self.widths.map { $0 * 1.5 }, in: 550).last == .gauge)
    #expect(Self.settle(&fit, Self.widths, in: 550).last == .model)
  }

  @Test("A bar that can still give up words does not hold its window wide")
  func claims() {
    var fit = StatusBarFit()
    #expect(fit.claimed(600, offered: 0, of: "bar", at: .full) == 0)
    _ = Self.settle(&fit, Self.widths, in: 350)
    #expect(fit.claimed(600, offered: 0, of: "bar", at: .full) == 300)
    // Its words change: the window keeps its least width until they are measured.
    #expect(fit.claimed(600, offered: 0, of: "other", at: .full) == 300)
    #expect(fit.claimed(600, offered: 450, of: "bar", at: .full) == 450)
    #expect(fit.claimed(600, offered: 900, of: "bar", at: .full) == 600)
    // Nothing left to give up: the window has to keep this much.
    #expect(fit.claimed(300, offered: 0, of: "bar", at: .gauge) == 300)
  }
}
