import AppKit
import Foundation
import Testing
import VibeApplication
import VibeConversationUI
import VibeDomain

@testable import VibePresentation
@testable import VibeUI

/// Answers when its test says so, for the sessions of one agent.
private struct AsideProvider: AgentProvider, AsideProviding, AsideAnswering {
  let base = WorkspaceProvider()
  var descriptor: AgentDescriptor { base.descriptor }
  func availability(forceRefresh: Bool) async -> AgentAvailability {
    await base.availability(forceRefresh: forceRefresh)
  }
  func models() async -> [AgentModel] { [] }
  func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    try await base.launchPlan(for: request)
  }
  func asideAnswerer() -> any AsideAnswering { self }
  func leastExpensiveAsideModelID(
    prices _: ModelPriceList?, sessionModelID _: String?
  ) async -> String? { nil }
  func answer(_ request: AsideRequest) -> AsyncThrowingStream<AsideEvent, any Error> {
    AsyncThrowingStream {
      $0.yield(.answer("About \(request.conversationID)"))
      $0.yield(.finished)
      $0.finish()
    }
  }
}

private struct AsideRegistry: AgentProviderResolving {
  func descriptors() async -> [AgentDescriptor] { [AsideProvider().descriptor] }
  func provider(id: AgentProviderID) async -> (any AgentProvider)? {
    id.rawValue == "stub" ? AsideProvider() : nil
  }
  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] { [:] }
}

/// The aside from the toolbar and the conversation, where it is shown and what erases it (#677).
@MainActor
@Suite("The aside in the workspace", .serialized, .timeLimit(.minutes(2)))
struct AsidePresentationTests {
  private let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("aside-\(UUID().uuidString)")

  private static func session(
    _ name: String, agent: String = "stub", conversation: String? = "conversation"
  ) -> WorkSession {
    WorkSession(
      name: name,
      agent: SessionAgentConfiguration(providerID: agent, resumeIdentifier: conversation),
      status: .closed, repositories: [RepositoryContext(path: "/tmp")])
  }

  private func model(_ sessions: [WorkSession]) async -> AppModel {
    let model = AppModel(
      repository: WorkspaceRepository(sessions: sessions),
      askAside: AskAside(agents: AsideRegistry(), directory: folder))
    await model.load()
    await model.asides.refreshOffering()
    model.select(sessions[0].id)
    return model
  }

  private func ask(_ model: AppModel, _ id: SessionID) async -> AsideConversation {
    let aside = model.asides.conversation(for: id)
    aside.draft = "Why?"
    aside.send()
    while aside.isAnswering { await Task.yield() }
    return aside
  }

  @Test("It is offered by an agent that can fork its conversation, once there is one")
  func availability() async throws {
    let offered = Self.session("Offered")
    let unsupported = Self.session("Other", agent: "other")
    let new = Self.session("New", conversation: nil)
    let model = await model([offered, unsupported, new])
    #expect(model.asides.availability(for: offered) == .offered)
    #expect(model.asides.availability(for: unsupported) == .unsupported)
    #expect(model.asides.availability(for: new) == .notStarted)
    var archived = offered
    try archived.archive(at: Date(), cause: .user)
    #expect(model.asides.availability(for: archived) == .archived)
    #expect(model.canShowAside)
    model.select(unsupported.id)
    #expect(!model.canShowAside)
    model.toggleAside()
    #expect(!model.asidePresentation.isShown)
  }

  @Test("It answers from the session's conversation; hiding keeps it, the trash erases it")
  func hidingIsNotErasing() async {
    let session = Self.session("One")
    let model = await model([session])
    model.toggleAside()
    #expect(model.asidePresentation.isPopoverShown)
    let aside = await ask(model, session.id)
    #expect(aside.messages.last?.text == "About conversation")
    #expect(!aside.hasUnseenAnswer)
    model.toggleAside()
    #expect(!model.asidePresentation.isShown)
    #expect(aside.exists)
    _ = await ask(model, session.id)
    #expect(aside.hasUnseenAnswer)
    model.asides.erase(session.id)
    #expect(!aside.exists)
    #expect(!aside.hasUnseenAnswer)
  }

  @Test("From a message it opens with the passage, in the placement kept")
  func fromMessage() async {
    let session = Self.session("One")
    let model = await model([session])
    model.toggleAside()
    model.detachAside()
    #expect(model.asidePresentation.isPanelShown)
    model.asidePresentation.dismiss()
    let quote = ReplyQuote(excerpt: "passage", author: .agent, date: nil)
    model.openAside(for: session.id, quoting: quote)
    #expect(model.asidePresentation.isPanelShown)
    #expect(model.asides.conversation(for: session.id).quote == quote)
    // Opened again without a passage — from a request —, it keeps the one waiting.
    model.openAside(for: session.id, quoting: nil)
    #expect(model.asides.conversation(for: session.id).quote == quote)
    // The notes keep their own placement.
    #expect(model.notesPresentation.placement == .popover)
  }

  @Test("Another session selected: the popover closes, and each keeps its own aside")
  func selection() async {
    let first = Self.session("One")
    let second = Self.session("Two")
    let model = await model([first, second])
    model.toggleAside()
    _ = await ask(model, first.id)
    model.select(second.id)
    #expect(!model.asidePresentation.isShown)
    #expect(model.asides.existing(second.id)?.exists != true)
    #expect(model.asides.existing(first.id)?.exists == true)
  }

  @Test("The floating window on a session without asides asks nothing there")
  func unavailableSession() async {
    let first = Self.session("One")
    let other = Self.session("Other", agent: "other")
    let model = await model([first, other])
    model.toggleAside()
    model.detachAside()
    model.select(other.id)
    #expect(model.asidePresentation.active?.sessionID == other.id)
    let aside = await ask(model, other.id)
    #expect(aside.failure != nil)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }

  @Test("Archiving the session erases its aside and what it wrote")
  func archiving() async throws {
    let session = Self.session("One")
    let model = await model([session])
    let aside = await ask(model, session.id)
    let files = folder.appendingPathComponent(session.id.rawValue.uuidString)
    #expect(FileManager.default.fileExists(atPath: files.path))
    await model.archive(session.id)
    #expect(!aside.exists)
    #expect(model.asides.existing(session.id) == nil)
    #expect(!FileManager.default.fileExists(atPath: files.path))
    try? FileManager.default.removeItem(at: folder)
  }

  @Test("The panel names the session, and can be reattached")
  func panel() async {
    let session = Self.session("One")
    let model = await model([session])
    let controller = AsidePanelController(model: model, frameName: "VibeAsidePanel-\(UUID())")
    defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(controller.frameName)") }
    let panel = controller.makePanel(session: session)
    defer {
      panel.contentView = nil
      panel.close()
    }
    #expect(!panel.isVisible)
    #expect(panel.title == "Aside · One")
    #expect(panel.titlebarAccessoryViewControllers.count == 1)
  }
}
