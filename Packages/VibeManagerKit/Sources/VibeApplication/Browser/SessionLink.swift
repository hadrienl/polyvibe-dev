import Foundation
import VibeDomain

/// The address of a session, `polyvibe://session/<id>`: what an agent writes in its reply so that
/// the user goes to the session with a click — a coordinator pointing at one of its children.
///
/// Known to the application's own links only. The scheme is not registered with macOS, so no page
/// and no other application can use it, and following it does nothing but show the session.
public enum SessionLink {
  public static let scheme = "polyvibe"
  static let host = "session"

  public static func address(of id: SessionID) -> String {
    "\(scheme)://\(host)/\(id.rawValue.uuidString)"
  }

  /// The session an address names; `nil` for any other address, one with anything more included.
  public static func session(at url: URL) -> SessionID? {
    guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
      url.user == nil, url.port == nil, url.query == nil, url.fragment == nil,
      url.pathComponents.count == 2, let id = UUID(uuidString: url.lastPathComponent)
    else { return nil }
    return SessionID(rawValue: id)
  }

  /// The address written over the character at `offset` of a text, if one is: a terminal finds
  /// links in what it shows, and knows no address of ours.
  public static func address(in text: String, at offset: Int) -> String? {
    text.matches(of: /polyvibe:\/\/session\/[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\b/)
      .first {
        let start = text.distance(from: text.startIndex, to: $0.range.lowerBound)
        return (start..<(start + $0.output.count)).contains(offset)
      }
      .map { String($0.output) }
  }
}
