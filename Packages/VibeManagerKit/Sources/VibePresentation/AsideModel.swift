import Foundation
import Observation
import VibeApplication
import VibeDomain

/// Every session's aside (#677): one each, made when it is first shown, gone when it is erased,
/// when its session is closed or archived, and when the application quits.
@MainActor
@Observable
public final class AsideModel {
  /// Why a session offers no aside.
  public enum Availability: Equatable {
    case offered
    /// Its agent cannot fork a conversation without writing it.
    case unsupported
    /// Its conversation has not started: there is nothing to ask about.
    case notStarted
    /// It is archived: what its asides write would outlive it.
    case archived
  }

  private var conversations: [SessionID: AsideConversation] = [:]
  private var offeringProviderIDs: Set<String> = []
  @ObservationIgnored private let askAside: AskAside?
  /// The session as it is now, and what its agent waits on the user for, the request given first.
  @ObservationIgnored var session: (SessionID) -> WorkSession? = { _ in nil }
  @ObservationIgnored var pending: (SessionID, AgentRequestID?) -> [AgentRequestContent] = {
    _, _ in []
  }
  @ObservationIgnored var isOnScreen: (SessionID) -> Bool = { _ in false }
  /// The process that answers for a session's aside, and then none: what the web view's channel
  /// lets in.
  @ObservationIgnored public var processChanged: (SessionID, Int32?) -> Void = { _, _ in }

  @ObservationIgnored private let preferences: any AsidePreferences
  /// What the user chose in this run, for the Settings to show at once.
  private var modelChoices: [AgentProviderID: AsideModelChoice] = [:]

  /// - Parameter preferences: the ones `askAside` reads.
  public init(
    askAside: AskAside? = nil, preferences: any AsidePreferences = InMemoryAsidePreferences()
  ) {
    self.askAside = askAside
    self.preferences = preferences
  }

  /// Whether the agent's sessions offer an aside: what its page of the Settings shows a model for.
  public func isOffered(by provider: AgentProviderID) -> Bool {
    offeringProviderIDs.contains(provider.rawValue)
  }

  /// The model the agent's asides are answered on.
  public func modelChoice(for provider: AgentProviderID) -> AsideModelChoice {
    modelChoices[provider] ?? preferences.model(for: provider)
  }

  /// Holds from the next question on.
  public func setModelChoice(_ choice: AsideModelChoice, for provider: AgentProviderID) {
    preferences.setModel(choice, for: provider)
    modelChoices[provider] = choice
  }

  /// Learns again which agents offer asides.
  func refreshOffering() async {
    guard let askAside else { return }
    let identifiers = await askAside.offeringProviderIDs()
    if offeringProviderIDs != identifiers { offeringProviderIDs = identifiers }
  }

  package func availability(for session: WorkSession) -> Availability {
    guard session.status != .archived else { return .archived }
    guard let agent = session.agent, offeringProviderIDs.contains(agent.providerID) else {
      return .unsupported
    }
    return agent.resumeIdentifier?.isEmpty == false ? .offered : .notStarted
  }

  /// The session's aside if there is one: the toolbar asks without making it.
  package func existing(_ id: SessionID) -> AsideConversation? { conversations[id] }

  package func conversation(for id: SessionID) -> AsideConversation {
    if let conversation = conversations[id] { return conversation }
    let conversation = AsideConversation()
    conversation.ask = { [weak self, weak conversation] question in
      guard let self, let askAside = self.askAside, let session = self.session(id),
        self.availability(for: session) == .offered
      else {
        throw AsideError.couldNotStart
      }
      return try await askAside(
        question, about: session, pending: self.pending(id, conversation?.requestID))
    }
    conversation.isOnScreen = { [weak self] in self?.isOnScreen(id) ?? false }
    conversation.processChanged = { [weak self] in self?.processChanged(id, $0) }
    conversations[id] = conversation
    return conversation
  }

  package func erase(_ id: SessionID) {
    conversations[id]?.erase()
  }

  /// The session is gone from the workspace: what its asides wrote goes too.
  func release(_ id: SessionID) {
    erase(id)
    conversations[id] = nil
    askAside?.removeFiles(of: id)
  }
}

/// Where the session's aside is on screen (#677), as its notes are.
@MainActor
public final class AsidePresentation: SessionWidgetPresentation {
  package init(layout: WorkspaceLayoutController) {
    super.init(
      placement: { layout.asidePlacement }, keep: { layout.setAsidePlacement($0) },
      size: { layout.asidePopoverSize }, keepSize: { layout.setAsidePopoverSize($0) })
  }
}

extension AppModel {
  /// The toolbar's Aside button (#677).
  public var canShowAside: Bool {
    guard let session = selectedSession, !isPresentingNewSession else { return false }
    return offersAside(session)
  }

  package func offersAside(_ session: WorkSession) -> Bool {
    asides.availability(for: session) == .offered
  }

  /// The toolbar's button.
  public func toggleAside() {
    guard !asidePresentation.ignoresPress else { return }
    guard canShowAside, let id = selectedSessionID else {
      asidePresentation.dismiss()
      return
    }
    asidePresentation.toggle(for: id)
    if asidePresentation.isShown { focusAside(of: id) }
  }

  /// From the conversation: about a passage, or about what the agent asks.
  func openAside(
    for id: SessionID, quoting quote: ReplyQuote?, about request: AgentRequestID? = nil
  ) {
    guard let session = session(withID: id), offersAside(session) else { return }
    let conversation = asides.conversation(for: id)
    if let quote { conversation.quote = quote }
    if let request { conversation.requestID = request }
    asidePresentation.show(for: id)
    focusAside(of: id)
  }

  /// The field takes the keyboard, its floating window too when it was already open: what is typed
  /// next must not go to the session.
  private func focusAside(of id: SessionID) {
    if asidePresentation.isPanelShown { asidePresentation.focusPanel?() }
    asides.conversation(for: id).requestFocus()
  }

  /// Escape in the field: the popover closes, the panel stays, the session takes the keyboard back.
  public func leaveAside() {
    leave(asidePresentation)
  }

  /// Detach to a Floating Window, and the reverse: where the aside is kept from now on.
  public func detachAside() { moveAside(to: .panel) }
  public func attachAside() { moveAside(to: .popover) }

  private func moveAside(to placement: SessionWidgetPlacement) {
    guard let id = asidePresentation.active?.sessionID ?? selectedSessionID else { return }
    asidePresentation.show(for: id, placement: placement)
    focusAside(of: id)
  }

  func connectAsides() {
    asides.session = { [weak self] in self?.session(withID: $0) }
    asides.pending = { [weak self] id, first in
      let requests = self?.shownActivity(for: id)?.requests ?? []
      return (requests.filter { $0.id == first } + requests.filter { $0.id != first })
        .map(\.content)
    }
    asides.isOnScreen = { [weak self] in self?.asidePresentation.active?.sessionID == $0 }
    webBrowsing?.asideGroupName = String(
      localized: "Aside", bundle: .module,
      comment: "A conversation beside the session's, which nothing of goes back to it (#677).")
  }
}
