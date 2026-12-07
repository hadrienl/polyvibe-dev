import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

/// Answers with the model and the effort it was asked on.
private struct ModelTellingProvider: AgentProvider, AsideProviding, AsideAnswering {
  let descriptor = AgentDescriptor(id: AgentProviderID("stub"), displayName: "Stub")
  var leastExpensive: String? = "small"

  func availability(forceRefresh: Bool) async -> AgentAvailability {
    AgentAvailability(
      state: .available, installation: nil,
      diagnostic: AgentDiagnostic(
        providerID: descriptor.id, providerName: descriptor.displayName, state: .available,
        summary: "", probedAt: Date(timeIntervalSince1970: 0), remediations: []))
  }
  func models() async -> [AgentModel] { [] }
  func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    throw AgentLaunchError.unavailable(.notFound)
  }
  func asideAnswerer() -> any AsideAnswering { self }
  func leastExpensiveAsideModelID(
    prices _: ModelPriceList?, sessionModelID _: String?
  ) async -> String? { leastExpensive }
  func answer(_ request: AsideRequest) -> AsyncThrowingStream<AsideEvent, any Error> {
    AsyncThrowingStream {
      $0.yield(.answer("\(request.modelID ?? "-") \(request.effort ?? "-")"))
      $0.finish()
    }
  }
}

private struct ModelTellingRegistry: AgentProviderResolving {
  let provider: ModelTellingProvider
  func descriptors() async -> [AgentDescriptor] { [provider.descriptor] }
  func provider(id: AgentProviderID) async -> (any AgentProvider)? {
    id == provider.descriptor.id ? provider : nil
  }
  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] { [:] }
}

@MainActor
@Suite("The model an aside is answered on")
struct AskAsideModelTests {
  private let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("ask-aside-\(UUID().uuidString)")

  /// The model and the effort the agent was asked on.
  private func asked(
    _ choice: AsideModelChoice?, leastExpensive: String? = "small"
  ) async throws -> String {
    defer { try? FileManager.default.removeItem(at: folder) }
    let preferences = InMemoryAsidePreferences()
    if let choice { preferences.setModel(choice, for: AgentProviderID("stub")) }
    let ask = AskAside(
      agents: ModelTellingRegistry(provider: ModelTellingProvider(leastExpensive: leastExpensive)),
      directory: folder, preferences: preferences)
    let session = WorkSession(
      name: "One",
      agent: SessionAgentConfiguration(
        providerID: "stub", modelID: "large", resumeIdentifier: "conversation", effort: "high"),
      status: .closed, repositories: [RepositoryContext(path: "/tmp")])
    let stream = try await ask(
      AskAside.Question(text: "Why?", quote: nil, earlier: []), about: session, pending: [])
    var said = ""
    for try await event in stream {
      if case .answer(let text) = event { said = text }
    }
    return said
  }

  @Test("Unless chosen, the agent's least expensive model, at its own effort")
  func leastExpensive() async throws {
    #expect(try await asked(nil) == "small -")
    #expect(try await asked(.leastExpensive) == "small -")
  }

  @Test("Where nothing tells the least expensive model, the session's answers")
  func unknownLeastExpensive() async throws {
    #expect(try await asked(nil, leastExpensive: nil) == "large high")
  }

  @Test("The session's model keeps the session's effort; a chosen one does not")
  func chosen() async throws {
    #expect(try await asked(.session) == "large high")
    #expect(try await asked(.model("medium")) == "medium -")
    // The session's model, named: it is the session's still.
    #expect(try await asked(.model("large")) == "large high")
    #expect(try await asked(nil, leastExpensive: "large") == "large high")
  }

  @Test("The least expensive of a catalogue is the cheapest to read, among the models priced")
  func cheapestOfACatalogue() {
    func price(_ input: Decimal) -> ModelPrice {
      ModelPrice(input: input, cacheRead: input, cacheWrite: input, output: 1)
    }
    let prices = ModelPriceList(
      fetchedAt: Date(timeIntervalSince1970: 0),
      prices: ["openai/big": price(5), "small": price(1), "openai/other": price(1)])
    let models = ["big", "unpriced", "small", "other"].map { AgentModel(id: $0, displayName: $0) }
    #expect(
      ModelTellingProvider.leastExpensive(of: models, prices: prices, providerID: "codex")
        == "small")
    #expect(
      ModelTellingProvider.leastExpensive(of: models, prices: nil, providerID: "codex") == nil)
    #expect(
      ModelTellingProvider.leastExpensive(
        of: [AgentModel(id: "unpriced", displayName: "U")], prices: prices, providerID: "codex")
        == nil)
  }
}
