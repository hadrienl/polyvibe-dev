import Foundation

extension InspectorStatusBar {
  /// How tightly the bar is drawn outside the Mac (#857): its buttons give up words together, step
  /// by step, as the Mac's `StatusBarDensity`, and never fold onto a second line.
  public enum Density: Int, CaseIterable, Sendable {
    /// “Claude Code · Opus 5.5”, “Effort: High”, the context and the cost.
    case full
    /// The agent's model alone.
    case model
    /// The effort's level alone, and the context without the cost.
    case level
    /// The usage's gauge alone, and no word of the process: its button and the agent's menu say it.
    case gauge
  }

  /// What the bar shows at a step.
  public struct Titles: Equatable, Sendable {
    public var agent: String
    public var effort: String?
    public var state: String?
    public var usage: String?
    public var process: String
  }

  public func titles(at density: Density) -> Titles {
    let isShort = density.rawValue >= Density.level.rawValue
    return Titles(
      agent: density == .full ? agent.title : agent.shortTitle,
      effort: isShort ? effort?.shortTitle : effort?.title,
      state: density == .gauge ? nil : state,
      usage: density == .gauge ? usage?.gauge : isShort ? usage?.titleWithoutCost : usage?.title,
      process: process.title)
  }

  /// What the bar's width depends on: its words, whichever figures they give. A cost that goes
  /// from $4.82 to $4.91 takes the same room.
  public var shape: String {
    var words: [String?] = []
    for titles in Density.allCases.map(titles(at:)) {
      words += [titles.agent, titles.effort, titles.state, titles.usage, titles.process]
    }
    return String(
      words.map { $0 ?? "" }.joined(separator: "\n").map { character -> Character in
        if character.isNumber { return "0" }
        return "○◔◑◕●".contains(character) ? "◑" : character
      })
  }
}

/// The step a bar is drawn at, from what its steps were measured to take: the widest that fits.
/// One not measured yet is taken to fit: it is drawn, measured, then left if it does not.
public struct StatusBarFit: Equatable, Sendable {
  public typealias Density = InspectorStatusBar.Density

  /// The width the bar is given.
  public private(set) var available: Double?
  /// The widths measured, by the bar's `shape`.
  private var widths: [String: [Density: Double]] = [:]
  /// The narrowest step's, for a bar whose words have just changed.
  private var lastGauge = 0.0

  public init() {}

  public func density(of shape: String) -> Density {
    guard let available else { return .full }
    let known = widths[shape] ?? [:]
    return Density.allCases.first { (known[$0] ?? 0) <= available } ?? .gauge
  }

  /// The bar was drawn at `density` in `available` points, and takes `width` with nothing cut.
  public mutating func note(
    width: Double, of shape: String, at density: Density, available: Double
  ) {
    self.available = available
    // The text's size changed: what was measured before says nothing any more. A few points are
    // a font whose digits are not all as wide.
    if let known = widths[shape]?[density], abs(known - width) > 12 { widths = [:] }
    if widths[shape] == nil, widths.count >= 64 { widths = [:] }
    widths[shape, default: [:]][density] = width
    if density == .gauge { lastGauge = width }
  }

  /// The least width the bar claims when it is offered `width` and takes `needed` as it is drawn:
  /// a bar that can still give up words does not hold its window wide.
  public func claimed(
    _ needed: Double, offered width: Double, of shape: String, at density: Density
  )
    -> Double
  {
    guard density != .gauge else { return needed }
    return min(needed, max(width, widths[shape]?[.gauge] ?? lastGauge))
  }
}
