import CompanionCore
import Foundation
import Testing

@Test("The address of a session names it as the Mac lists it, and nothing else does")
func remoteSessionLink() throws {
  let id = UUID().uuidString
  let link = try #require(URL(string: "polyvibe://session/\(id.lowercased())"))
  #expect(RemoteSessionLink.sessionID(at: link) == id)
  let others = [
    "https://session/\(id)", "polyvibe://other/\(id)", "polyvibe://session/x",
    "polyvibe://session/\(id)/more",
  ]
  for other in others {
    #expect(RemoteSessionLink.sessionID(at: try #require(URL(string: other))) == nil)
  }
}
