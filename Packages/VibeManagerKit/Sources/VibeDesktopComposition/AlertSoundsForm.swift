import Foundation
import Observation
import VibeApplication
import VibeDomain
import VibePresentation

/// The settings' page of the alert sounds (#508) outside the Mac: `AlertSoundLibraryView` and
/// `AlertSoundPreviewPane` as rows, on the same model and in the Mac's words. The sounds of Windows
/// are chosen on the page of the notifications: dozens of rows would not fit here.
@MainActor
@Observable
public final class AlertSoundsForm {
  public let sounds: AlertSoundLibraryModel
  /// The system's panel to choose a sound's file, given by the window.
  @ObservationIgnored public var chooseFile: (@MainActor (_ title: String) async -> URL?)?
  /// The system's panel to say where a sound is written, under the name proposed; given by the
  /// window. Its answer is `nil` for a place where nothing can be, and does not come when the user
  /// gives up.
  @ObservationIgnored public var chooseDestination:
    (@MainActor (_ name: String, _ chosen: @escaping @MainActor (URL?) -> Void) -> Void)?
  /// The sound being renamed, and its name so far.
  private var renaming: (id: AlertSoundID, name: String)?

  init(sounds: AlertSoundLibraryModel) { self.sounds = sounds }

  /// The page came on screen: which agents can compose, and what is in the library now.
  public func opened() async {
    await sounds.refresh()
    await sounds.refreshOptions()
  }

  public var sections: [SettingsFormSection] {
    [problem, own, creation, shipped].compactMap { $0 }
  }

  private func text(_ resource: LocalizedStringResource) -> SettingsText { .localized(resource) }

  // MARK: - What went wrong

  private var problem: SettingsFormSection? {
    guard let problem = sounds.problem else { return nil }
    return SettingsFormSection(
      id: "problem", title: nil,
      rows: [
        SettingsRow(
          id: "problem", title: text(AlertSoundPresentation.message(for: problem)), tone: .warning,
          control: .text,
          buttons: [
            SettingsButton(
              id: "dismiss", title: text(LocalizedStringResource("OK", bundle: .target("VibeUI"))),
              perform: { [sounds] in sounds.dismissProblem() })
          ])
      ])
  }

  // MARK: - The user's own

  private var own: SettingsFormSection? {
    let rows = sounds.entries.flatMap(rows(of:)) + sounds.jobs.map(row(of:))
    guard !rows.isEmpty else { return nil }
    return SettingsFormSection(
      id: "own", title: text(LocalizedStringResource("My Sounds", bundle: .target("VibeUI"))),
      rows: rows)
  }

  private func rows(of entry: AlertSoundEntry) -> [SettingsRow] {
    if let renaming, renaming.id == entry.id { return [renameRow(entry)] }
    let id = entry.id
    let choice = AlertSoundChoice.custom(id)
    let isInUse = sounds.inUse == choice
    var buttons = listening(to: choice)
    if entry.recipe != nil, sounds.selectedEntry?.id != id {
      buttons.append(
        SettingsButton(
          id: "change", title: text(LocalizedStringResource("Change", bundle: .target("VibeUI"))),
          perform: { [sounds] in sounds.select(.sound(choice)) }))
    }
    buttons += [
      SettingsButton(
        id: "rename", title: text(LocalizedStringResource("Rename…", bundle: .target("VibeUI"))),
        perform: { [weak self] in self?.renaming = (id, entry.name) }),
      SettingsButton(
        id: "export", title: text(LocalizedStringResource("Export…", bundle: .target("VibeUI"))),
        perform: { [weak self] in self?.export(entry) }),
      SettingsButton(
        id: "delete", title: text(LocalizedStringResource("Delete…", bundle: .target("VibeUI"))),
        confirmation: SettingsConfirmation(
          title: text(
            LocalizedStringResource(
              "Delete “\(DisplaySafeText.visible(entry.name))”?", bundle: .target("VibeUI"))),
          message: isInUse
            ? text(
              LocalizedStringResource(
                "It is the alert sound: the system's default will play instead. It cannot be recovered.",
                bundle: .target("VibeUI")))
            : text(
              LocalizedStringResource(
                "It cannot be recovered. Export it first to keep it.", bundle: .target("VibeUI"))),
          confirm: text(LocalizedStringResource("Delete", bundle: .target("VibeUI")))),
        perform: { [sounds] in Task { await sounds.remove(id) } }),
    ]
    let row = SettingsRow(
      id: "sound-\(choice.rawValue)", title: .verbatim(DisplaySafeText.visible(entry.name)),
      detail: .verbatim(
        AlertSoundPresentation.origin(of: choice, in: sounds) + " · "
          + AlertSoundPresentation.duration(entry.duration, locale: .interface)),
      control: .text, buttons: buttons)
    guard entry.recipe != nil, sounds.selectedEntry?.id == id else { return [row] }
    return [row] + changeRows(entry)
  }

