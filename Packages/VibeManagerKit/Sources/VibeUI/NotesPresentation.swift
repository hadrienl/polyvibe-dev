import AppKit
import Observation
import VibeApplication
import VibeDomain

/// Where the session's notes are on screen (#578).
@MainActor
public final class NotesPresentation: SessionWidgetPresentation {
  init(layout: WorkspaceLayoutController, notes: NotesModel) {
    super.init(
      placement: { layout.notesPlacement }, keep: { layout.setNotesPlacement($0) },
      size: { layout.notesPopoverSize }, keepSize: { layout.setNotesPopoverSize($0) })
    // Every keystroke is written already; what waits for its pause is written now, so that
    // nothing stays Edited once the notes are out of sight.
    putAway = { [notes] id in Task { await notes.flush(id) } }
  }
}

extension AppModel {
  /// The toolbar's Notes button (#578). Without a session there are no notes to show.
  public var canShowNotes: Bool { selectedSession != nil && !isPresentingNewSession }

  /// Whether the session on screen has notes: what the button's icon says, a sheet with lines or
  /// an empty one.
  public var selectedSessionHasNotes: Bool {
    guard let id = selectedSessionID else { return false }
    return notes.hasNotes(for: id)
  }

  /// The toolbar's button.
  public func toggleNotes() {
    guard !notesPresentation.ignoresPress else { return }
    guard canShowNotes, let id = selectedSessionID else {
      notesPresentation.dismiss()
      return
    }
    notesPresentation.toggle(for: id)
  }

  /// Edit Notes: the editor opens where the user keeps it and takes the keyboard. Asked again while
  /// it holds the keyboard, the keyboard goes back to the session.
  public func focusNotes() {
    guard canShowNotes, let id = selectedSessionID else { return }
    let presentation = notesPresentation
    if presentation.active?.sessionID == id,
      presentation.isPopoverShown || presentation.isPanelKey
    {
      leaveNotes()
      return
    }
    presentation.show(for: id)
    notes.requestFocus()
  }

  /// Escape in the editor, or a second Edit Notes: the popover closes, the panel stays, and the
  /// session takes the keyboard back.
  public func leaveNotes() {
    leave(notesPresentation)
  }

  func leave(_ presentation: SessionWidgetPresentation) {
    if presentation.isPopoverShown { presentation.dismiss() }
    if presentation.isPanelKey { presentation.returnFromPanel?() }
    focusSession()
  }

  /// Detach to a Floating Window: the popover closes, the panel opens on the same session's notes,
  /// and the notes are kept there from now on.
  public func detachNotes() {
    guard let id = notesPresentation.active?.sessionID ?? selectedSessionID else { return }
    notesPresentation.show(for: id, placement: .panel)
    notes.requestFocus()
  }

  /// Reattach: the panel closes and the popover opens under the toolbar's button, from now on.
  public func attachNotes() {
    guard let id = selectedSessionID else { return }
    notesPresentation.show(for: id, placement: .popover)
    notes.requestFocus()
  }

  /// The popover dismissed by AppKit: a click elsewhere, or Escape outside the editor.
  public func notesPopoverDismissed() { notesPresentation.popoverClosed() }

  /// The panel closed by its own button or ⌘W.
  public func notesPanelClosed() { notesPresentation.panelClosed() }

  /// Another session on screen: the popover closes, the floating window follows.
  func widgetsSelectionChanged(to id: SessionID?) {
    for presentation in widgetPresentations { presentation.selectionChanged(to: id) }
  }

  var widgetPresentations: [SessionWidgetPresentation] {
    [notesPresentation, asidePresentation, devicesPresentation]
  }

  /// A popover under a toolbar button is no window to close: ⌘W puts it away, as Escape does.
  public var isWidgetPopoverShown: Bool { widgetPresentations.contains(where: \.isPopoverShown) }
  public func widgetPopoversDismissed() {
    for presentation in widgetPresentations { presentation.popoverClosed() }
  }
}
