import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The page of the avatars on Windows and Linux (#510): what its window shows of the library, and
/// what its buttons do. The Mac's view (#154) holds the same state itself.
///
/// Held as long as the application: the library's generations go on with the window closed.
@MainActor
@Observable
public final class AvatarPagePresentation<Image: Equatable> {
  public typealias Form = AvatarPageForm<Image>
  public typealias Library = AvatarLibraryModel<Image>

  /// What loses something, and so is asked first.
  private enum Asked: Equatable {
    case delete(AvatarID)
    /// A generation whose result was not written: what was drawn is lost.
    case removeUnsaved(UUID)
    case redrawAll(AvatarID)
    /// The description of a failed generation, in place of the one being written.
    case replaceDescription(UUID)
  }

  public let library: Library
  private var isCreating = false
  private var renaming: AvatarID?
  private var asked: (id: UUID, what: Asked)?
  private var descriptionRevision = 0
  private var now = Date()

  public init(library: Library) {
    self.library = library
  }

  // MARK: - Life

  /// The page is shown: the library is read again, with its faces and the agents that can draw.
  public func appear() {
    library.showThumbnails()
    Task {
      await library.refresh()
      await library.refreshOptions()
    }
  }

  /// A second passed: how long a generation has taken.
  public func tick() {
    if library.work != nil { now = Date() }
  }

  /// The description as it is typed.
  public func describe(_ text: String) {
    if library.description != text { library.description = text }
  }

  public func selectAgent(_ id: String) {
    library.selectedProvider = library.options.first { $0.id.rawValue == id }?.id
  }

  public func setUsesKeptDraft(_ uses: Bool) {
    library.usesKeptDraft = uses
  }

  // MARK: - Commands

  public func perform(_ command: AvatarPageCommand) {
    switch command {
    case .showAvatar(let id):
      renaming = nil
      library.choose(.avatar(id))
    case .showJob(let id):
      renaming = nil
      library.choose(.job(id))
    case .toggleCreation: isCreating.toggle()
    case .generate:
      guard library.canGenerate else { return }
      now = Date()
      library.generate()
      isCreating = false
      descriptionRevision += 1
    case .use(let id): Task { await library.use(id) }
    case .rename(let id): if library.canRename(id) { renaming = id }
    case .duplicate(let id): Task { await library.duplicate(id) }
    case .delete(let id): ask(.delete(id))
    case .complete(let id): Task { await library.completeDraft(of: id) }
    case .keep(let id): Task { await library.keep(id) }
    case .redrawAll(let id): ask(.redrawAll(id))
    case .redraw(let expression):
      now = Date()
      library.regenerate(expression)
    case .cancelGeneration: library.cancel()
    case .retry(let id):
      now = Date()
      library.retry(id)
    case .saveAgain(let id): Task { await library.retrySaving(id) }
    case .removeJob(let id):
      if case .unsaved = library.job(id)?.phase {
        ask(.removeUnsaved(id))
      } else {
        Task { await library.dismiss(id) }
      }
    case .reviseDescription(let id):
      guard let job = library.job(id) else { return }
      if AvatarLibraryPresentation.replacesDescription(library.description, with: job.description) {
        ask(.replaceDescription(id))
      } else {
        Task { await takeDescription(of: id) }
      }
    // The window asks the system first.
    case .importArchive, .export: break
    }
  }

  private func ask(_ what: Asked) {
    asked = (UUID(), what)
  }

  /// The answer to the question asked.
  public func answer(_ confirmed: Bool) {
    guard let what = asked?.what else { return }
    asked = nil
    guard confirmed else { return }
    switch what {
    case .delete(let id): Task { await library.remove(id) }
    case .removeUnsaved(let id): Task { await library.dismiss(id) }
    case .redrawAll(let id):
      now = Date()
      library.regenerateAll(id)
    case .replaceDescription(let id): Task { await takeDescription(of: id) }
    }
  }

  private func takeDescription(of id: UUID) async {
    await library.reviseDescription(of: id)
    isCreating = true
    descriptionRevision += 1
  }

  /// The name typed for the avatar being renamed; `nil` leaves it as it is.
  public func rename(to name: String?) {
    guard let id = renaming else { return }
    renaming = nil
    if let name, AvatarLibraryRules.name(name) != nil {
      Task { await library.rename(id, to: name) }
    }
  }

  // MARK: - Archives

  /// The archive the user chose. Refused unread when the library is full.
  public func importArchive(at url: URL) async {
    guard library.canCreate else {
      await library.importArchive(Data())
      return
    }
    switch ChosenArchive.contents(of: url) {
    case .success(let data):
      await library.importArchive(data)
      // Imported: the card folds up, its work done.
      if library.problem == nil { isCreating = false }
    case .failure(.tooLarge): library.reject(.archiveTooLarge)
    case .failure(.unreadable): library.reject(.archiveUnreadable)
    }
  }

  /// The name an archive is given, in a form every system accepts.
  public func archiveName(_ id: AvatarID) -> String {
    let forbidden = CharacterSet(charactersIn: "<>\"|?*").union(.controlCharacters)
    let name = library.exportFileName(id).components(separatedBy: forbidden).joined(separator: "-")
    return name + ".zip"
  }

  /// Writes the archive of an avatar where the user chose.
  public func export(_ id: AvatarID, includingDescription: Bool, to url: URL) async {
    guard let data = await library.exportArchive(id, includingDescription: includingDescription)
    else { return }
    do {
      try await Task.detached { try FileReplacement.write(data, to: url) }.value
    } catch {
      library.exportFailed()
    }
  }

  // MARK: - What it shows

  public var form: Form {
    Form(
      summary: AvatarPageWording.summary(
        count: library.entries.count, byteCount: library.entries.reduce(0) { $0 + $1.byteCount }),
      rows: library.entries.map(avatarRow)
        + AvatarLibraryPresentation.listedJobs(library.jobs).map(jobRow),
      isImporting: library.isImporting, creation: creation, preview: preview,
      // Only of the avatar on screen: another may have been selected meanwhile.
      renaming: renaming.flatMap { library.selection == .avatar($0) ? $0 : nil },
      question: question, descriptionRevision: descriptionRevision)
  }

  private func avatarRow(_ entry: AvatarLibraryEntry) -> Form.Row {
    let redrawing = library.work.flatMap { $0.avatar == entry.id ? $0 : nil }
    return Form.Row(
      id: .showAvatar(entry.id), name: name(of: entry),
      detail: redrawing.map(progress) ?? origin(of: entry), badges: badges(of: entry),
      image: library.thumbnails[entry.id], isSelected: library.selection == .avatar(entry.id))
  }

  private func jobRow(_ job: Library.Job) -> Form.Row {
    let detail =
      switch job.phase {
      case .running, .writing: progress(of: job)
      case .failed(_, let at): AvatarPageWording.failed(at: Self.time(at))
      case .unsaved: AvatarPageWording.notWritten
      }
    return Form.Row(
      id: .showJob(job.id), name: name(of: job), detail: detail,
      badges: [job.isUnderWay ? AvatarPageWording.underWay : AvatarPageWording.failed],
      image: nil, isSelected: library.selection == .job(job.id))
  }

  private var creation: Form.Creation {
    let unavailable: String? =
      if library.work != nil {
        AvatarPageWording.availableAfterGeneration
      } else if library.isImporting {
        AvatarPageWording.availableAfterImport
      } else if !library.canCreate {
        String(localized: AvatarPresentation.message(for: .limitReached))
      } else {
        nil
      }
    return Form.Creation(
      detail: unavailable ?? AvatarPageWording.describeOrImport, isEnabled: unavailable == nil,
      isOpen: isCreating && unavailable == nil,
      agents: library.options.map { option in
        let name = option.descriptor.displayName
        return Form.Agent(
          id: option.id.rawValue,
          title: option.unavailability.map {
            AvatarPageWording.agent(
              name, cannotDraw: String(localized: AvatarPresentation.reason($0)))
          } ?? name,
          isEnabled: option.unavailability == nil)
      },
      selectedAgent: library.selectedProvider?.rawValue, canGenerate: library.canGenerate)
  }

  private var question: Form.Question? {
    guard let asked else { return nil }
    switch asked.what {
    case .delete(let id):
      guard let entry = library.entry(id) else { return nil }
      let name = name(of: entry)
      return Form.Question(
        id: asked.id,
        title: entry.isDraft ? AvatarPageWording.discards(name) : AvatarPageWording.deletes(name),
        message: entry.isDraft
          ? AvatarPageWording.drawingLost
          : id == library.inUse ? AvatarPageWording.panelGoesBack : AvatarPageWording.notRecovered,
        confirm: entry.isDraft ? AvatarPageWording.discard : AvatarPageWording.delete)
    case .removeUnsaved:
      return Form.Question(
        id: asked.id, title: AvatarPageWording.removes, message: AvatarPageWording.drawingLost,
        confirm: AvatarPageWording.remove)
    case .redrawAll:
      return Form.Question(
        id: asked.id, title: AvatarPageWording.drawsAllAgain,
        message: AvatarPageWording.drawingReplaced, confirm: AvatarPageWording.drawAllAgain)
    case .replaceDescription:
      return Form.Question(
        id: asked.id, title: AvatarPageWording.replacesDescription,
        message: AvatarPageWording.descriptionReplaced, confirm: AvatarPageWording.replace)
    }
  }

  // MARK: - The preview

  private var preview: Form.Preview? {
    switch library.selection {
    case .avatar: library.selectedEntry.map(avatarPreview)
    case .job(let id): library.job(id).map(jobPreview)
    case nil: nil
    }
  }

  private func avatarPreview(_ entry: AvatarLibraryEntry) -> Form.Preview {
    let work = library.work.flatMap {
      $0.avatar == entry.id || $0.origin == entry.id ? $0 : nil
    }
    var buttons = entry.isDraft ? draftButtons(entry) : keptButtons(entry)
    if work?.phase == .running {
      buttons.append([Form.Button(id: .cancelGeneration, title: AvatarPageWording.cancel)])
    }
    let redraws = AvatarLibraryPresentation.canRedraw(entry)
    let isLoaded = library.selectedAvatar != nil
    let missing = AvatarExpression.allCases.filter { library.selectedImages[$0] == nil }
    let description = entry.manifest?.description ?? ""
    return Form.Preview(
      id: .showAvatar(entry.id), name: name(of: entry), detail: origin(of: entry),
      badges: badges(of: entry),
      description: description.isEmpty ? nil : DisplaySafeText.visible(description),
      notes: notes(on: entry), progress: work.map(progress),
      buttons: buttons.filter { !$0.isEmpty },
      usesKeptDraft: entry.isDraft ? library.usesKeptDraft : nil, isAnimated: isLoaded,
      expressionsDetail: isLoaded && !missing.isEmpty
        ? AvatarPageWording.missing(missing.count) : redraws ? AvatarPageWording.drawOneAgain : nil,
      tiles: AvatarExpression.allCases.map { expression in
        let image = library.selectedImages[expression]
        return Form.Tile(
          id: expression, name: AvatarPresentation.name(expression), image: image,
          isMissing: isLoaded && image == nil,
          button: redraws && isLoaded
            ? Form.Button(
              id: .redraw(expression), title: image == nil ? "+" : "↻",
              help: image == nil
                ? AvatarPageWording.generate(expression)
                : AvatarPageWording.generateAgain(expression),
              isEnabled: library.canRegenerate) : nil)
      })
  }

  private func notes(on entry: AvatarLibraryEntry) -> [Form.Note] {
    var notes: [Form.Note] = []
    if entry.isDraft {
      let missing = library.selectedAvatar?.missingExpressions ?? []
      if missing.count == 1 {
        notes.append(Form.Note(text: AvatarPageWording.isMissing(missing[0]), isWarning: true))
      } else if !missing.isEmpty {
        notes.append(Form.Note(text: AvatarPageWording.areMissing(missing.count), isWarning: true))
      }
      if let ignored = library.ignoredFiles, ignored.draft == entry.id {
        notes.append(Form.Note(text: AvatarPageWording.ignored(ignored.count), isWarning: false))
      }
    } else if entry.problem == .unreadable {
      notes.append(Form.Note(text: AvatarPageWording.unreadableHelp, isWarning: true))
    } else if case .incomplete(let missing) = entry.problem {
      notes.append(
        Form.Note(text: AvatarPageWording.incompleteHelp(missing.count), isWarning: true))
    }
    return notes + problemNotes(besides: notes)
  }

  /// What went wrong last — an archive refused, an export —, whatever is selected.
  private func problemNotes(besides notes: [Form.Note]) -> [Form.Note] {
    guard let problem = library.problem, problem != .writing else { return [] }
    let note = Form.Note(
      text: String(localized: AvatarPresentation.message(for: problem)), isWarning: true)
    return notes.contains(note) ? [] : [note]
  }

  private func keptButtons(_ entry: AvatarLibraryEntry) -> [[Form.Button]] {
    let actions = AvatarLibraryPresentation.actions(
      for: entry, inUse: library.inUse, canCreate: library.canCreate,
      canRename: library.canRename(entry.id))
    var first: [Form.Button] = []
    if case .incomplete = entry.problem {
      first.append(
        Form.Button(
          id: .complete(entry.id), title: AvatarPageWording.complete, isEnabled: library.isIdle))
    } else if entry.problem == nil {
      first.append(
        Form.Button(
          id: .use(entry.id),
          title: entry.id == library.inUse ? AvatarPageWording.inUse : AvatarPageWording.use,
          isEnabled: actions.enabled(.use)))
    }
    if actions.enabled(.export) {
      first.append(
        Form.Button(
          id: .export(entry.id, includingDescription: true), title: AvatarPageWording.export))
    }
    var second: [Form.Button] = []
    if actions.contains(.rename) {
      second.append(
        Form.Button(
          id: .rename(entry.id), title: AvatarPageWording.renameAsked,
          isEnabled: actions.enabled(.rename)))
    }
    second.append(
      Form.Button(
        id: .duplicate(entry.id), title: AvatarPageWording.duplicate,
        isEnabled: actions.enabled(.duplicate)))
    if actions.contains(.delete) {
      second.append(Form.Button(id: .delete(entry.id), title: AvatarPageWording.deleteAsked))
    }
    // Only an avatar that has a description can leave it out.
    let hasDescription = !(entry.manifest?.description ?? "").isEmpty
    let third =
      actions.enabled(.export) && hasDescription
      ? [
        Form.Button(
          id: .export(entry.id, includingDescription: false),
          title: AvatarPageWording.exportWithoutDescription)
      ] : []
    return [first, second, third]
  }

  /// What is decided about a draft: keep it, discard it, or draw it all again.
  private func draftButtons(_ entry: AvatarLibraryEntry) -> [[Form.Button]] {
    var buttons = [
      [
        Form.Button(
          id: .keep(entry.id), title: AvatarPageWording.keep,
          isEnabled: library.selectedAvatar?.isComplete == true && library.canKeep(entry.id)),
        Form.Button(id: .delete(entry.id), title: AvatarPageWording.discardAsked),
        Form.Button(
          id: .rename(entry.id), title: AvatarPageWording.renameAsked,
          isEnabled: library.canRename(entry.id)),
      ]
    ]
    if !(entry.manifest?.description ?? "").isEmpty {
      buttons.append([
        Form.Button(
          id: .redrawAll(entry.id), title: AvatarPageWording.drawAllAgain,
          isEnabled: library.isIdle && library.selectedGenerator != nil)
      ])
    }
    return buttons
  }

  private func jobPreview(_ job: Library.Job) -> Form.Preview {
    var notes: [Form.Note] = []
    var buttons: [Form.Button] = []
    var progress: String?
    let detail: String
    switch job.phase {
    case .running, .writing:
      detail = AvatarPageWording.goesOn
      progress = self.progress(of: job)
      buttons = [
        Form.Button(
          id: .cancelGeneration, title: AvatarPageWording.cancel, isEnabled: job.phase == .running)
      ]
    case .failed(let error, let at):
      detail = AvatarPageWording.drawn(by: agentName(job), on: Self.time(at))
      let message = AvatarPresentation.message(for: AvatarLibraryProblem.generation(error))
      notes = [Form.Note(text: String(localized: message), isWarning: true)]
      buttons = [
        Form.Button(
          id: .retry(job.id), title: AvatarPageWording.tryAgain,
          isEnabled: library.canStartCreation),
        Form.Button(
          id: .reviseDescription(job.id), title: AvatarPageWording.editDescription,
          isEnabled: library.isIdle),
        Form.Button(id: .removeJob(job.id), title: AvatarPageWording.remove),
      ]
    case .unsaved(let at):
      detail = AvatarPageWording.drawn(by: agentName(job), on: Self.time(at))
      let message = AvatarPresentation.message(for: AvatarLibraryProblem.writing)
      notes = [Form.Note(text: String(localized: message), isWarning: true)]
      buttons = [
        Form.Button(
          id: .saveAgain(job.id), title: AvatarPageWording.saveAgain,
          isEnabled: library.work == nil),
        Form.Button(id: .removeJob(job.id), title: AvatarPageWording.remove),
      ]
    }
    return Form.Preview(
      id: .showJob(job.id), name: name(of: job), detail: detail,
      badges: [job.isUnderWay ? AvatarPageWording.underWay : AvatarPageWording.failed],
      description: nil, notes: notes + problemNotes(besides: notes), progress: progress,
      buttons: [buttons], usesKeptDraft: nil,
      isAnimated: false, expressionsDetail: nil, tiles: [])
  }

  // MARK: - Words of an avatar

  private func name(of entry: AvatarLibraryEntry) -> String {
    DisplaySafeText.visible(Library.name(of: entry))
  }

  private func name(of job: Library.Job) -> String {
    AvatarLibraryPresentation.firstLine(of: job.description).map(DisplaySafeText.visible)
      ?? AvatarPageWording.newAvatar
  }

  private func agentName(_ job: Library.Job) -> String {
    AvatarLibraryPresentation.agentName(job.provider.rawValue, avatars: library)
  }

  private func badges(of entry: AvatarLibraryEntry) -> [String] {
    var badges: [String] = []
    if entry.id == library.inUse { badges.append(AvatarPageWording.inUse) }
    if entry.isDraft {
      badges.append(AvatarPageWording.toCheck)
    } else if entry.problem == .unreadable {
      badges.append(AvatarPageWording.unreadable)
    } else if case .incomplete = entry.problem {
      badges.append(AvatarPageWording.incomplete)
    }
    return badges
  }

  /// Where an avatar comes from, and since when.
  private func origin(of entry: AvatarLibraryEntry) -> String {
    if entry.id == .default { return AvatarPageWording.shipped }
    guard let manifest = entry.manifest else { return AvatarPageWording.cannotBeRead }
    let date = (manifest.createdAt ?? entry.addedAt).formatted(
      .dateTime.day().month(.abbreviated).year().locale(.interface))
    switch manifest.source {
    case .generated:
      let agent = AvatarLibraryPresentation.agentName(manifest.provider ?? "", avatars: library)
      return AvatarPageWording.drawn(by: agent, on: date)
    case .imported, .bundled:
      return AvatarPageWording.imported(on: date)
    }
  }

  private func progress(of job: Library.Job) -> String {
    guard job.phase == .running else { return AvatarPageWording.saving }
    let elapsed = AvatarLibraryPresentation.elapsed(now.timeIntervalSince(job.startedAt))
    switch job.kind {
    case .wholeSet: return AvatarPageWording.drawing(agentName(job), since: elapsed)
    case .expression(let expression):
      return AvatarPageWording.drawing(agentName(job), again: expression, since: elapsed)
    }
  }

  private static func time(_ date: Date) -> String {
    date.interfaceText(date: .omitted, time: .shortened)
  }
}
