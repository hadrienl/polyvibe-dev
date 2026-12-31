import Foundation
import Observation
import VibeApplication
import VibeDomain
import VibePresentation

/// What the Mac shows in a sheet or a popover about one session, written as rows over the session
/// on Windows and Linux (#494): the summary a restart would send, its icon, its conversation theme.
/// The model holds what is open; the same calls answer it.
@MainActor
@Observable
public final class SessionStages {
  private let model: AppModel
  /// The summary as edited, for the restart it was edited for.
  private var edited: (pending: AppModel.PendingRestart, text: String)?

  public init(model: AppModel) {
    self.model = model
  }

  public var sections: [SettingsFormSection] {
    [approval, restart, appearance, theme].compactMap { $0 }
  }

  /// Another session than the one edited is `selected`, or the application quits: what was chosen is kept, as by the
  /// Mac's popovers when they close any way but Escape.
  public func keepChoices(selecting selected: SessionID? = nil) {
    if model.appearanceEditor.map({ $0.sessionID != selected }) ?? false {
      model.endAppearanceEditing()
    }
    if model.themeEditing.map({ $0.editing.sessionID != selected }) ?? false {
      model.endThemeEditing()
    }
  }

  private func name(of id: SessionID) -> String {
    model.sessions.first { $0.id == id }?.name ?? ""
  }

  // MARK: - Approval mode

  /// The session shown is still in Auto, which is no longer the mode chosen (#915): said over it,
  /// whether its conversation or its terminal is on screen.
  private var approval: SettingsFormSection? {
    // Under a new session's draft, the one selected is not on screen.
    guard !model.isPresentingNewSession, let id = model.selectedSessionID,
      let notice = model.approvalNotice(for: id)
    else { return nil }
    let model = model
    // The session is in the names: two of them would compare equal, and the buttons of the one
    // left would stay on screen and act on it.
    let name = id.rawValue.uuidString
    var buttons: [SettingsButton] = []
    if notice.canRestart, !notice.isPending {
      buttons.append(
        SettingsButton(
          id: "restart-approval-\(name)", title: .verbatim(StageWording.restart),
          perform: { model.restartForApproval(id) }))
    }
    buttons.append(
      SettingsButton(
        id: "close-approval-\(name)", title: .verbatim(StageWording.close),
        perform: { model.closeApprovalNotice(id) }))
    return SettingsFormSection(
      id: "approval-\(name)", title: nil,
      rows: [
        SettingsRow(
          id: "approval-notice-\(name)", title: .verbatim(notice.title),
          detail: notice.pendingDetail.map { .verbatim($0) }, tone: .warning, control: .text,
          buttons: buttons)
      ])
  }

  // MARK: - Restart

  /// The summary as it is now: edited, or as the restart came with it.
  private func summary(of pending: AppModel.PendingRestart) -> String {
    edited.flatMap { $0.pending == pending ? $0.text : nil } ?? pending.briefText
  }

  private var restart: SettingsFormSection? {
    guard let pending = model.pendingRestart else { return nil }
    let model = model
    let text = summary(of: pending)
    var rows = [
      SettingsRow(
        id: "explanation", title: .verbatim(StageWording.explanation(of: pending)), control: .text)
    ]
    if pending.carriesContext {
      let shortened = pending.isTruncated ? StageWording.shortened : nil
      let notes = [shortened, pending.leftOutNotes].compactMap { $0 }
      rows.append(
        SettingsRow(
          id: "summary", title: .verbatim(StageWording.summary),
          detail: notes.isEmpty ? nil : .verbatim(notes.joined(separator: " ")),
          control: .editor(
            text: text, get: { [weak self] in self?.summary(of: pending) ?? "" },
            set: { [weak self] in self?.edited = (pending, $0) })))
    }
    rows.append(
      SettingsRow(
        id: "answers", title: .verbatim(""), control: .text,
        buttons: [
          SettingsButton(
            id: "restart", title: .verbatim(StageWording.restart),
            perform: { [weak self] in
              // Read when it is pressed: the field may have changed since the row was drawn.
              let text = self?.summary(of: pending) ?? text
              self?.edited = nil
              Task { await model.confirmRestart(text) }
            }),
          SettingsButton(
            id: "cancel", title: .verbatim(StageWording.cancel),
            perform: { [weak self] in
              self?.edited = nil
              model.cancelRestart()
            }),
        ]))
    return SettingsFormSection(
      id: "restart", title: .verbatim(StageWording.restartTitle(pending.sessionName)), rows: rows)
  }

  // MARK: - Icon

