/// The pages of the conversation shown that the phone asked the Mac for (#936): the last one at
/// first, then one more each time the reader comes near the top, one request at a time.
public struct RemoteConversationPaging: Equatable, Sendable {
  public private(set) var sessionID: String?
  /// The window asked for beyond the first page; `nil` until then.
  public private(set) var requested: Int?

  public init() {}

  /// Another conversation shown, or the same shown again: the Mac starts over from its last page.
  public mutating func show(_ sessionID: String?) {
    self.sessionID = sessionID
    requested = nil
  }

  /// Whether earlier entries were asked for and have not come yet.
  public func isLoading(_ conversation: RemoteConversation?) -> Bool {
    guard let requested, let conversation, conversation.sessionID == sessionID else { return false }
    return requested > (conversation.window ?? 0)
  }

  /// What asks the Mac for the page before `conversation`'s first entry: `nil` while one is on its
  /// way, when there is none before, or to a Mac older than protocol 8, which would skip it.
  public mutating func earlier(
    than conversation: RemoteConversation?, macProtocolVersion: Int?
  ) -> RemoteMessage? {
    guard CompanionRemote.pagesConversations(macProtocolVersion), let conversation,
      conversation.sessionID == sessionID, conversation.hasEarlier == true,
      let window = conversation.window, !isLoading(conversation)
    else { return nil }
    let widened = RemoteConversation.widened(window)
    guard widened > window else { return nil }
    requested = widened
    return .showEntries(sessionID: conversation.sessionID, count: widened)
  }

  /// What asks the Mac, connected again, for the pages read before, right after the conversation
  /// is shown again from its last page. Only pages a Mac of protocol 8 sent were asked for: sent
  /// before its welcome, it reaches the same Mac, or another that skips it.
  public func resumed() -> RemoteMessage? {
    guard let sessionID, let requested else { return nil }
    return .showEntries(sessionID: sessionID, count: requested)
  }
}

/// Where the reader stays when earlier entries come in above them (#936): the entry that was
/// first is brought back where it was on screen, rather than pushed down by everything added
/// above it.
public enum ConversationPrepend {
  /// The vertical unit point of the scroll proxy's anchor that puts a row back where it was: the
  /// proxy lines up the same point of the row and of the visible area, so the row's top lands at
  /// `visibleTop + y × (visibleHeight - rowHeight)`.
  ///
  /// - Parameter rowTop: where the row's top was, in the content's coordinates.
  /// - Parameter visibleTop: where the visible area began then, in the same coordinates.
  public static func anchor(
    rowTop: Double, rowHeight: Double, visibleTop: Double, visibleHeight: Double
  ) -> Double {
    let room = visibleHeight - rowHeight
    // A row as tall as the visible area lands at its top whatever the point.
    guard abs(room) > 0.5 else { return 0 }
    return (rowTop - visibleTop) / room
  }
}
