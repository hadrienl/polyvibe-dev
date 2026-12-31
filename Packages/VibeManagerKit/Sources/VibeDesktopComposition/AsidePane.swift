import Foundation
import Observation
import VibeApplication
import VibeConversationDocument
import VibeDomain
import VibeLocalizationCompat
import VibePresentation

/// The session's aside on Windows and Linux (#921), from `AsidePresentation` and `AsideModel` (#677):
/// the button of the window's title bar, under which it opens, and the window it can be detached to.
/// Where it is, and where the user keeps it, is the model's; this holds no copy of it.
@MainActor
public final class AsidePane {
  /// One opening of the aside: the views show it until another, or none, takes its place.
  public struct Opening: Equatable, Sendable {
    public let id: UUID
    public let sessionID: SessionID
    /// In a window of its own, rather than under the button.
    public let isDetached: Bool
    /// Whether the field takes the keyboard: not in a window that follows the selection.
    public let takesKeyboard: Bool
  }

  /// The button, as the Mac's toolbar has it.
  public struct Button: Equatable, Sendable {
    public let title: String
    /// Its name, or why the session has no aside.
    public let tooltip: String
    /// Said by a screen reader after the name; empty when there is nothing to say.
    public let spokenState: String
    /// Whether there is an aside: its icon is filled.
    public let exists: Bool
    /// It answered out of sight: a red dot.
    public let hasNewAnswer: Bool
    public let isEnabled: Bool
  }

  public let model: AppModel

  public init(model: AppModel) {
    self.model = model
  }

  private var presentation: AsidePresentation { model.asidePresentation }

  /// Called each time `opening` changes, once it has: the views open and close at once.
  public func onOpeningChanged(_ changed: @escaping @MainActor () -> Void) {
    presentation.changed = changed
  }

  public var opening: Opening? {
    presentation.active.map {
      Opening(
        id: $0.id, sessionID: $0.sessionID, isDetached: $0.placement == .panel,
        takesKeyboard: $0.activates)
    }
  }

  public var button: Button {
    let aside = model.selectedSessionID.flatMap { model.asides.existing($0) }
    let hasNewAnswer = aside?.hasUnseenAnswer == true
    return Button(
      title: Self.title,
      tooltip: model.selectedSession.flatMap { unavailable(for: $0) } ?? Self.title,
      spokenState: hasNewAnswer
        ? String(localized: "New answer", bundle: .target("VibeUI")) : "",
      exists: aside?.exists == true, hasNewAnswer: hasNewAnswer,
      isEnabled: model.canShowAside || presentation.isShown)
  }

  /// Why a session offers no aside; `nil` when it does.
  func unavailable(for session: WorkSession) -> String? {
    switch model.asides.availability(for: session) {
    case .offered: nil
    case .archived:
      String(localized: "An archived session has no asides.", bundle: .target("VibeUI"))
    case .unsupported:
      String(localized: "This session’s agent has no asides.", bundle: .target("VibeUI"))
    case .notStarted:
      String(localized: "An aside needs a conversation to ask about.", bundle: .target("VibeUI"))
    }
  }

  /// The button.
  public func toggle() { model.toggleAside() }
  /// The aside goes to a window of its own, and is kept there from now on.
  public func detach() { model.detachAside() }
  /// The window's button: back under the title bar's.
  public func attach() { model.attachAside() }
  /// Escape in the field.
  public func leave() { model.leaveAside() }

  /// The popover closed by itself: a click elsewhere, Escape. With the opening it showed: another
  /// one may be on screen already.
  public func popoverClosed(_ opening: Opening) { presentation.dismiss(opening.id) }

  /// The window closed by its own button.
  public func windowClosed(_ opening: Opening) { presentation.panelClosed(opening.id) }

  /// Whether the aside's window has the keyboard: the next session's takes it only then.
  public func windowIsActive(_ isActive: Bool) { presentation.isPanelKey = isActive }

  /// Escape in the aside's window gives the keyboard back to the application's, by `activate`.
  public func onLeaveWindow(_ activate: @escaping @MainActor () -> Void) {
    presentation.returnFromPanel = { MainActor.assumeIsolated { activate() } }
  }

