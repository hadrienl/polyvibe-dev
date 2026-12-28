/// The system a theme is drawn on, as an agent is told (#900): the fonts it may count on are not the
/// same, and one that is neither installed nor on Google Fonts cannot be drawn.
public enum ThemePlatform: CaseIterable, Sendable {
  case macOS, windows, linux

  public static var current: ThemePlatform {
    #if os(Windows)
      .windows
    #elseif os(Linux)
      .linux
    #else
      .macOS
    #endif
  }

  var name: String {
    switch self {
    case .macOS: "macOS"
    case .windows: "Windows"
    case .linux: "Linux"
    }
  }

  /// Where the family of the messages comes from.
  var messageFonts: String {
    let google = "the exact name of any Google Fonts family, which the application downloads"
    return switch self {
    case .macOS:
      "a font every Mac has (SF Pro, New York, Avenir Next, Charter, Iowan Old Style, "
        + "Helvetica Neue, Georgia…) or \(google)"
    case .windows:
      "a font every Windows has (Segoe UI, Georgia, Cambria, Constantia, Candara, Corbel, "
        + "Trebuchet MS, Verdana…) or \(google)"
    case .linux:
      "\(google) — no other font can be counted on"
    }
  }

  /// Where the family of the code comes from, and what null keeps.
  var codeFonts: String {
    let google =
      "the exact name of a monospaced Google Fonts family (JetBrains Mono, Fira Code, IBM Plex "
      + "Mono…)"
    return switch self {
    case .macOS: "SF Mono, Menlo, Monaco, or \(google). null keeps SF Mono."
    case .windows: "Consolas, Courier New, or \(google). null keeps the system's."
    case .linux: "\(google). null keeps the system's."
    }
  }
}
