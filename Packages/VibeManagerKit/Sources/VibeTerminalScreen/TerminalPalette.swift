import SwiftTerm

/// A colour as a view paints it: sRGB, eight bits a channel.
public struct TerminalRGB: Hashable, Sendable {
  public var red: UInt8
  public var green: UInt8
  public var blue: UInt8

  public init(red: UInt8, green: UInt8, blue: UInt8) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  /// `0xRRGGBB`.
  public init(_ hex: UInt32) {
    self.init(
      red: UInt8(truncatingIfNeeded: hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8),
      blue: UInt8(truncatingIfNeeded: hex))
  }

  init(_ color: SwiftTerm.Color) {
    self.init(
      red: UInt8(color.red >> 8), green: UInt8(color.green >> 8), blue: UInt8(color.blue >> 8))
  }

  /// Back to SwiftTerm's colour, sixteen bits a channel.
  var swiftTermColor: SwiftTerm.Color {
    SwiftTerm.Color(red8: UInt16(red), green8: UInt16(green), blue8: UInt16(blue))
  }

  /// Halfway to `other`: SwiftTerm's dim text, faint against its background.
  func halfway(to other: TerminalRGB) -> TerminalRGB {
    TerminalRGB(
      red: UInt8((Int(red) + Int(other.red)) / 2),
      green: UInt8((Int(green) + Int(other.green)) / 2),
      blue: UInt8((Int(blue) + Int(other.blue)) / 2))
  }
}

/// The colours a terminal is drawn with: its default pair, its cursor and selection, and the 256
/// colours programs name by number. The default pair is the system's text colours, as
/// `configureNativeColors` gives the Mac's; the numbered ones are the emulator's, which
/// `TerminalScreen` reads back from it — SwiftTerm derives those past the sixteenth from the pair.
public struct TerminalPalette: Hashable, Sendable {
  public var foreground: TerminalRGB
  public var background: TerminalRGB
  /// The cursor's colour; the foreground's when `nil`.
  public var cursor: TerminalRGB?
  /// Behind selected text.
  public var selection: TerminalRGB
  /// The 256 numbered colours: 16 named, a 6 × 6 × 6 cube, 24 greys.
  public var ansi: [TerminalRGB]
  /// Bold text in one of the eight first colours takes its bright twin, as SwiftTerm's views do by
  /// default (`useBrightColors`).
  public var boldIsBright = true

  public init(
    foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB? = nil,
    selection: TerminalRGB, ansi: [TerminalRGB] = TerminalPalette.standardColors
  ) {
    self.foreground = foreground
    self.background = background
    self.cursor = cursor
    self.selection = selection
    self.ansi = ansi.count == 256 ? ansi : TerminalPalette.standardColors
  }

  /// The system's text on its text background, in light mode.
  public static let light = TerminalPalette(
    foreground: TerminalRGB(0x000000), background: TerminalRGB(0xFFFFFF),
    selection: TerminalRGB(0xB3D7FF))

  /// The system's text on its text background, in dark mode.
  public static let dark = TerminalPalette(
    foreground: TerminalRGB(0xFFFFFF), background: TerminalRGB(0x1E1E1E),
    selection: TerminalRGB(0x3F638B))

  /// Until the emulator's own are read: SwiftTerm's sixteen (`terminalAppColors`, which its
  /// terminal installs), then xterm's cube and greys.
  public static let standardColors: [TerminalRGB] = {
    var colors = SwiftTerm.Color.terminalAppColors.prefix(16).map(TerminalRGB.init)
    let steps: [UInt8] = [0x00, 0x5F, 0x87, 0xAF, 0xD7, 0xFF]
    for index in 0..<216 {
      colors.append(
        TerminalRGB(
          red: steps[(index / 36) % 6], green: steps[(index / 6) % 6], blue: steps[index % 6])
      )
    }
    for index in 0..<24 {
      let grey = UInt8(8 + index * 10)
      colors.append(TerminalRGB(red: grey, green: grey, blue: grey))
    }
    return colors
  }()

