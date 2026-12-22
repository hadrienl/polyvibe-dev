#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeDomain
  import VibePresentation

  /// What the main area shows over the session selected (#497): a question a launch waits on, a new
  /// session's draft, or the session on its way between Create and its terminal. In the window
  /// itself rather than in a dialog: WinUI shows one dialog at a time and stops the application
  /// on a second.
  enum MainStage: Equatable {
    case none
    case hooks(HookConsentRequest)
    case switching(AgentSwitchForm)
    /// Without what it found, which `QuickOpenList` is given: the views are drawn once.
    case quickOpen
    case draft(NewSessionForm)
    case creating(name: String, progress: String)

    @MainActor
    init(_ model: AppModel) {
      if let request = model.hookConsentRequest {
        self = .hooks(request)
      } else if let pending = model.pendingSwitch {
        self = .switching(AgentSwitchForm(pending))
      } else if model.quickOpen.isPresented {
        self = .quickOpen
      } else if model.isPresentingNewSession, let draft = model.newSessionModel {
        self = .draft(NewSessionForm(draft, themes: model.conversations.themes))
      } else if let creation = model.shownCreation {
        self = .creating(name: creation.name, progress: CreationWording.progress(creation.phase))
      } else {
        self = .none
      }
    }

    var isShown: Bool { self != .none }
  }

  /// The new session's draft in the window (#497): what its views observe, the fields the caret is
  /// sent to, and the questions asked of the system. One for the window, made with the shell.
  @MainActor
  final class CreationScreen {
    enum Field: Hashable {
      case name
      case folder
      case prompt
      case quickOpen
      case ticket
      case agentSwitch
      case summary
      case template(String)
    }

    let model: AppModel
    let stage: ModelMirror<MainStage>
    let covered: ModelMirror<Bool>
    /// The field of the working folder: a folder dropped on it becomes the session's.
    weak var folderZone: NativeInput.Element?
    /// Sent, and its checks not yet heard of: only then does a refusal move the caret, never while
    /// the user corrects a field.
    private var awaitsChecks = false
    private var placeWatch: ModelWatch<Place>?
    /// Where the user is, under Open Quickly or a switch.
    private struct Place: Equatable {
      var session: SessionID?
      var isDraft: Bool
    }
    /// Opens the window of the settings, on the page the model names.
    var openSettings: (@MainActor () -> Void)?
    private(set) weak var window: NativeWindow?
    private var fields: [Field: NativeInput.Element] = [:]
    #if os(Windows)
      private var typed: [Field: TypedText] = [:]
    #endif
    private var focusWatch: ModelWatch<Int>?
    private var switchWatch: ModelWatch<Bool>?
    private var quickOpenWatch: ModelWatch<Bool>?
    private var wasQuickOpen = false
    /// What Open Quickly found, on screen, for the time it is the stage.
    private(set) var quickOpenList: QuickOpenList?
    private var quickOpenRows: ModelWatch<QuickOpenForm?>?
    private var issuesWatch: ModelWatch<Field?>?

    init(model: AppModel) {
      self.model = model
      stage = ModelMirror { MainStage(model) }
      covered = ModelMirror { MainStage(model).isShown }
    }

    func start(in window: NativeWindow) {
      self.window = window
      focusWatch = ModelWatch({ [model] in
        model.isPresentingNewSession ? model.newSessionFocusRequest : 0
      }) { [weak self] request in
        if request > 0 {
          self?.leaveSwitch()
          if self?.model.quickOpen.isPresented == true { self?.model.closeQuickOpen() }
          self?.placeCaret()
        }
      }
      // The keyboard goes to the switch as it opens: Escape and Ctrl+Enter are its own.
      switchWatch = ModelWatch({ [model] in model.pendingSwitch != nil }) { [weak self] isPending in
        if isPending { self?.focus(.agentSwitch) }
      }
      quickOpenWatch = ModelWatch({ [model] in model.quickOpen.isPresented }) {
        [weak self] isPresented in self?.quickOpenChanged(isPresented)
      }
      quickOpenRows = ModelWatch({ [model] () -> QuickOpenForm? in
        guard model.quickOpen.isPresented, case .quickOpen = MainStage(model) else { return nil }
        return QuickOpenForm(model)
      }) { [weak self] form in
        if let form { self?.quickOpenList?.show(form) } else { self?.quickOpenList = nil }
      }
      // The sidebar stays in reach under a stage: going elsewhere from there closes it.
      placeWatch = ModelWatch({ [model] in
        Place(session: model.selectedSessionID, isDraft: model.isPresentingNewSession)
      }) { [weak self] in self?.moved(to: $0) }
      // Refused by its own checks: the caret goes to what stopped it.
      issuesWatch = ModelWatch({ [weak self] in self?.refusedField }) { [weak self] field in
        guard let self, let field, self.awaitsChecks else { return }
        self.awaitsChecks = false
        self.focus(field)
      }
    }

    var draft: NewSessionModel? { model.newSessionModel }

    private func moved(to place: Place) {
      if model.quickOpen.isPresented { model.closeQuickOpen() }
      if let pending = model.pendingSwitch, place.isDraft || place.session != pending.sessionID {
        model.cancelAgentSwitch()
      }
    }

    func send(launching: Bool) {
      if draft?.canSubmit == true {
        awaitsChecks = true
      } else if let refusedField {
        focus(refusedField)
      }
      model.sendNewSession(launching: launching)
    }

    // MARK: - The caret

    func register(_ element: NativeInput.Element, as field: Field) {
      fields[field] = element
      #if os(Windows)
        typed[field] = TypedText()
      #endif
    }

    /// The text of a field, the model's, which never takes the place of what is being typed.
    func text(
      of field: Field, get: @escaping @MainActor () -> String,
      set: @escaping @MainActor (String) -> Void
    ) -> Binding<String> {
      #if os(Windows)
        return Binding(
          get: { [weak self] in
            let model = get()
            guard let self, let element = self.fields[field],
              let held = NativeInput.text(of: element)
            else { return model }
            return self.typed[field, default: TypedText()].shown(field: held, model: model)
          },
          set: { [weak self] text in
            if self?.typed[field, default: TypedText()].hear(text) != false { set(text) }
          })
      #else
        // GTK tells each change as it is made.
        return Binding(get: { get() }, set: { set($0) })
      #endif
    }

    /// Before a key that sends what is typed: WinUI may not have told the last letters yet.
    func hearTyped(in field: Field, model: String, set: @MainActor (String) -> Void) {
      #if os(Windows)
        guard let element = fields[field], let held = NativeInput.text(of: element),
          typed[field, default: TypedText()].isAhead(field: held, model: model)
        else { return }
        if typed[field, default: TypedText()].hear(held) { set(held) }
      #endif
    }

    /// Once the field is laid out: asked as its view is made, it has no window yet.
    func focus(_ field: Field) {
      NativeHooks.afterDelay(seconds: 0.05) { [weak self] in
        guard let self, let element = self.fields[field] else { return }
        switch field {
        case .agentSwitch:
          if self.model.pendingSwitch != nil { NativeInput.focusFirst(in: element) }
        case .quickOpen:
          if self.model.quickOpen.isPresented { NativeInput.focus(element) }
        default:
          if self.model.isPresentingNewSession { NativeInput.focus(element) }
        }
      }
    }

    func isFocused(_ field: Field) -> Bool {
      fields[field].map(NativeInput.hasFocus) ?? false
    }

    /// The switch covers the main area: what the user asks for next takes its place, rather than
    /// opening unseen behind it.
    private func leaveSwitch() {
      if model.pendingSwitch != nil { model.cancelAgentSwitch() }
    }

    private func placeCaret() {
      focus(refusedField ?? firstEmptyTemplateField ?? .prompt)
    }

    private var firstEmptyTemplateField: Field? {
      guard let fill = draft?.draft.templateFill else { return nil }
      let names = fill.template.fields.map(\.name)
      return (names.first { fill.value(for: $0).isEmpty } ?? names.first).map(Field.template)
    }

    private var refusedField: Field? {
      guard let draft, draft.hasSubmitted else { return nil }
      return draft.issues.lazy.compactMap { issue -> Field? in
        switch issue.field {
        case .name: .name
        case .workingDirectory: .folder
        case .initialPrompt: .prompt
        case .templateField: issue.fieldKey.map(Field.template)
        default: nil
        }
      }.first
    }

    /// The keyboard goes to the field as Open Quickly opens, and back where the user was once it
    /// closes.
    private func quickOpenChanged(_ isPresented: Bool) {
      defer { wasQuickOpen = isPresented }
      if isPresented {
        leaveSwitch()
        focus(.quickOpen)
      } else if wasQuickOpen {
        if model.isPresentingNewSession { placeCaret() } else { _ = model.focusSession() }
      }
    }

    func makeQuickOpenList() -> QuickOpenList {
      let list = QuickOpenList { [model] in model.openQuickOpen($0) }
      list.show(QuickOpenForm(model))
      quickOpenList = list
      return list
    }

    /// The keyboard stays in the field of Open Quickly: the list is moved through from there.
    func quickOpenKey(_ key: FieldKey) -> Bool {
      guard key.isPlain else { return false }
      if key.name != .escape {
        hearTyped(in: .quickOpen, model: model.quickOpen.text) { model.typeQuickOpen($0) }
      }
      switch key.name {
      case .up: model.moveQuickOpen(by: -1)
      case .down: model.moveQuickOpen(by: 1)
      case .pageUp: model.moveQuickOpen(by: -QuickOpenForm.page)
      case .pageDown: model.moveQuickOpen(by: QuickOpenForm.page)
      case .enter: model.openQuickOpenSelection()
      case .escape: model.closeQuickOpen()
      case .tab: return false
      }
      return true
    }

    // MARK: - Commands

    /// A change of the draft, told to the model as the Mac's view tells it.
    func edit(_ change: @MainActor (NewSessionModel) -> Void) {
      guard let draft, !draft.isSubmitting else { return }
      awaitsChecks = false
      change(draft)
      draft.draftChanged()
    }

    func selectTemplate(_ id: String?) {
      edit { draft in
        draft.selectTemplate(draft.templates.first { $0.id.description == id }?.id)
      }
      focus(firstEmptyTemplateField ?? .prompt)
    }

    func selectModel(_ id: String?) {
      edit { $0.draft.modelID = id }
      if let draft { Task { await draft.loadEffortLevels() } }
    }

    func chooseFolder() {
      guard let draft else { return }
      let start =
        draft.draft.resolvedWorkingDirectoryPath
        ?? FileManager.default.homeDirectoryForCurrentUser.path
      FolderChooser.choose(over: window, startingAt: start) { path in
        Task { await draft.folderChosen(path) }
      }
    }

    /// Files join the prompt; a folder dropped alone on the working folder becomes the session's.
    func dropped(_ files: [URL], onFolder: Bool) -> Bool {
      guard let draft, !draft.isSubmitting else { return false }
      if onFolder, files.count == 1, Self.isFolder(files[0]) {
        Task { await draft.folderChosen(files[0].path) }
        return true
      }
      guard draft.draft.templateFill == nil else { return false }
      draft.attach(files)
      focus(.prompt)
      return true
    }

    private static func isFolder(_ url: URL) -> Bool {
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        && isDirectory.boolValue
    }

    func manageTemplates() {
      model.settingsPage = .templates
      openSettings?()
    }

    /// The keys of the prompt, those of the Mac's: Enter creates, Shift+Enter starts a line,
    /// Alt+Enter adds to To Do, Escape discards; the list of commands takes them first.
    func promptKey(_ key: FieldKey) -> Bool {
      guard let draft else { return false }
      if key.name != .escape {
        hearTyped(in: .prompt, model: draft.draft.initialPrompt) { text in
          edit { $0.draft.initialPrompt = text }
        }
      }
      let commands = draft.commands
      if commands.isShowing, key.isPlain {
        switch key.name {
        case .up: return commands.moveSelection(by: -1)
        case .down: return commands.moveSelection(by: 1)
        case .escape: return commands.dismiss()
        case .tab, .enter:
          if let command = commands.selectedCommand, key.name == .tab || commands.returnInserts {
            draft.insertCommand(command)
            return true
          }
        default: break
        }
      }
      switch key.name {
      case .enter where key.shift: return false
      case .enter where key.isRepeat: return true
      case .enter:
        send(launching: !key.alt)
        return true
      case .escape where key.isPlain:
        model.discardNewSessionDraft()
        return true
      default: return false
      }
    }

    /// The keys of a field of one line: Enter sends the draft from there too.
    func lineKey(_ key: FieldKey) -> Bool {
      guard key.name == .enter, key.isPlain else { return fieldKey(key) }
      if !key.isRepeat { send(launching: true) }
      return true
    }

    /// The keys of the other fields: Escape discards from any of them.
    func fieldKey(_ key: FieldKey) -> Bool {
      guard key.name == .escape, key.isPlain else { return false }
      model.discardNewSessionDraft()
      return true
    }
  }
#endif
