import Foundation
import Testing
import VibeApplication

@testable import VibePersistence

@MainActor
@Suite("The model of an agent's asides")
struct UserDefaultsAsidePreferencesTests {
  @Test("The least expensive until another is chosen, agent by agent")
  func roundTrip() {
    let suite = "vibe.manager.tests.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let claude = AgentProviderID("claude-code")
    let preferences = UserDefaultsAsidePreferences(suiteName: suite)
    #expect(preferences.model(for: claude) == .leastExpensive)

    // A model named like a choice is still a model.
    for choice in [AsideModelChoice.session, .model("sonnet"), .model("session"), .leastExpensive] {
      preferences.setModel(choice, for: claude)
      #expect(UserDefaultsAsidePreferences(suiteName: suite).model(for: claude) == choice)
      #expect(preferences.model(for: AgentProviderID("codex")) == .leastExpensive)
    }
  }

  @Test("A value this build does not know reads as the least expensive")
  func unknownValue() {
    let suite = "vibe.manager.tests.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    UserDefaults(suiteName: suite)?.set("later", forKey: "aside.codex.model.v1")

    #expect(
      UserDefaultsAsidePreferences(suiteName: suite).model(for: AgentProviderID("codex"))
        == .leastExpensive)
  }
}
