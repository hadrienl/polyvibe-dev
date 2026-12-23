import Foundation

/// A notification as Windows takes it (#508): the XML of a toast, and what it gives back when the
/// user answers. Written apart from Windows' own calls, so that every system tests it.
extension DesktopNotification {
  public var toast: String {
    let texts = [title, body].filter { !$0.isEmpty }.map { "<text>\(Self.escaped($0))</text>" }
    let actions = buttons.map { button in
      // The answers are given without the window coming forward.
      let type = button.action == .openSession ? "foreground" : "background"
      return "<action content=\"\(Self.escaped(button.title))\" activationType=\"\(type)\" "
        + "arguments=\"\(button.action.rawValue)|\(token)\"/>"
    }
    return "<toast launch=\"\(Action.open.rawValue)|\(token)\"><visual>"
      + "<binding template=\"ToastGeneric\">\(texts.joined())</binding></visual>"
      + (actions.isEmpty ? "" : "<actions>\(actions.joined())</actions>")
      + (playsSystemSound ? "" : "<audio silent=\"true\"/>") + "</toast>"
  }

  /// The body for a desktop that reads it as markup, shown as it was written.
  public var markupBody: String { Self.escaped(body) }

  /// What `toast` was given as arguments: the action, and the notification's token.
  public static func answer(from arguments: String) -> (action: Action, token: String)? {
    let parts = arguments.split(separator: "|", maxSplits: 1).map(String.init)
    guard parts.count == 2, let action = Action(rawValue: parts[0]) else { return nil }
    return (action, parts[1])
  }

  /// The COM class Windows calls with the answers, one for each identifier: two copies running side
  /// by side do not take each other's.
  public static func activator(for identifier: String) -> String {
    let digits = Array(
      (DesktopEnvironment.stableHash(identifier)
        + DesktopEnvironment.stableHash(identifier + "|activator")).uppercased())
    func part(_ range: Range<Int>) -> String { String(digits[range]) }
    // A version 8 UUID: made of what its author wants.
    return "{\(part(0..<8))-\(part(8..<12))-8\(part(13..<16))-8\(part(17..<20))-\(part(20..<32))}"
  }

  /// Text of an agent, whatever it holds: XML has no way to write most control characters.
  private static func escaped(_ text: String) -> String {
    var result = ""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "&": result += "&amp;"
      case "<": result += "&lt;"
      case ">": result += "&gt;"
      case "\"": result += "&quot;"
      case "\n", "\t": result.unicodeScalars.append(scalar)
      default:
        let isRefused = scalar.value < 0x20 || (0xFFFE...0xFFFF).contains(scalar.value)
        if !isRefused { result.unicodeScalars.append(scalar) }
      }
    }
    return result
  }
}