  /// "Play" and "Use This Sound", which any sound has.
  private func listening(to choice: AlertSoundChoice) -> [SettingsButton] {
    let isInUse = sounds.inUse == choice
    return [
      SettingsButton(
        id: "play",
        title: text(
          LocalizedStringResource(
            "Play “\(SettingsRow.fitted(AlertSoundPresentation.name(of: choice, in: sounds)))”",
            bundle: .target("VibeUI"))),
        perform: { [sounds] in sounds.play(choice) }),
      SettingsButton(
        id: "use",
        title: isInUse
          ? text(LocalizedStringResource("In Use", bundle: .target("VibeUI")))
          : text(LocalizedStringResource("Use This Sound", bundle: .target("VibeUI"))),
        isEnabled: !isInUse, perform: { [sounds] in sounds.use(choice) }),
    ]
  }

  /// The name typed for this sound, not for another one renamed just before.
  private func newName(of entry: AlertSoundEntry) -> String {
    renaming.flatMap { $0.id == entry.id ? $0.name : nil } ?? entry.name
  }

  private func renameRow(_ entry: AlertSoundEntry) -> SettingsRow {
    let name = newName(of: entry)
    return SettingsRow(
      id: "rename", title: text(LocalizedStringResource("Name", bundle: .target("VibeUI"))),
      detail: text(
        LocalizedStringResource(
          "\(AlertSoundRules.maximumNameLength) characters at most.", bundle: .target("VibeUI"))),
      control: .field(
        text: name, get: { [weak self] in self?.newName(of: entry) ?? entry.name },
        set: { [weak self] in self?.renaming = (entry.id, $0) }),
      buttons: [
        SettingsButton(
          id: "save", title: text(LocalizedStringResource("Rename", bundle: .target("VibeUI"))),
          isEnabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          perform: { [weak self] in
            // Read when it is pressed: the field may have changed since the row was drawn.
            guard let self, let renaming = self.renaming else { return }
            self.renaming = nil
            Task { await self.sounds.rename(renaming.id, to: renaming.name) }
          }),
        SettingsButton(
          id: "cancel", title: text(LocalizedStringResource("Cancel", bundle: .target("VibeUI"))),
          perform: { [weak self] in self?.renaming = nil }),
      ])
  }

  /// A composed sound selected: the change asked of its agent, and the versions of this run.
  private func changeRows(_ entry: AlertSoundEntry) -> [SettingsRow] {
    let sounds = sounds
    var rows = [
      SettingsRow(
        id: "change-text",
        title: text(LocalizedStringResource("What should change?", bundle: .target("VibeUI"))),
        isEnabled: sounds.isIdle,
        control: .editor(
          text: sounds.change, get: { sounds.change }, set: { sounds.change = $0 }),
        buttons: [
          SettingsButton(
            id: "apply",
            title: selectedAgent.map {
              text(LocalizedStringResource("Change with \($0)", bundle: .target("VibeUI")))
            } ?? text(LocalizedStringResource("Change", bundle: .target("VibeUI"))),
            isEnabled: sounds.canChange, perform: { sounds.generateChange() })
        ])
    ]
    let versions = sounds.versions[entry.id] ?? []
    guard versions.count > 1 else { return rows }
    rows += versions.enumerated().map { index, version in
      let isCurrent = sounds.currentVersion[entry.id] == version.id
      return SettingsRow(
        id: "version-\(index)",
        title: text(LocalizedStringResource("Versions", bundle: .target("VibeUI"))),
        detail: .verbatim("\(index + 1) · " + DisplaySafeText.visible(version.request)),
        control: .text,
        buttons: [
          SettingsButton(
            id: "play",
            title: text(LocalizedStringResource("Play this version", bundle: .target("VibeUI"))),
            perform: { sounds.play(version) }),
          SettingsButton(
            id: "restore",
            title: isCurrent
              ? text(LocalizedStringResource("current", bundle: .target("VibeUI")))
              : text(LocalizedStringResource("Put Back", bundle: .target("VibeUI"))),
            isEnabled: !isCurrent && sounds.isIdle,
            perform: { Task { await sounds.restore(version, of: entry.id) } }),
        ])
    }
    return rows
  }

  private var selectedAgent: String? {
    sounds.options.first { $0.id == sounds.selectedProvider }?.descriptor.displayName
  }

