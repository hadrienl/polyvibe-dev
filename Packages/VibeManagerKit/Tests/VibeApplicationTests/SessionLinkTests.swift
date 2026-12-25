import Foundation
import Testing
import VibeApplication
import VibeDomain

@Suite("The address of a session")
struct SessionLinkTests {
  @Test("It names its session, whatever its case, and shows it whatever Settings say")
  func roundTrip() throws {
    let id = SessionID()
    let link = try #require(URL(string: SessionLink.address(of: id)))
    #expect(SessionLink.session(at: link) == id)
    let lowered = try #require(URL(string: SessionLink.address(of: id).lowercased()))
    #expect(SessionLink.session(at: lowered) == id)
    #expect(
      LinkRouting.route(
        link, gesture: .click(alternate: true), preference: .defaultBrowser, hasWebView: false)
        == .session(id))
    #expect(LinkMenuAction.actions(for: link, hasWebView: true) == [.showSession, .copy])
  }

  @Test("It never leaves the application")
  func staysInside() throws {
    let link = try #require(URL(string: SessionLink.address(of: SessionID())))
    #expect(!LinkRouting.opensOutside(link))
    #expect(ExternalOpening.plan(for: link) == nil)
  }

  @Test("Any other address of the scheme is refused")
  func others() throws {
    let id = UUID().uuidString
    for text in [
      "polyvibe://session/nothing", "polyvibe://session/\(id)/more", "polyvibe://session/\(id)?a=b",
      "polyvibe://other/\(id)", "https://session/\(id)",
    ] {
      let url = try #require(URL(string: text))
      #expect(SessionLink.session(at: url) == nil)
    }
  }

  @Test("The instructions of a coordinator write the address the application reads")
  func instructions() {
    #expect(CoordinatorInstructions.text.contains("](polyvibe://session/<its id>)"))
  }
}
