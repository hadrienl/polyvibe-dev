import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

/// The hashes the application writes — a session's pseudonym and a path's components in the
/// diagnostics, the fingerprint of the hooks a user approved — read the same on the Mac, where
/// CryptoKit computes them, and on Windows and Linux, where swift-crypto does (#484). The expected
/// values are literals: the same test passes on all three, or the hashes differ.
@Suite("The same hashes on every platform")
struct HashTests {
  @Test("A session's pseudonym: an HMAC-SHA256 of its identifier")
  func pseudonym() throws {
    let id = SessionID(
      rawValue: try #require(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")))
    let pseudonym = SessionPseudonym(id, salt: Data("a salt that never leaves".utf8))
    #expect(pseudonym.rawValue == "s-9d1ed150")
  }

  @Test(
    "A path's component: the start of its SHA-256",
    arguments: [("Projects", "…04e2"), ("secret-client", "…1194"), ("été", "…bd01")])
  func pathComponent(component: String, expected: String) {
    #expect(RedactedPath.hashed(component) == expected)
  }

  @Test("The fingerprint of an agent's hooks: a SHA-256 of what the user approved")
  func hooksFingerprint() {
    let plan = AgentLaunchPlan(
      providerID: AgentProviderID("codex"), executablePath: "/usr/local/bin/codex",
      arguments: ["exec", "-c", "hooks.SessionStart=[]"], environment: ["HOME": "/home/alice"],
      workingDirectoryPath: "/home/alice/project", promptDelivery: .none)
    #expect(
      ReportAgentActivity.fingerprint(of: plan)
        == "0492c107c96b309af47859f43bc04bf9888886376df288b13b9a24a15df579e6")
  }
}