  /// A composition under way, or one that failed.
  private func row(of job: AlertSoundLibraryModel.Job) -> SettingsRow {
    let sounds = sounds
    let request = SettingsText.verbatim(DisplaySafeText.visible(job.request))
    switch job.phase {
    case .running:
      return SettingsRow(
        id: "job-\(job.id)",
        title: text(AlertSoundPresentation.startAnnouncement(of: job, in: sounds)),
        detail: request, control: .text,
        buttons: [
          SettingsButton(
            id: "cancel", title: text(LocalizedStringResource("Cancel", bundle: .target("VibeUI"))),
            perform: { sounds.cancel() })
        ])
    case .failed(let error, _):
      return SettingsRow(
        id: "job-\(job.id)", title: text(AlertSoundPresentation.message(for: .generation(error))),
        detail: request, tone: .warning, control: .text,
        buttons: [
          SettingsButton(
            id: "retry",
            title: text(LocalizedStringResource("Try Again", bundle: .target("VibeUI"))),
            isEnabled: sounds.isIdle, perform: { sounds.retry(job.id) }),
          SettingsButton(
            id: "remove", title: text(LocalizedStringResource("Remove", bundle: .target("VibeUI"))),
            perform: { sounds.dismiss(job.id) }),
        ])
    }
  }

  // MARK: - Making one

  private var creation: SettingsFormSection {
    let sounds = sounds
    let isFull = sounds.entries.count >= AlertSoundRules.maximumCount
    let isOpen = !isFull && sounds.isIdle
    var rows: [SettingsRow] = []
    if isFull {
      rows.append(
        SettingsRow(
          id: "full", title: text(AlertSoundPresentation.message(for: .limitReached)),
          control: .text))
    } else if !sounds.isIdle {
      rows.append(
        SettingsRow(
          id: "busy",
          title: text(
            LocalizedStringResource(
              "One sound at a time: wait for the one being made.", bundle: .target("VibeUI"))),
          control: .text))
    }
    rows.append(
      SettingsRow(
        id: "description",
        title: text(LocalizedStringResource("Description", bundle: .target("VibeUI"))),
        detail: text(
          LocalizedStringResource(
            "A soft little chime, two rising notes… The agent writes the notes; Polyvibe plays them.",
            bundle: .target("VibeUI"))),
        isEnabled: isOpen,
        control: .editor(
          text: sounds.description, get: { sounds.description },
          set: { sounds.description = $0 })))
    if sounds.options.isEmpty {
      rows.append(
        SettingsRow(
          id: "no-agent",
          title: text(
            LocalizedStringResource(
              "No agent can compose a sound now.", bundle: .target("VibeUI"))),
          control: .text))
    } else {
      rows.append(
        SettingsRow(
          id: "agent",
          title: text(LocalizedStringResource("Composed by", bundle: .target("VibeUI"))),
          detail: text(
            LocalizedStringResource(
              "The generation uses the account and the quota of this agent.",
              bundle: .target("VibeUI"))),
          isEnabled: isOpen,
          control: .choice(
            selection: sounds.selectedProvider?.rawValue ?? "",
            options: sounds.options.map {
              SettingsOption(id: $0.id.rawValue, title: .verbatim($0.descriptor.displayName))
            }, set: { sounds.selectedProvider = AgentProviderID($0) })))
    }
    rows.append(
      SettingsRow(
        id: "make", title: .verbatim(""), control: .text,
        buttons: [
          SettingsButton(
            id: "generate",
            title: text(LocalizedStringResource("Generate", bundle: .target("VibeUI"))),
            isEnabled: isOpen && sounds.canGenerate, perform: { sounds.generate() }),
          SettingsButton(
            id: "import",
            title: sounds.isImporting
              ? text(LocalizedStringResource("Reading the file…", bundle: .target("VibeUI")))
              : text(LocalizedStringResource("Import a File…", bundle: .target("VibeUI"))),
            isEnabled: isOpen, perform: { [weak self] in self?.importFile() }),
        ]))
    return SettingsFormSection(
      id: "create",
      title: text(LocalizedStringResource("Create a Sound", bundle: .target("VibeUI"))), rows: rows)
  }

  private func importFile() {
    guard let chooseFile else { return }
    Task { [sounds] in
      let title = String(localized: "Import a File…", bundle: .target("VibeUI"))
      if let url = await chooseFile(title) { await sounds.importFile(url) }
    }
  }

  private func export(_ entry: AlertSoundEntry) {
    chooseDestination?(AlertSoundLibraryModel.exportFileName(entry.name)) { [sounds] url in
      Task { await sounds.export(entry.id, to: url) }
    }
  }

  // MARK: - Those shipped

  private var shipped: SettingsFormSection {
    let choices =
      [AlertSoundChoice.systemDefault] + BundledAlertSound.allCases.map { .bundled($0.rawValue) }
    return SettingsFormSection(
      id: "shipped", title: .verbatim("Polyvibe"),
      rows: choices.map { choice in
        SettingsRow(
          id: "sound-\(choice.rawValue)",
          title: .verbatim(AlertSoundPresentation.name(of: choice, in: sounds)),
          detail: .verbatim(AlertSoundPresentation.origin(of: choice, in: sounds)), control: .text,
          buttons: listening(to: choice))
      })
  }
}