  /// Asked about a passage while its window is already open: that window takes the keyboard.
  public func onFocusWindow(_ focus: @escaping @MainActor () -> Void) {
    presentation.focusPanel = { MainActor.assumeIsolated { focus() } }
  }

  /// Whether the press of the button is the click that just closed the popover.
  public func ignoresPress(when closed: @escaping @MainActor () -> Bool) {
    presentation.pressEndsClosingClick = { MainActor.assumeIsolated { closed() } }
  }

  /// The size the user keeps the aside at.
  public var size: (width: Double, height: Double) {
    let size = presentation.popoverSize
    return (Double(size.width), Double(size.height))
  }

  public func editing(for opening: Opening) -> AsideEditing {
    AsideEditing(pane: self, sessionID: opening.sessionID)
  }

  /// Whether the session's conversation offers to ask about what it says and what its agent asks.
  public func offersAside(_ id: SessionID?) -> Bool {
    id.flatMap { model.session(withID: $0) }.map { model.offersAside($0) } ?? false
  }

  // MARK: - Words

  public static var title: String { String(localized: "Aside", bundle: .target("VibeUI")) }
  public static var eraseTitle: String {
    String(localized: "Erase the Aside", bundle: .target("VibeUI"))
  }
  public static var detachTitle: String { NotesPane.detachTitle }
  public static var attachTitle: String { NotesPane.attachTitle }
  public static var emptyText: String {
    String(
      localized:
        "Ask what you need to decide. The aside knows the whole session, and nothing said here goes back to it.",
      bundle: .target("VibeConversationUI"))
  }
  public static var waitingTitle: String {
    String(localized: "The aside is answering", bundle: .target("VibeConversationUI"))
  }
  public static var retryTitle: String {
    String(localized: "Try Again", bundle: .target("VibeConversationUI"))
  }
  public static var removeQuoteTitle: String {
    String(localized: "Remove the Quote", bundle: .target("VibeConversationUI"))
  }
  public static var placeholder: String {
    String(localized: "Ask about this session…", bundle: .target("VibeConversationUI"))
  }
  public static var fieldLabel: String {
    String(localized: "Question to the aside", bundle: .target("VibeConversationUI"))
  }
  public static var stopTitle: String {
    String(localized: "Stop the Aside", bundle: .target("VibeConversationUI"))
  }
  public static var sendTitle: String {
    String(localized: "Send", bundle: .target("VibeConversationUI"))
  }
  /// Under what the agent asks: the request stays as it is.
  public static var requestTitle: String {
    String(localized: "Talk It Over in an Aside", bundle: .target("VibeConversationUI"))
  }
}

/// The aside of one session, for as long as a view shows it: its messages, written as a conversation
/// for the native view of one, and what is around them.
@MainActor
public final class AsideEditing {
  /// What is shown around the messages.
  public struct Contents: Equatable, Sendable {
    public struct Quote: Equatable, Sendable {
      /// « Replying to Claude Code · 14:32 ».
      public let title: String
      /// The passage on one line.
      public let excerpt: String
    }

    /// « Aside · Payment »: also the title of its window.
    public let title: String
    /// Nothing asked yet: `AsidePane.emptyText` is in the messages' place.
    public let isEmpty: Bool
    /// Asked, and nothing answered yet.
    public let isWaiting: Bool
    /// Why the last question has no whole answer.
    public let failure: String?
    public let quote: Quote?
    public let isAnswering: Bool
    public let canSend: Bool
    public let canErase: Bool
    /// Why nothing can be asked: in the field's place.
    public let unavailable: String?

    /// The button beside the field stops an answer, or sends.
    public var canPress: Bool { isAnswering || canSend }
  }

  public let sessionID: SessionID
  /// The messages, for a `ConversationReader`. No conversation of an agent: nothing in it can be
  /// bookmarked, run, read aloud or asked about.
  public let messages: ConversationModel
  private let pane: AsidePane
  /// The model's, looked up each time: it makes another once the session was archived.
  private var aside: AsideConversation { pane.model.asides.conversation(for: sessionID) }
  private var revision = 0
  private var isEnded = false

