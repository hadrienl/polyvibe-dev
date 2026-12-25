import Foundation

/// The address an agent of the Mac writes to point at a session, `polyvibe://session/<id>`: the
/// phone shows that session too. The Mac's own rule is `SessionLink`, which this package cannot
/// see.
public enum RemoteSessionLink {
  /// Whether the address is of the application's own, for iOS to open none of them.
  public static func isOwn(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "polyvibe"
  }

  /// The id of the session an address names, as `RemoteSession.id` writes it.
  public static func sessionID(at url: URL) -> String? {
    guard isOwn(url), url.host?.lowercased() == "session", url.query == nil, url.fragment == nil,
      url.pathComponents.count == 2
    else { return nil }
    return UUID(uuidString: url.lastPathComponent)?.uuidString
  }
}
