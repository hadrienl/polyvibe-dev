import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The text of a session's notes, plain (#492, #498): what the native editors of Windows and Linux
/// show and write back. Positions are in UTF-16, as the model gives them.
@MainActor
package final class PlainNotesText: NotesText {
  package private(set) var string = ""
  /// Told when the model changes the text itself — read from disk, a ticket's line put in —, not
  /// when the editor does.
  var changedByModel: (() -> Void)?

  package init() {}

  /// A file another editor ended in CR LF is shown in line feeds, as GTK and XAML count one unit a
  /// line break; it is written so once the user edits it, not before.
  package func setString(_ string: String) {
    self.string = Self.normalized(string)
    changedByModel?()
  }

  package func insert(_ string: String, at location: Int) {
    var units = Array(self.string.utf16)
    units.insert(contentsOf: string.utf16, at: min(max(location, 0), units.count))
    self.string = String(decoding: units, as: UTF16.self)
    changedByModel?()
  }

  package func deleteCharacters(in range: NSRange) {
    var units = Array(string.utf16)
    let lower = min(max(range.location, 0), units.count)
    let upper = min(lower + max(range.length, 0), units.count)
    units.removeSubrange(lower..<upper)
    string = String(decoding: units, as: UTF16.self)
    changedByModel?()
  }

  static func normalized(_ string: String) -> String {
    // In UTF-8: as a `String`, "\r\n" is one character, and `contains("\r")` says no.
    guard string.utf8.contains(13) else { return string }
    return string.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
  }

  func edited(_ string: String) {
    self.string = string
  }
}

/// The session's notes on Windows and Linux (#498), from `NotesPresentation` and `NotesModel`: the
/// button over the session, under which they open, and the window they can be detached to. Where
/// they are, and where the user keeps them, is the model's; this holds no copy of it.
@MainActor
@Observable
public final class NotesPane {
  /// One opening of the notes: the views show it until another, or none, takes its place.
  public struct Opening: Equatable, Sendable {
    public let id: UUID
    public let sessionID: SessionID
    /// In a window of their own, rather than under the button.
    public let isDetached: Bool
    /// Whether the editor takes the keyboard: not in a window that follows the selection.
    public let takesKeyboard: Bool
  }

  /// The button: its words, and whether it does anything.
  public struct Button: Equatable, Sendable {
    public let title: String
    /// Whether there are notes: said to a screen reader, and by a mark after the title.
    public let spoken: String
    public let hasNotes: Bool
    public let isEnabled: Bool
  }

  public let model: AppModel
  /// Where the addresses are in a text: the platform's detector.
  private let findLinks: @MainActor (String) -> [Range<String.Index>]

  package init(
    model: AppModel, findLinks: @escaping @MainActor (String) -> [Range<String.Index>]
  ) {
    self.model = model
    self.findLinks = findLinks
  }

  private var presentation: NotesPresentation { model.notesPresentation }