  init(pane: AsidePane, sessionID: SessionID) {
    self.pane = pane
    self.sessionID = sessionID
    messages = ConversationModel(sessionID: sessionID, measureUnits: { _ in [] })
    messages.agentName = agentName
    follow()
    aside.seen()
  }

  /// The conversation's name for its agent, which it has once the agents are known.
  private var agentName: String {
    let model = pane.model
    let known = model.conversations.existingModel(for: sessionID)?.agentName ?? ""
    guard known.isEmpty else { return known }
    return model.session(withID: sessionID)?.agent.flatMap { model.agentNames[$0.providerID] } ?? ""
  }

  /// The view is going away.
  public func end() { isEnded = true }

  private func follow() {
    guard !isEnded else { return }
    let (said, appearance) = withObservationTracking {
      (aside.messages, pane.model.conversations.appearance)
    } onChange: { [weak self] in
      Task { @MainActor in self?.follow() }
    }
    var shown = appearance
    shown.showsOverview = false
    if messages.appearance != shown { messages.appearance = shown }
    let entries = said.map(Self.entry)
    guard revision == 0 || entries != messages.latestSnapshot.entries else { return }
    revision += 1
    var snapshot = ConversationSnapshot(entries: entries, availability: .available)
    snapshot.revision = revision
    messages.apply(snapshot)
  }

  private static func entry(_ message: AsideConversation.Message) -> ConversationEntry {
    let id = message.id.uuidString
    switch message.author {
    case .user:
      let text =
        message.quote.map { ReplyQuote.compose($0, message: message.text) } ?? message.text
      return ConversationEntry(id: id, content: .userPrompt(text, attachments: []))
    case .agent: return ConversationEntry(id: id, content: .agentText(message.text))
    }
  }

  public var contents: Contents {
    let model = pane.model
    let name = model.sessionName(for: sessionID)
    return Contents(
      title: String(localized: "Aside · \(name)", bundle: .target("VibeUI")),
      isEmpty: aside.messages.isEmpty,
      isWaiting: aside.isAnswering && aside.messages.last?.author == .user,
      failure: aside.failure, quote: aside.quote.map(quote), isAnswering: aside.isAnswering,
      canSend: aside.canSend, canErase: aside.exists,
      unavailable: model.session(withID: sessionID).flatMap { pane.unavailable(for: $0) })
  }

  private func quote(_ quote: ReplyQuote) -> Contents.Quote {
    let whom: String
    switch quote.author {
    case .agent:
      whom = String(localized: "Replying to \(agentName)", bundle: .target("VibeConversationUI"))
    case .user:
      whom = String(
        localized: "Replying to your message", bundle: .target("VibeConversationUI"))
    }
    return Contents.Quote(
      title: [whom, quote.time].compactMap { $0 }.joined(separator: " · "),
      excerpt: quote.excerpt.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        .joined(separator: " "))
  }

  /// The theme chosen for the session, of which its aside has the colours.
  public var themeName: String? {
    pane.model.session(withID: sessionID).flatMap { pane.model.displayedConversationTheme(of: $0) }
  }

  /// Grows each time the field is to take the keyboard.
  public var focusRequest: Int { aside.focusRequest }

  /// What is typed, kept while the aside is out of sight.
  public var draft: String {
    get { aside.draft }
    set { if aside.draft != newValue { aside.draft = newValue } }
  }

  /// Return in the field.
  public func send() {
    guard contents.unavailable == nil else { return }
    aside.send()
  }

  /// The button beside the field.
  public func press() {
    if aside.isAnswering { aside.stop() } else { send() }
  }

  public func retry() {
    guard contents.unavailable == nil else { return }
    aside.retry()
  }

  /// Its agent stops, and nothing is kept.
  public func erase() { pane.model.asides.erase(sessionID) }
  public func removeQuote() { aside.quote = nil }
}