  /// The badge's colour, and the project's icon. The Mac's symbols are its own: elsewhere the
  /// badge shows the first letter of the name, and a symbol chosen on a Mac is kept.
  private var appearance: SettingsFormSection? {
    guard let editor = model.appearanceEditor else { return nil }
    let model = model
    let current = editor.current
    // The colour it had stays offered while the panel is open, whatever is tried: a list that got
    // shorter under GTK's picker would be read as another choice.
    let palette = model.appearancePalette.offered
    let selected = SessionAppearancePalette.normalizedHex(current.colorHex) ?? current.colorHex
    var swatches = palette.swatchChoices(keeping: editor.original.colorHex)
    if !swatches.contains(where: { $0.hex == selected }) {
      swatches += palette.swatchChoices(keeping: selected).filter { $0.hex == selected }
    }
    // Read again by each button: the rows compare equal when Change Icon is chosen a second time,
    // and those on screen keep the actions they were made with.
    var rows = [
      SettingsRow(
        id: "badge", title: .verbatim(name(of: editor.sessionID)),
        control: .swatch(hex: current.colorHex)),
      SettingsRow(
        id: "color", title: .verbatim(StageWording.color),
        control: .choice(
          selection: editor.usesProjectIcon ? "" : selected,
          options: swatches.map {
            SettingsOption(id: $0.hex, title: .verbatim($0.displayName ?? $0.hex))
          }, set: { model.appearanceEditor?.pickColor($0) })),
    ]
    if editor.projectIconID != nil {
      rows.append(
        SettingsRow(
          id: "project-icon", title: .verbatim(StageWording.projectIcon),
          control: .toggle(
            isOn: editor.usesProjectIcon,
            set: { isOn in
              guard let editor = model.appearanceEditor else { return }
              isOn ? editor.useProjectIcon() : editor.pickColor(editor.current.colorHex)
            })))
    }
    rows.append(
      SettingsRow(
        id: "answers", title: .verbatim(""), control: .text,
        buttons: [
          SettingsButton(
            id: "done", title: .verbatim(StageWording.done),
            perform: { model.endAppearanceEditing() }),
          SettingsButton(
            id: "revert", title: .verbatim(StageWording.revertIcon),
            isEnabled: editor.defaultAppearance != nil && !editor.isDefault,
            perform: { model.appearanceEditor?.revertToDefault() }),
          SettingsButton(
            id: "cancel", title: .verbatim(StageWording.cancel),
            perform: { model.cancelAppearanceEditing() }),
        ]))
    return SettingsFormSection(
      id: "appearance", title: .verbatim(StageWording.appearance), rows: rows)
  }

  // MARK: - Conversation theme

  private var theme: SettingsFormSection? {
    guard let editing = model.themeEditing else { return nil }
    let model = model
    let themes = model.conversations.themes
    var options = [SettingsOption(id: "", title: .verbatim(StageWording.followsSettings))]
    options += themes.offered.map {
      SettingsOption(id: $0.id, title: SettingsForm.themeName($0))
    }
    if let current = editing.current, !options.contains(where: { $0.id == current }) {
      options.append(SettingsOption(id: current, title: .verbatim(StageWording.themeNotFound)))
    }
    let caption =
      if let current = editing.current {
        themes.theme(current) == nil ? StageWording.themeGone : StageWording.themeApplies
      } else {
        StageWording.themeFollows
      }
    return SettingsFormSection(
      id: "theme", title: .verbatim(StageWording.theme),
      rows: [
        SettingsRow(
          id: "theme", title: .verbatim(name(of: editing.editing.sessionID)),
          detail: .verbatim(caption),
          control: .choice(
            selection: editing.current ?? "", options: options,
            set: { model.previewTheme($0.isEmpty ? nil : $0) })),
        SettingsRow(
          id: "answers", title: .verbatim(""), control: .text,
          buttons: [
            SettingsButton(
              id: "done", title: .verbatim(StageWording.done),
              perform: { model.endThemeEditing() }),
            SettingsButton(
              id: "cancel", title: .verbatim(StageWording.cancel),
              perform: { model.cancelThemeEditing() }),
          ]),
      ])
  }
}

/// The Mac's own words, from the catalog its sheets and popovers say them from.
private enum StageWording {
  static func restartTitle(_ name: String) -> String {
    String(localized: "Restart “\(name)” in a new process?", bundle: .target("VibeUI"))
  }
  static func explanation(of pending: AppModel.PendingRestart) -> String {
    pending.carriesContext
      ? String(
        localized: """
          \(pending.explanation) A new process will be started instead, and given this summary of \
          what the session carries. You can edit it before it is sent.
          """, bundle: .target("VibeUI"))
      : String(
        localized: """
          \(pending.explanation) This agent takes no initial prompt either, so the new process \
          starts without any summary of the session.
          """, bundle: .target("VibeUI"))
  }
  static var summary: String {
    String(localized: "Summary sent to the agent", bundle: .target("VibeUI"))
  }
  static var shortened: String {
    String(
      localized: "This summary was shortened to fit what the agent accepts.",
      bundle: .target("VibeUI"))
  }
  static var restart: String { String(localized: "Restart", bundle: .target("VibeUI")) }
  static var close: String {
    String(localized: "Close", bundle: .target("VibeConversationUI"))
  }
  static var cancel: String { String(localized: "Cancel", bundle: .target("VibeUI")) }
  static var done: String {
    String(localized: "Done", bundle: .target("VibeUI"))
  }
  static var appearance: String { String(localized: "Appearance", bundle: .target("VibeUI")) }
  static var color: String { String(localized: "Colour", bundle: .target("VibeUI")) }
  static var projectIcon: String {
    String(localized: "Project icon", bundle: .target("VibeUI"))
  }
  static var revertIcon: String {
    String(localized: "Revert to Default Icon", bundle: .target("VibeUI"))
  }
  static var theme: String {
    String(localized: "Conversation Theme", bundle: .target("VibeUI"))
  }
  static var followsSettings: String {
    String(localized: "Follow Settings", bundle: .target("VibeUI"))
  }
  static var themeNotFound: String {
    String(localized: "Theme Not Found", bundle: .target("VibeUI"))
  }
  static var themeFollows: String {
    String(
      localized: "Follows Settings › Conversation, in light and dark mode.",
      bundle: .target("VibeUI"))
  }
  static var themeGone: String {
    String(
      localized:
        "This theme was deleted or can no longer be read: the conversation follows the settings.",
      bundle: .target("VibeUI"))
  }
  static var themeApplies: String {
    String(
      localized: "This theme applies as it is, in light and dark mode.", bundle: .target("VibeUI"))
  }
}