  /// What a cell with `attribute` looks like, as SwiftTerm's Mac view draws it
  /// (`AppleTerminalView.getAttributes`): reverse video swaps the default pair rather than invert
  /// it, bold brightens the eight first colours, dim text goes halfway to its background.
  public func style(of attribute: Attribute) -> TerminalCellStyle {
    let flags = attribute.style
    var foregroundColor = attribute.fg
    var backgroundColor = attribute.bg
    if flags.contains(.inverse) {
      swap(&foregroundColor, &backgroundColor)
      if foregroundColor == .defaultColor { foregroundColor = .defaultInvertedColor }
      if backgroundColor == .defaultColor { backgroundColor = .defaultInvertedColor }
    }
    let bold = flags.contains(.bold)
    let resolvedBackground = resolve(backgroundColor, isForeground: false, bold: false)
    var resolvedForeground = resolve(foregroundColor, isForeground: true, bold: bold)
    if flags.contains(.dim) {
      resolvedForeground = resolvedForeground.halfway(to: resolvedBackground)
    }
    let underline: TerminalUnderline? =
      flags.contains(.underline) ? TerminalUnderline(attribute.underlineStyle) : nil
    let underlineColor =
      underline == nil
      ? nil : attribute.underlineColor.map { resolve($0, isForeground: true, bold: bold) }
    // The default background is the view's own, not painted cell by cell.
    let paintsBackground = backgroundColor != .defaultColor
    return TerminalCellStyle(
      foreground: flags.contains(.invisible) ? resolvedBackground : resolvedForeground,
      background: paintsBackground ? resolvedBackground : nil,
      bold: bold, italic: flags.contains(.italic), underline: underline,
      underlineColor: underlineColor, strikethrough: flags.contains(.crossedOut),
      blink: flags.contains(.blink))
  }

  func resolve(_ color: Attribute.Color, isForeground: Bool, bold: Bool) -> TerminalRGB {
    switch color {
    case .defaultColor:
      return isForeground ? foreground : background
    case .defaultInvertedColor:
      return isForeground ? background : foreground
    case .ansi256(let code):
      var index = Int(code)
      if boldIsBright, bold, index < 7 { index += 8 }
      return ansi[index]
    case .trueColor(let red, let green, let blue):
      return TerminalRGB(red: red, green: green, blue: blue)
    }
  }
}

/// How one cell is drawn, colours resolved.
public struct TerminalCellStyle: Hashable, Sendable {
  public var foreground: TerminalRGB
  /// `nil` where the view's own background shows.
  public var background: TerminalRGB?
  public var bold: Bool
  public var italic: Bool
  public var underline: TerminalUnderline?
  /// The underline's own colour, when the program set one; the foreground's otherwise.
  public var underlineColor: TerminalRGB?
  public var strikethrough: Bool
  public var blink: Bool

  public init(
    foreground: TerminalRGB, background: TerminalRGB? = nil, bold: Bool = false,
    italic: Bool = false, underline: TerminalUnderline? = nil, underlineColor: TerminalRGB? = nil,
    strikethrough: Bool = false, blink: Bool = false
  ) {
    self.foreground = foreground
    self.background = background
    self.bold = bold
    self.italic = italic
    self.underline = underline
    self.underlineColor = underlineColor
    self.strikethrough = strikethrough
    self.blink = blink
  }
}

/// How text is underlined (`SGR 4:n`).
public enum TerminalUnderline: Hashable, Sendable {
  case single, double, curly, dotted, dashed

  /// An underline with no style given is a single one, as the Mac's view draws it.
  init(_ style: UnderlineStyle) {
    switch style {
    case .double: self = .double
    case .curly: self = .curly
    case .dotted: self = .dotted
    case .dashed: self = .dashed
    default: self = .single
    }
  }
}
