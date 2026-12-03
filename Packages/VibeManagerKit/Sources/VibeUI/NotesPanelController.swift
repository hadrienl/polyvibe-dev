import AppKit
import SwiftUI
import VibeDomain

/// The notes' popover and floating window (#578).
@MainActor
public final class NotesPanelController: SessionWidgetPanelController {
  public init(model: AppModel, frameName: String = "VibeNotesPanel") {
    super.init(
      model: model, presentation: model.notesPresentation, identifier: "notes",
      frameName: frameName)
  }

  override func popoverContent(for session: WorkSession) -> AnyView {
    AnyView(NotesPopoverContent(model: model, session: session))
  }

  override func panelContent(
    for session: WorkSession, retitle: @escaping (String) -> Void
  ) -> AnyView {
    AnyView(NotesPanelContent(model: model, session: session, retitle: retitle))
  }

  override var reattachButton: AnyView {
    AnyView(
      SessionWidgetReattachButton(identifier: "notes-reattach") { [model] in model.attachNotes() })
  }

  override func title(of name: String) -> String { Self.title(of: name) }
  override var isOffered: Bool { model.canShowNotes }
  override func detach() { model.detachNotes() }

  static func title(of name: String) -> String {
    String(
      localized: "Notes · \(name)", bundle: .module,
      comment: "The title of the notes' floating window: the session's name.")
  }
}
