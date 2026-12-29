import CompanionCore
import Foundation
import Testing

/// The conversation by pages, from its end (#936).
struct RemoteConversationPagingTests {
  private func conversation(
    _ id: String = "S", window: Int? = RemoteConversation.pageSize, hasEarlier: Bool? = true
  ) -> RemoteConversation {
    RemoteConversation(
      sessionID: id, entries: [RemoteEntry(id: "e", kind: .agent("hi"))], window: window,
      hasEarlier: hasEarlier)
  }

  @Test("A page's window and whether earlier entries exist travel, and older ends still read it")
  func codec() throws {
    let paged = conversation(window: 100, hasEarlier: true)
    let frame = RemoteFrame.encode(.conversation(paged))
    var decoder = RemoteFrame.Decoder()
    #expect(try decoder.append(frame) == [.conversation(paged)])
    // A Mac older than protocol 8 says neither: the phone takes it for all there is.
    let data = try JSONEncoder().encode(paged)
    var older = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    older["window"] = nil
    older["hasEarlier"] = nil
    let decoded = try JSONDecoder().decode(
      RemoteConversation.self, from: JSONSerialization.data(withJSONObject: older))
    #expect(decoded.window == nil)
    #expect(decoded.hasEarlier == nil)
    #expect(decoded.entries == paged.entries)
    let request = RemoteMessage.showEntries(sessionID: "S", count: 100)
    #expect(try RemoteFrame.Decoder().appending(RemoteFrame.encode(request)) == [request])
  }

  @Test("Only ends of protocol 8 page the conversation")
  func version() {
    #expect(CompanionRemote.pagesConversations(CompanionRemote.protocolVersion))
    #expect(!CompanionRemote.pagesConversations(7))
    #expect(!CompanionRemote.pagesConversations(nil))
  }

  @Test("A window grows a page at a time, never past the most a phone may ask for")
  func windows() {
    #expect(RemoteConversation.widened(RemoteConversation.pageSize) == 100)
    #expect(RemoteConversation.widened(0) == 100)
    #expect(
      RemoteConversation.widened(RemoteConversation.maximumWindow)
        == RemoteConversation.maximumWindow)
    #expect(RemoteConversation.clamped(1) == RemoteConversation.pageSize)
    #expect(RemoteConversation.clamped(1_000_000) == RemoteConversation.maximumWindow)
  }

  @Test("The page before is asked once, until it comes")
  func asksOnce() {
    var paging = RemoteConversationPaging()
    paging.show("S")
    let first = conversation()
    #expect(!paging.isLoading(first))
    #expect(
      paging.earlier(than: first, macProtocolVersion: CompanionRemote.protocolVersion)
        == .showEntries(sessionID: "S", count: 100))
    #expect(paging.isLoading(first))
    // A push of the last page, sent before the Mac read the request, asks nothing more.
    #expect(paging.earlier(than: first, macProtocolVersion: CompanionRemote.protocolVersion) == nil)
    let widened = conversation(window: 100)
    #expect(!paging.isLoading(widened))
    #expect(
      paging.earlier(than: widened, macProtocolVersion: CompanionRemote.protocolVersion)
        == .showEntries(sessionID: "S", count: 150))
  }

  @Test("Nothing is asked with nothing before, of an older Mac, or for another conversation")
  func asksNothing() {
    var paging = RemoteConversationPaging()
    paging.show("S")
    let version = CompanionRemote.protocolVersion
    #expect(paging.earlier(than: conversation(hasEarlier: false), macProtocolVersion: version) == nil)
    #expect(paging.earlier(than: conversation(), macProtocolVersion: 7) == nil)
    #expect(
      paging.earlier(
        than: conversation(window: nil, hasEarlier: nil), macProtocolVersion: version) == nil)
    #expect(paging.earlier(than: conversation("T"), macProtocolVersion: version) == nil)
    #expect(paging.earlier(than: nil, macProtocolVersion: version) == nil)
  }

  @Test("Showing a conversation again starts from its last page; a reconnection asks the pages again")
  func reset() {
    var paging = RemoteConversationPaging()
    paging.show("S")
    #expect(paging.resumed() == nil)
    _ = paging.earlier(than: conversation(), macProtocolVersion: CompanionRemote.protocolVersion)
    #expect(paging.resumed() == .showEntries(sessionID: "S", count: 100))
    paging.show("S")
    #expect(paging.requested == nil)
    #expect(!paging.isLoading(conversation()))
    #expect(paging.resumed() == nil)
  }

  @Test("The entry that was first lands where it was on screen")
  func anchor() {
    // Its top 30 points below the top of a 600-point screen, 100 points tall: the anchor puts its
    // top at 0 + y × (600 - 100).
    let y = ConversationPrepend.anchor(
      rowTop: 1030, rowHeight: 100, visibleTop: 1000, visibleHeight: 600)
    #expect(abs(y * 500 - 30) < 0.001)
    // Taller than the screen, its top above it: still where it was.
    let tall = ConversationPrepend.anchor(
      rowTop: 900, rowHeight: 1000, visibleTop: 1000, visibleHeight: 600)
    #expect(abs(tall * (600 - 1000) - -100) < 0.001)
    #expect(
      ConversationPrepend.anchor(rowTop: 0, rowHeight: 600, visibleTop: 0, visibleHeight: 600) == 0)
  }
}

extension RemoteFrame.Decoder {
  fileprivate func appending(_ bytes: Data) throws -> [RemoteMessage] {
    var decoder = self
    return try decoder.append(bytes)
  }
}
