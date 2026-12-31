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
    case draft(NewSessionForm)
    case creating(name: String, progress: String)

    @MainActor
    init(_ model: AppModel) {
      if let request = model.hookConsentRequest {
        self = .hooks(request)
      } else if let pending = model.pendingSwitch {
        self = .switching(AgentSwitchForm(pending))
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
    /// Open Quickly, over the session or the draft, which stay on screen under it (#881).
    let showsQuickOpen: ModelMirror<Bool>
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
    #if os(Linux)
      let draftKeyboard = DraftKeyboard()
    #endif
    private var texts: [Field: FieldText] = [:]
    private var focusWatch: ModelWatch<Int>?
    private var switchWatch: ModelWatch<Bool>?
    private var quickOpenWatch: ModelWatch<Bool>?
    private var wasQuickOpen = false
    /// What Open Quickly found, on screen, for the time it is open.
    private(set) var quickOpenList: QuickOpenList?
    private var quickOpenRows: ModelWatch<QuickOpenForm?>?
    private var issuesWatch: ModelWatch<Field?>?
    private var requestsWatch: ModelWatch<Set<AgentRequestID>>?
    private var requestsSeen: Set<AgentRequestID> = []

    init(model: AppModel) {
      self.model = model
      stage = ModelMirror { CreationProof.lateStage.isLate ? .none : MainStage(model) }
      covered = ModelMirror { MainStage(model).isShown }
      showsQuickOpen = ModelMirror { Self.showsQuickOpen(model) }
    }

    func start(in window: NativeWindow) {
      self.window = window
      #if os(Linux)
        draftKeyboard.follow(window)
      #endif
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
        Self.showsQuickOpen(model) ? QuickOpenForm(model) : nil
      }) { [weak self] form in
        if let form { self?.quickOpenList?.show(form) } else { self?.quickOpenList = nil }
      }
      // The requests of the other sessions are shown in the sidebar alone: one that comes while it
      // is folded opens it, or nothing on screen would say that a session waits.
      requestsWatch = ModelWatch({ [model] in Set(model.pendingRequests.map(\.id)) }) {
        [weak self] waiting in
        guard let self else { return }
        let hasNew = !waiting.isSubset(of: self.requestsSeen)
        // One seen in the palette, then in its conversation, is not new when it goes back there.
        let all = self.model.floatingPanel.map { Set($0.requests.map(\.id)) } ?? waiting
        self.requestsSeen = self.requestsSeen.union(waiting).intersection(all)
        if hasNew, !self.model.layout.columns.isSidebarVisible {
          self.model.layout.setSidebarVisible(true)
        }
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

    /// Not over a question a launch waits on.
    static func showsQuickOpen(_ model: AppModel) -> Bool {
      model.quickOpen.isPresented && model.hookConsentRequest == nil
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
      Shell.shared.environment.diagnostics.record(
        .interface, .debug, "ui.sendNewSession", ["launching": .flag(launching)])
      model.sendNewSession(launching: launching)
    }

    // MARK: - The caret

    /// Whether the element is new: its keys are listened to once.
    @discardableResult
    func register(_ element: NativeInput.Element, as field: Field) -> Bool {
      guard fields[field] !== element else { return false }
      fields[field] = element
      texts[field]?.attach(element)
      return true
    }

    /// The text of a field: the model's, or what is being typed in it.
    func text(
      of field: Field, get: @escaping @MainActor () -> String,
      set: @escaping @MainActor (String) -> Void
    ) -> Binding<String> {
      let text = texts[field] ?? FieldText()
      texts[field] = text
      return text.binding(get: get, set: set)
    }

    /// Before a key that sends what is typed in `field`.
    func hearTyped(in field: Field) { texts[field]?.hearTyped() }

    /// Once the field is laid out: asked as its view is made, it has no window yet.
    func focus(_ field: Field) {
      #if os(Linux)
        draftKeyboard.release()
      #endif
      NativeHooks.afterDelay(seconds: 0.05) { [weak self] in
        guard let self else { return }
        #if os(Linux)
          if field == .prompt {
            let asked = self.fields[field]
            let state =
              asked.map { DraftKeyboard.isMapped($0) ? "mapped" : "unmapped" }
              ?? "none"
            NativeHooks.afterDelay(seconds: 1.2) { [weak self] in
              let now = self?.fields[field]
              self?.asks.append(
                "\(state) \(now === asked ? "same" : "replaced") \(self?.isFocused(.prompt) == true)")
            }
          }
        #endif
        guard let element = self.fields[field] else { return }
        switch field {
        case .agentSwitch:
          self.focusSwitch(element)
        case .quickOpen:
          if self.model.quickOpen.isPresented { NativeInput.focus(element) }
        default:
          if self.model.isPresentingNewSession { NativeInput.focus(element) }
        }
      }
    }

    #if os(Linux)
      private func holdKeyboard(in field: Field) {
        draftKeyboard.hold(
          { [weak self] in self?.fields[field] },
          while: { [model] in
            model.isPresentingNewSession && !model.quickOpen.isPresented
              && model.pendingSwitch == nil && model.hookConsentRequest == nil
          })
      }
    #endif

    /// Under GTK, held for a second: opened from the menu of the agent, the switch takes the place of
    /// the button that had the keyboard, and GTK, once it has drawn, gives it to the sidebar's search
    /// (#901).
    private func focusSwitch(_ element: NativeInput.Element) {
      guard model.pendingSwitch != nil else { return }
      NativeInput.focusFirst(in: element)
      #if os(Linux)
        var checks = 20
        NativeHooks.every(milliseconds: 50) { [weak self] in
          guard let self, self.model.pendingSwitch != nil, !self.model.quickOpen.isPresented,
            self.fields[.agentSwitch] === element
          else { return false }
          if !NativeInput.hasFocus(element) { NativeInput.focusFirst(in: element) }
          checks -= 1
          return checks > 0
        }
      #endif
    }

    var asks: [String] = []
    func element(of field: Field) -> NativeInput.Element? { fields[field] }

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
        if model.isPresentingNewSession {
          placeCaret()
        } else if !model.focusSession() {
          #if os(Windows)
            // Its field gone, WinUI gives the keyboard to the first button of the window, whose
            // tooltip opens: a session nobody can write to leaves it to its row.
            NativeHooks.afterIdle { [model] in
              if model.canClaimKeyboard { Shell.shared.sidebarDriver.takeKeyboard() }
            }
          #endif
        }
      }
    }

    func makeQuickOpenList() -> QuickOpenList {
      let list = QuickOpenList(
        choose: { [model] in model.openQuickOpen($0) },
        // Once the click is over: its view goes with the palette.
        close: { [model] in NativeHooks.afterIdle { model.closeQuickOpen() } })
      list.show(QuickOpenForm(model))
      quickOpenList = list
      return list
    }

    /// The keyboard stays in the field of Open Quickly: the list is moved through from there.
    func quickOpenKey(_ key: FieldKey) -> Bool {
      // With Shift too: the session under the panel is still there, and would take the keyboard.
      if key.name == .tab { return true }
      guard key.isPlain else { return false }
      if key.name != .escape { hearTyped(in: .quickOpen) }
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
      if key.name != .escape { hearTyped(in: .prompt) }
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