  /// Called each time `opening` changes, once it has: the views open and close at once, as the
  /// Mac's panel controller does.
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
    let hasNotes = model.selectedSessionHasNotes
    let title = String(localized: "Session Notes", bundle: .module)
    let holds =
      hasNotes
      ? String(
        localized: "Contains notes", bundle: .module,
        comment: "Said of the toolbar's Notes button.")
      : String(
        localized: "Empty", bundle: .module,
        comment: "Said of a session's notes that hold nothing.")
    return Button(
      title: title, spoken: "\(title), \(holds)", hasNotes: hasNotes,
      isEnabled: model.canShowNotes || presentation.isShown)
  }

  /// The button.
  public func toggle() { model.toggleNotes() }
  /// The notes go to a window of their own, and are kept there from now on.
  public func detach() { model.detachNotes() }
  /// The window's button: back under the button.
  public func attach() { model.attachNotes() }
  /// Escape in the editor.
  public func leave() { model.leaveNotes() }

  /// The popover closed by itself: a click elsewhere, Escape. With the opening it showed: another
  /// one may be on screen already.
  public func popoverClosed(_ opening: Opening) {
    guard presentation.active?.id == opening.id else { return }
    model.notesPopoverDismissed()
  }

  /// The window closed by its own button.
  public func windowClosed(_ opening: Opening) { presentation.panelClosed(opening.id) }

  /// Whether the notes' window has the keyboard: the next session's takes it only then.
  public func windowIsActive(_ isActive: Bool) { presentation.isPanelKey = isActive }

  /// Escape in the notes' window gives the keyboard back to the application's, by `activate`.
  public func onLeaveWindow(_ activate: @escaping @MainActor () -> Void) {
    presentation.returnFromPanel = { MainActor.assumeIsolated { activate() } }
  }

  /// Whether the press of the button is the click that just closed the popover.
  public func ignoresPress(when closed: @escaping @MainActor () -> Bool) {
    presentation.pressEndsClosingClick = { MainActor.assumeIsolated { closed() } }
  }

  /// The size the user keeps the notes at.
  public var size: (width: Double, height: Double) {
    let size = presentation.popoverSize
    return (Double(size.width), Double(size.height))
  }

  public func editor(for opening: Opening) -> NotesEditing {
    NotesEditing(pane: self, sessionID: opening.sessionID, findLinks: findLinks)
  }

  public static var detachTitle: String {
    String(localized: "Detach to a Floating Window", bundle: .module)
  }

  public static var attachTitle: String {
    String(localized: "Reattach to the Toolbar", bundle: .module)
  }

  public static var linksTitle: String {
    String(
      localized: "Links", bundle: .module,
      comment: "Opens the list of the links found in a session’s notes.")
  }

  // MARK: - Quitting

  /// What is asked before quitting when some notes could not be written: the Mac's question.
  public struct UnsavedNotes: Equatable, Sendable {
    public let title: String
    public let message: String
    public let cancelTitle: String
    public let copyTitle: String
    public let quitTitle: String
    fileprivate let text: String
  }

  /// Writes every session's notes, bounded in time; what to ask when some are still not on disk.
  public func flushBeforeQuitting(deadline: Duration = .seconds(2)) async -> UnsavedNotes? {
    let unsaved = await model.notes.flushAll(deadline: deadline)
    guard !unsaved.isEmpty else { return nil }
    let names = unsaved.map { document in
      model.sessions.first { $0.id == document.sessionID }?.name
        ?? String(
          localized: "a session", bundle: .module,
          comment: "Stands for a session whose name is unknown.")
    }
    var reason = ""
    if case .failed(let error, _) = unsaved[0].state {
      reason = (error.errorDescription ?? "") + " "
    }
    return UnsavedNotes(
      title: names.count == 1
        ? String(
          localized: "The notes of “\(names[0])” couldn't be saved.", bundle: .module,
          comment: "A session's name.")
        : String(
          localized: "The notes of \(names.count) sessions couldn't be saved.", bundle: .module),
      message: reason
        + String(
          localized: "Copy them before quitting, or what was typed since the last save is lost.",
          bundle: .module),
      cancelTitle: String(localized: "Cancel", bundle: .module),
      copyTitle: String(localized: "Copy Notes and Quit", bundle: .module),
      quitTitle: String(localized: "Quit Anyway", bundle: .module),
      text: zip(names, unsaved).map { name, document in
        unsaved.count == 1 ? document.text : "\(name)\n\n\(document.text)"
      }.joined(separator: "\n\n———\n\n"))
  }

  public func copy(_ unsaved: UnsavedNotes) { model.notes.copy(unsaved.text) }
}

/// The notes of one session, for as long as an editor shows them: its text and where the cursor
/// was, what its header says, the links in it.
@MainActor
@Observable
public final class NotesEditing {
  public struct Link: Equatable, Sendable {
    /// In UTF-16.
    public let range: NSRange
    public let url: URL
  }

  /// What the header says of the notes.
  public struct Header: Equatable, Sendable {
    /// “Notes · Payment”: also the title of their window.
    public let title: String
    /// “Saved”, “Edited”…; empty when there is nothing to say.
    public let state: String
    public let help: String?
    public let spoken: String
    /// Said over the editor: the ticket titles being read, a write that failed, a file that could
    /// not be read.
    public let lines: [InspectorLine]
  }

  public let sessionID: SessionID
  private let document: NotesDocument
  private let pane: NotesPane
  private let findLinks: @MainActor (String) -> [Range<String.Index>]
  /// A write long enough to be noticed: otherwise every pause in the typing would flash a word.
  private var showsSaving = false
  @ObservationIgnored private var savingTask: Task<Void, Never>?
  @ObservationIgnored private var lastState: NotesSaveState
  @ObservationIgnored private var isEnded = false

  init(
    pane: NotesPane, sessionID: SessionID,
    findLinks: @escaping @MainActor (String) -> [Range<String.Index>]
  ) {
    self.pane = pane
    self.sessionID = sessionID
    self.findLinks = findLinks
    document = pane.model.notes.document(for: sessionID)
    lastState = document.state
    document.editor = self
    followState()
  }

  /// The editor is going away: what was typed is written.
  public func end() {
    isEnded = true
    savingTask?.cancel()
    if document.editor === self {
      document.editor = nil
      (document.content as? PlainNotesText)?.changedByModel = nil
    }
    Task { [document] in await document.save() }
  }

