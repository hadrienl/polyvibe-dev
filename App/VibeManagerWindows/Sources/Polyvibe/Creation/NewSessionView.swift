#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// The main area while it shows something else than the session selected. It alone follows what
  /// the stage shows: a letter typed in a draft or in Open Quickly does not lay out the session
  /// hidden under it.
  struct MainStageView: View {
    let screen: CreationScreen
    @State private var stage: ModelMirror<MainStage>

    init(screen: CreationScreen) {
      self.screen = screen
      _stage = State(wrappedValue: screen.stage)
    }

    var body: some View {
      switch stage.value {
      case .none:
        EmptyView()
      case .hooks(let request):
        HookConsentView(request: request) { screen.model.answerHookConsent($0) }
      case .switching(let form):
        AgentSwitchView(screen: screen, form: form)
      case .quickOpen:
        QuickOpenView(screen: screen)
      case .draft(let form):
        NewSessionView(screen: screen, form: form)
      case .creating(let name, let progress):
        VStack(spacing: 14) {
          Spacer()
          Text(name).font(.title2)
          HStack(spacing: 8) {
            ProgressView()
            Text(progress).foregroundColor(.gray)
          }
          Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  /// Asked before a CLI's hooks are approved on the user's behalf (#45), as the Mac's
  /// `HookConsentSheet`: the launch waits for the answer.
  private struct HookConsentView: View {
    let request: HookConsentRequest
    let answer: @MainActor (AgentHookConsent) -> Void
    @State private var showsCommands = false

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text(CreationWording.hooksTitle(request.agentName)).font(.title2)
          Text(CreationWording.hooksReason(request.agentName))
          Text(CreationWording.hooksApproval(request.agentName)).foregroundColor(.gray)
          Button((showsCommands ? "▾ " : "▸ ") + CreationWording.hooksCommands) {
            showsCommands.toggle()
          }
          if showsCommands {
            Text(request.commands.joined(separator: "\n\n"))
              .font(.system(.caption, design: .monospaced))
          }
          Text(CreationWording.hooksLater).font(.caption).foregroundColor(.gray)
          HStack(spacing: 8) {
            Button(CreationWording.notNow) { answer(.declined) }
            Button(CreationWording.trackActivity) { answer(.approved) }
            Spacer()
          }
        }
        .padding(24)
        .frame(maxWidth: 560, alignment: .leading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// A menu's choice, shown by its title and told apart by its identifier.
  struct MenuChoice: Equatable, CustomStringConvertible {
    let choice: NewSessionForm.Choice
    var description: String { choice.title }
  }

  /// A menu of `choices`, one of them selected.
  ///
  /// Made again when its choices change: WinUIBackend keeps the old titles while their number is
  /// the same, and removes past the end when it falls by two. `current` is the choice at the time
  /// one is made: GtkBackend keeps the first handler it was given, and `selection` with it.
  struct ChoicePicker: View {
    let choices: [NewSessionForm.Choice]
    let selection: String?
    let current: @MainActor () -> String?
    let select: @MainActor (String?) -> Void

    private var key: String {
      choices.map { "\($0.id ?? "")\u{1}\($0.title)" }.joined(separator: "\u{2}")
    }

    var body: some View {
      ForEach([key], id: \.self) { _ in picker }
    }

    private var picker: some View {
      Picker(
        of: choices.map(MenuChoice.init),
        selection: Binding(
          get: { choices.first { $0.id == selection }.map(MenuChoice.init) },
          set: { choice in
            guard let choice, choice.choice.id != current() else { return }
            select(choice.choice.id)
          })
      )
      .pickerStyle(.menu)
    }
  }

  /// The new session's draft on Windows and Linux (#497): the Mac's `NewSessionDraftView`, its
  /// options above and its prompt at the foot. Nothing is stored and nothing runs before Create.
  struct NewSessionView: View {
    let screen: CreationScreen
    let form: NewSessionForm
    @State private var showsMoreOptions = false

    private var showsOptions: Bool {
      showsMoreOptions || !form.ticket.isEmpty || form.selectedTheme != nil
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 10) {
          Text(CreationWording.newSession).font(.headline)
          Spacer()
          Text(CreationWording.nothingStarts).font(.caption).foregroundColor(.gray)
          Button(CreationWording.discard) { screen.model.discardNewSessionDraft() }
            .disabled(form.isSubmitting)
        }
        .padding(12)
        Divider()
        ScrollView {
          options
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
            .disabled(form.isSubmitting)
        }
        Divider()
        composer
          .padding(12)
          .disabled(form.isSubmitting)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .inspect(.onCreate) { element in
        NativeInput.observeFiles(of: element, zone: { screen.folderZone }) {
          screen.dropped($0, onFolder: $1)
        }
      }
    }

    /// What the draft says now, whenever it is asked.
    private func live(_ value: KeyPath<NewSessionForm, String?>) -> @MainActor () -> String? {
      let screen = screen
      return {
        screen.draft.map {
          NewSessionForm($0, themes: screen.model.conversations.themes)[keyPath: value]
        } ?? nil
      }
    }

    // MARK: - Options

    private var options: some View {
      VStack(alignment: .leading, spacing: 16) {
        FormField(title: CreationWording.sessionName, issues: form.nameIssues) {
          field(.name, form.namePlaceholder, get: { $0.draft.name }, set: { $0.draft.name = $1 })
        }
        template
        folder
        agent
        modelAndEffort
        moreOptions
      }
    }

    /// A one-line field of the draft, read from the model itself: typing never waits for the view.
    private func field(
      _ name: CreationScreen.Field, _ placeholder: String,
      get: @escaping @MainActor (NewSessionModel) -> String,
      set: @escaping @MainActor (NewSessionModel, String) -> Void
    ) -> some View {
      let screen = screen
      return TextField(
        placeholder,
        text: screen.text(
          of: name, get: { screen.draft.map(get) ?? "" },
          set: { text in screen.edit { set($0, text) } })
      )
      .inspect(.onCreate) { element in
        screen.register(element, as: name)
        NativeInput.observeKeys(of: element) { key in
          if key.name == .enter {
            screen.hearTyped(in: name, model: screen.draft.map(get) ?? "") { text in
              screen.edit { set($0, text) }
            }
          }
          return screen.lineKey(key)
        }
      }
    }

    private var template: some View {
      VStack(alignment: .leading, spacing: 12) {
        FormField(title: CreationWording.template, help: form.templateHelp) {
          HStack(spacing: 8) {
            ChoicePicker(
              choices: form.templates, selection: form.selectedTemplate,
              current: live(\.selectedTemplate)
            ) {
              screen.selectTemplate($0)
            }
            Button(CreationWording.manageTemplates) { screen.manageTemplates() }
            Spacer()
          }
        }
        if form.isTemplateStale {
          HStack(spacing: 8) {
            Text(CreationWording.templateChanged).font(.caption)
            Button(CreationWording.reload) { screen.edit { $0.reloadTemplate() } }
            Spacer()
          }
        }
        ForEach(form.templateFields) { templateField in
          FormField(
            title: templateField.label, isMissing: templateField.isMissing,
            help: templateField.isMultiline && !templateField.help.isEmpty
              ? templateField.help : nil,
            issues: templateField.issues
          ) {
            if templateField.isMultiline {
              multilineField(templateField.id)
            } else {
              field(
                .template(templateField.id), templateField.help,
                get: { $0.value(for: templateField.id) },
                set: { $0.setValue($1, for: templateField.id) })
            }
          }
        }
      }
    }

    private func multilineField(_ name: String) -> some View {
      let screen = screen
      return TextEditor(
        text: screen.text(
          of: .template(name), get: { screen.draft?.value(for: name) ?? "" },
          set: { text in screen.edit { $0.setValue(text, for: name) } })
      )
      .inspect(.onCreate) { element in
        screen.register(element, as: .template(name))
        // Enter goes to the line here, as on the Mac.
        NativeInput.observeKeys(of: element) { screen.fieldKey($0) }
      }
      .frame(height: 64)
    }

    private var folder: some View {
      FormField(
        title: CreationWording.workingFolder, isMissing: form.folder.isEmpty,
        help: form.folderHelp, issues: form.folderIssues
      ) {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(form.folders) { folder in
            HStack(spacing: 8) {
              Button((folder.isSelected ? "✓ " : "") + folder.name) { choose(folder) }
                .disabled(folder.missing != nil)
              Text(folder.missing ?? folder.location).font(.caption).foregroundColor(.gray)
              Spacer()
              Button("×") { forget(folder) }
                .help(CreationWording.removeFromRecents)
                .inspect(.onCreate) { button in
                  NativeAccessibility.setLabel(
                    "\(CreationWording.removeFromRecents): \(folder.name)", of: button)
                }
            }
          }
          if let more = form.moreFolders {
            Button(more) { screen.draft?.isShowingMoreFolders.toggle() }
          }
          HStack(spacing: 8) {
            field(
              .folder, CreationWording.chooseFolder,
              get: { $0.draft.workingDirectoryPath ?? "" },
              set: { $0.draft.workingDirectoryPath = $1.isEmpty ? nil : $1 })
            Button(CreationWording.choose) { screen.chooseFolder() }
          }
        }
      }
      .inspect(.onCreate) { element in
        screen.folderZone = element
      }
    }

    private func choose(_ folder: NewSessionForm.Folder) {
      guard let draft = screen.draft,
        let option = draft.recentFolders.first(where: { $0.id == folder.id })
      else { return }
      Task { await draft.chooseRecentFolder(option) }
    }

    private func forget(_ folder: NewSessionForm.Folder) {
      guard let draft = screen.draft,
        let option = draft.recentFolders.first(where: { $0.id == folder.id })
      else { return }
      draft.forget(option)
    }

    private var agent: some View {
      FormField(
        title: CreationWording.agent, isMissing: !form.agents.contains { $0.isSelected },
        issues: form.agentIssues
      ) {
        VStack(alignment: .leading, spacing: 6) {
          if let notice = form.agentsNotice {
            Text(notice).foregroundColor(.gray)
          }
          AgentChoices(agents: form.agents) { id in
            if let draft = screen.draft { Task { await draft.select(agent: id) } }
          }
          Button(CreationWording.detectAgain) {
            if let draft = screen.draft {
              Task { await draft.refreshAgents(forceRefresh: true) }
            }
          }
          .disabled(form.isLoadingAgents)
        }
      }
    }

    private var modelAndEffort: some View {
      VStack(alignment: .leading, spacing: 16) {
        FormField(title: CreationWording.model, help: form.modelHelp, issues: form.modelIssues) {
          ChoicePicker(
            choices: form.models, selection: form.selectedModel, current: live(\.selectedModel)
          ) {
            screen.selectModel($0)
          }
          .disabled(form.models.count < 2)
        }
        if !form.efforts.isEmpty {
          FormField(title: CreationWording.effort) {
            ChoicePicker(
              choices: form.efforts, selection: form.selectedEffort, current: live(\.selectedEffort)
            ) { level in
              screen.edit { $0.draft.effort = level }
            }
          }
        }
      }
    }

    private var moreOptions: some View {
      VStack(alignment: .leading, spacing: 12) {
        Button((showsOptions ? "▾ " : "▸ ") + CreationWording.moreOptions) {
          showsMoreOptions.toggle()
        }
        if showsOptions {
          FormField(title: CreationWording.ticket, help: CreationWording.ticketHelp) {
            field(
              .ticket, "https://github.com/owner/repo/issues/12",
              get: { $0.draft.ticketText }, set: { $0.draft.ticketText = $1 })
          }
          FormField(title: CreationWording.theme) {
            ChoicePicker(
              choices: form.themes, selection: form.selectedTheme, current: live(\.selectedTheme)
            ) { theme in
              screen.edit { $0.chooseConversationTheme(theme) }
            }
          }
        }
      }
    }

    // MARK: - Prompt

    private var composer: some View {
      VStack(alignment: .leading, spacing: 8) {
        if let rendered = form.rendered {
          HStack {
            Text(rendered.caption).font(.caption).foregroundColor(.gray)
            Spacer()
            Button(CreationWording.editAsText) {
              screen.edit { $0.editAsText() }
              screen.focus(.prompt)
            }
          }
          ScrollView { Text(rendered.text) }.frame(height: 110)
        } else {
          ForEach(form.suggestions) { match in
            Button((form.selectedSuggestion == match.id ? "› " : "") + match.command.invocation) {
              screen.edit { $0.insertCommand(match.command) }
              screen.focus(.prompt)
            }
          }
          ForEach(form.attachments, id: \.self) { file in
            Button(file.lastPathComponent + " ×") { screen.edit { $0.removeAttachment(file) } }
          }
          if form.prompt.isEmpty {
            Text(CreationWording.promptPlaceholder).font(.caption).foregroundColor(.gray)
          }
          prompt
        }
        ForEach(form.promptIssues, id: \.self) { IssueText($0) }
        HStack(spacing: 8) {
          Button(CreationWording.attachFiles) { attachFiles() }
            .disabled(form.rendered != nil)
          if form.offersCoordination {
            Toggle(
              CreationWording.coordinate,
              isOn: Binding(
                get: { form.isCoordinator },
                set: { isOn in screen.edit { $0.isCoordinator = isOn } }
              )
            )
            .toggleStyle(.checkbox)
          }
          if let summary = form.summary {
            Text(summary).font(.caption).foregroundColor(.gray)
          }
          Spacer()
          Button(CreationWording.addToToDo) { screen.send(launching: false) }
            .disabled(!form.canSubmit)
          Button(CreationWording.createAndLaunch) {
            screen.send(launching: true)
          }
          .disabled(!form.canSubmit)
        }
        if let status = form.status {
          Text(status).font(.caption)
            .foregroundColor(form.statusTone == .warning ? .orange : .gray)
        }
        Text(CreationWording.keys).font(.caption).foregroundColor(.gray)
      }
    }

    private var prompt: some View {
      let screen = screen
      return TextEditor(
        text: screen.text(
          of: .prompt, get: { screen.draft?.draft.initialPrompt ?? "" },
          set: { text in screen.edit { $0.draft.initialPrompt = text } })
      )
      .inspect(.onCreate) { element in
        screen.register(element, as: .prompt)
        NativeAccessibility.setLabel(CreationWording.initialPrompt, of: element)
        NativeInput.observeKeys(of: element) { screen.promptKey($0) }
      }
      .frame(height: 96)
    }

    @Environment(\.chooseFile) private var chooseFile

    private func attachFiles() {
      let title = CreationWording.attachFiles
      Task { @MainActor in
        guard let file = await chooseFile(title: title, defaultButtonLabel: title) else { return }
        screen.edit { $0.attach([file]) }
        screen.focus(.prompt)
      }
    }
  }

  /// The agents a session can run, one of them selected: here, and in the switch of agent.
  struct AgentChoices: View {
    let agents: [NewSessionForm.Agent]
    let select: @MainActor (String) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(agents) { agent in
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
              Button((agent.isSelected ? "✓ " : "") + agent.name) { select(agent.id) }
                .disabled(!agent.isUsable)
              Text(agent.detail).font(.caption)
                .foregroundColor(agent.isUsable ? .gray : .red)
              // Without it, GTK cuts the names short: the row is laid out at its own ideal width.
              Spacer()
            }
            if agent.installationPage != nil || agent.signInCommand != nil {
              HStack(spacing: 8) {
                if let title = agent.installTitle, let page = agent.installationPage {
                  // Opens outside: the agent's own installation page, checked by `ExternalOpening`.
                  Button(title) { SystemActions.hooks.openURL(page) }
                }
                if let title = agent.signInTitle, let command = agent.signInCommand {
                  Button(title) { SystemActions.hooks.copy(command) }
                }
              }
            }
          }
        }
      }
    }
  }

  /// An option: its title, its control, and under it the problems, else the help.
  struct FormField<Content: View>: View {
    let title: String
    var isMissing = false
    var help: String?
    var issues: [String] = []
    let content: Content

    init(
      title: String, isMissing: Bool = false, help: String? = nil, issues: [String] = [],
      @ViewBuilder content: () -> Content
    ) {
      self.title = title
      self.isMissing = isMissing
      self.help = help
      self.issues = issues
      self.content = content()
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Text(title).font(.headline)
          if isMissing {
            Text(CreationWording.required).font(.caption).foregroundColor(.orange)
          }
          Spacer()
        }
        content
        ForEach(issues, id: \.self) { IssueText($0) }
        if issues.isEmpty, let help {
          Text(help).font(.caption).foregroundColor(.gray)
        }
      }
    }
  }

  struct IssueText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
      Text(text).font(.caption).foregroundColor(.red)
    }
  }
#endif