  /// A write that lasts is said, and a write that failed is announced, as on the Mac.
  private func followState() {
    guard !isEnded else { return }
    let state = withObservationTracking {
      document.state
    } onChange: { [weak self] in
      Task { @MainActor in self?.followState() }
    }
    guard state != lastState else { return }
    if let said = NotesStatePresentation.announcement(from: lastState, to: state) {
      Announcer.announce(said)
    }
    lastState = state
    savingTask?.cancel()
    if showsSaving { showsSaving = false }
    guard case .saving = state else { return }
    savingTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled, let self, case .saving = self.document.state else { return }
      self.showsSaving = true
    }
  }

  // MARK: - The text

  public var text: String { document.text }
  /// Not before the notes are read, nor over a file that could not be.
  public var isEditable: Bool { document.isLoaded }

  /// Where the cursor was, in UTF-16: coming back to the session finds it there.
  public var selection: NSRange {
    get { document.selection }
    set { document.selection = newValue }
  }

  /// Called when the text changes otherwise than by the editor: read from disk, or a ticket's line
  /// put in.
  public func onTextReplaced(_ replaced: @escaping @MainActor () -> Void) {
    (document.content as? PlainNotesText)?.changedByModel = {
      replaced()
      // The model moves the cursor after a line it put in above it: shown once it has.
      Task { @MainActor in replaced() }
    }
  }

  /// The text as the user just made it. Lines end as in the file, whatever was pasted.
  public func edited(_ text: String) {
    guard isEditable, let content = document.content as? PlainNotesText else { return }
    let normalized = PlainNotesText.normalized(text)
    guard normalized != content.string else { return }
    content.edited(normalized)
    document.didChange()
  }

  /// The editor lost the keyboard: what waits for its pause is written now.
  public func save() { Task { [document] in await document.save() } }

  public var accessibilityLabel: String {
    let name = pane.model.sessionName(for: sessionID)
    return String(
      localized: "Notes for \(name)", bundle: .module,
      comment: "What VoiceOver calls the notes editor: the session's name.")
  }

  public static var placeholder: String {
    String(
      localized: "Decisions, links, what to check next — saved automatically.", bundle: .module,
      comment: "The placeholder of empty notes.")
  }

  // MARK: - The links

  /// The links of the text, those a click in a note may open only.
  public func links() -> [Link] {
    let text = document.text
    return findLinks(text).compactMap { range in
      guard let url = URL(string: String(text[range])), NotesLinks.isAllowed(url) else {
        return nil
      }
      return Link(range: NSRange(range, in: text), url: url)
    }
  }

  public func open(_ link: Link) { pane.model.notes.openLink(link.url, in: sessionID) }

  // MARK: - The header

  public var header: Header {
    let state = NotesStatePresentation(state: document.state, showsSaving: showsSaving)
    let name = pane.model.sessionName(for: sessionID)
    return Header(
      title: String(
        localized: "Notes · \(name)", bundle: .module,
        comment: "The title of the notes' floating window: the session's name."),
      state: state.title.map { String(localized: $0) } ?? "",
      help: state.help, spoken: state.accessibilityLabel,
      lines: ticketLines + problemLines)
  }

  private var ticketLines: [InspectorLine] {
    let entries = (pane.model.ticketTitles.entries[sessionID] ?? [])
      .filter { TicketTitlesPresentation.isShown($0) }
    var lines = entries.map { InspectorLine.caption(TicketTitlesPresentation.sentence($0)) }
    if entries.contains(where: { TicketTitlesPresentation.canRetry($0) }) {
      lines.append(
        InspectorLine(
          .button(
            String(
              localized: "Try Again", bundle: .module, comment: "Reads the tickets' pages again."),
            .retryTickets)))
    }
    return lines
  }

  private var problemLines: [InspectorLine] {
    let copy = InspectorLine(
      .button(String(localized: "Copy Notes", bundle: .module), .copyNotes))
    switch document.state {
    case .failed(let error, _):
      let sentence = NotesStatePresentation.sentence(error)
      return [
        .caption(
          String(
            localized: "The notes could not be saved: \(sentence)", bundle: .module,
            comment: "Why the notes could not be saved."), tone: .warning),
        .caption(String(localized: "What you typed is kept until it is saved.", bundle: .module)),
        copy,
        InspectorLine(.button(String(localized: "Retry Now", bundle: .module), .retryNotes)),
      ]
    case .unreadable(let reason):
      var lines: [InspectorLine] = [
        InspectorLine(
          .heading(String(localized: "These notes could not be read", bundle: .module))),
        .caption(
          String(
            localized: "\(reason) The file is left untouched, so nothing in it is lost.",
            bundle: .module, comment: "Why the notes could not be read, a sentence.")),
      ]
      if pane.model.notes.fileURL(for: sessionID) != nil {
        lines.append(
          InspectorLine(
            .button(
              String(
                localized: "Show in Folder", bundle: .module,
                comment:
                  "Shows the file of a session’s notes in the system’s file manager: Explorer, Files."
              ), .revealNotes)))
      }
      // Read before it failed, typed since: the text is still in the editor, only not on disk.
      if !document.text.isEmpty { lines.append(copy) }
      return lines
    default:
      return []
    }
  }

  public func perform(_ command: InspectorCommand) {
    let notes = pane.model.notes
    switch command {
    case .copyNotes: notes.copy(document.text)
    case .retryNotes: save()
    case .revealNotes:
      if let url = notes.fileURL(for: sessionID) { notes.reveal(url) }
    case .retryTickets: pane.model.ticketTitles.retry(sessionID)
    case .toggle, .openUsagePage, .signIn, .cancelSignIn, .keepAccount: break
    }
  }
}
