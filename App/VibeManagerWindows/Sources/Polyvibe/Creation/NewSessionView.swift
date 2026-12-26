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
          Text(name).font(.ui(.title2))
          HStack(spacing: 8) {
            ProgressView()
            Text(progress).foregroundColor(.secondaryText)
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
          Text(CreationWording.hooksTitle(request.agentName)).font(.ui(.title2))
          Text(CreationWording.hooksReason(request.agentName))
          Text(CreationWording.hooksApproval(request.agentName)).foregroundColor(.secondaryText)
          Button(
            (showsCommands ? "▾ " : "▸ ") + CreationWording.hooksCommands,
            spoken: SpokenState.expanded(CreationWording.hooksCommands, showsCommands)
          ) {
            showsCommands.toggle()
          }
          if showsCommands {
            Text(request.commands.joined(separator: "\n\n"))
              .font(.ui(.scaled(.caption, design: .monospaced)))
          }
          Text(CreationWording.hooksLater).font(.ui(.caption)).foregroundColor(.secondaryText)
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
    /// What is chosen, which a text over the menu says to the eye only.
    let title: String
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
      .spoken(title)
    }
  }

  /// The new session's draft on Windows and Linux (#497): the Mac's `NewSessionDraftView`, its
  /// options above and its prompt at the foot. Nothing is stored and nothing runs before Create.
  struct NewSessionView: View {
    let screen: CreationScreen
    let form: NewSessionForm
    @State private var showsMoreOptions = false

    /// The options and the prompt are one column, in the middle of the page.
    private static let width = 868.0

    private var showsOptions: Bool {
      showsMoreOptions || !form.ticket.isEmpty || form.selectedTheme != nil
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text(CreationWording.newSession).font(.ui(.title2))
            Text(CreationWording.nothingStarts).font(.ui(.caption)).foregroundColor(.secondaryText)
          }
          Spacer()
          SymbolButton(CreationWording.discard, symbol: .dismiss, look: .subtle) {
            screen.model.discardNewSessionDraft()
          }
          .disabled(form.isSubmitting)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: Self.width)
        .frame(maxWidth: .infinity)
        // At the whole width: SwiftCrossUI takes the scroll bar's from its content, though Windows
        // draws it over, and the card stood off the composer's line.
        GeometryReader { proxy in
          ScrollView {
            options
              .padding(20)
              .card()
              .padding(.horizontal, 24)
              .padding(.bottom, 12)
              .frame(maxWidth: Self.width)
              .frame(maxWidth: .infinity)
              .disabled(form.isSubmitting)
              .frame(width: proxy.size.width.isFinite ? proxy.size.width : nil)
          }
        }
        // Where the options go under, when they are longer than the window.
        Hairline()
        composer
          .padding(.horizontal, 24)
          .padding(.top, 12)
          .padding(.bottom, 12)
          .frame(maxWidth: Self.width)
          .frame(maxWidth: .infinity)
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
      VStack(alignment: .leading, spacing: 14) {
        FormField(title: CreationWording.sessionName, issues: form.nameIssues) {
          field(
            .name, CreationWording.sessionName, form.namePlaceholder, get: { $0.draft.name },
            set: { $0.draft.name = $1 })
        }
        template
        Hairline()
        folder
        Hairline()
        agent
        modelAndEffort
        Hairline()
        moreOptions
      }
    }

    /// A one-line field of the draft, read from the model itself: typing never waits for the view.
    private func field(
      _ name: CreationScreen.Field, _ title: String, _ placeholder: String,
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
      // Two templates may have a field of the same name under another title.
      .inspect([.onCreate, .afterUpdate]) { element in
        NativeAccessibility.setLabel(title, of: element)
        guard screen.register(element, as: name) else { return }
        NativeInput.observeKeys(of: element) { key in
          if key.name == .enter { screen.hearTyped(in: name) }
          return screen.lineKey(key)
        }
      }
    }

    private var template: some View {
      VStack(alignment: .leading, spacing: 12) {
        FormField(title: CreationWording.template, help: form.templateHelp) {
          HStack(spacing: 8) {
            ChoicePicker(
              title: CreationWording.template, choices: form.templates,
              selection: form.selectedTemplate, current: live(\.selectedTemplate)
            ) {
              screen.selectTemplate($0)
            }
            Button(CreationWording.manageTemplates) { screen.manageTemplates() }
            Spacer()
          }
        }
        if form.isTemplateStale {
          HStack(spacing: 8) {
            Text(CreationWording.templateChanged).font(.ui(.caption))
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
              multilineField(templateField.id, templateField.label)
            } else {
              field(
                .template(templateField.id), templateField.label, templateField.help,
                get: { $0.value(for: templateField.id) },
                set: { $0.setValue($1, for: templateField.id) })
            }
          }
        }
      }
    }

    private func multilineField(_ name: String, _ title: String) -> some View {
      let screen = screen
      return TextEditor(
        text: screen.text(
          of: .template(name), get: { screen.draft?.value(for: name) ?? "" },
          set: { text in screen.edit { $0.setValue(text, for: name) } })
      )
      .inspect([.onCreate, .afterUpdate]) { element in
        NativeAccessibility.setLabel(title, of: element)
        guard screen.register(element, as: .template(name)) else { return }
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
        VStack(alignment: .leading, spacing: 2) {
          ForEach(form.folders) { folder in
            HStack(spacing: 4) {
              ChoiceRow(
                title: folder.name, detail: folder.missing ?? folder.location, symbol: .folder,
                isSelected: folder.isSelected, isFailing: folder.missing != nil
              ) {
                choose(folder)
              }
              .disabled(folder.missing != nil)
              SymbolButton(
                CreationWording.removeFromRecents, symbol: .dismiss, look: .subtle,
                showsTitle: false,
                spoken: "\(CreationWording.removeFromRecents): \(folder.name)"
              ) {
                forget(folder)
              }
            }
          }
          if let more = form.moreFolders {
            SymbolButton(more, look: .subtle) { screen.draft?.isShowingMoreFolders.toggle() }
          }
          HStack(spacing: 8) {
            field(
              .folder, CreationWording.workingFolder, CreationWording.chooseFolder,
              get: { $0.draft.workingDirectoryPath ?? "" },
              set: { $0.draft.workingDirectoryPath = $1.isEmpty ? nil : $1 })
            Button(CreationWording.choose) { screen.chooseFolder() }
          }
          .padding(.top, 4)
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
            Text(notice).foregroundColor(.secondaryText)
          }
          AgentChoices(
            agents: form.agents, model: screen.model,
            detected: { await screen.draft?.refreshAgents(forceRefresh: false) }
          ) { id in
            if let draft = screen.draft { Task { await draft.select(agent: id) } }
          }
          SymbolButton(CreationWording.detectAgain, symbol: .refresh, look: .subtle) {
            if let draft = screen.draft {
              Task { await draft.refreshAgents(forceRefresh: true) }
            }
          }
          .disabled(form.isLoadingAgents)
        }
      }
    }

    private var modelAndEffort: some View {
      VStack(alignment: .leading, spacing: 14) {
        FormField(title: CreationWording.model, help: form.modelHelp, issues: form.modelIssues) {
          ChoicePicker(
            title: CreationWording.model, choices: form.models,
            selection: form.selectedModel, current: live(\.selectedModel)
          ) {
            screen.selectModel($0)
          }
          .disabled(form.models.count < 2)
        }
        if !form.efforts.isEmpty {
          FormField(title: CreationWording.effort) {
            ChoicePicker(
              title: CreationWording.effort, choices: form.efforts,
              selection: form.selectedEffort, current: live(\.selectedEffort)
            ) { level in
              screen.edit { $0.draft.effort = level }
            }
          }
        }
      }
    }

    private var moreOptions: some View {
      VStack(alignment: .leading, spacing: 12) {
        SymbolButton(
          CreationWording.moreOptions, symbol: showsOptions ? .open : .closed, look: .subtle,
          spoken: SpokenState.expanded(CreationWording.moreOptions, showsOptions)
        ) {
          showsMoreOptions.toggle()
        }
        if showsOptions {
          FormField(title: CreationWording.ticket, help: CreationWording.ticketHelp) {
            field(
              .ticket, CreationWording.ticket, "https://github.com/owner/repo/issues/12",
              get: { $0.draft.ticketText }, set: { $0.draft.ticketText = $1 })
          }
          FormField(title: CreationWording.theme) {
            ChoicePicker(
              title: CreationWording.theme, choices: form.themes,
              selection: form.selectedTheme, current: live(\.selectedTheme)
            ) { theme in
              screen.edit { $0.chooseConversationTheme(theme) }
            }
          }
        }
      }
    }

    // MARK: - Prompt

    private var composer: some View {
      VStack(alignment: .leading, spacing: 6) {
        CommandSuggestions(matches: form.suggestions, selected: form.selectedSuggestion) { match in
          screen.edit { $0.insertCommand(match.command) }
          screen.focus(.prompt)
        }
        // The prompt and what it is sent with in one card, as in a conversation.
        VStack(alignment: .leading, spacing: 4) {
          message
          buttons
        }
        .padding(6)
        .card()
        ForEach(form.promptIssues, id: \.self) { IssueText($0) }
        if let status = form.status {
          Text(status).font(.ui(.caption))
            .foregroundColor(form.statusTone == .warning ? .warningText : .secondaryText)
        } else {
          Text(CreationWording.keys).font(.ui(.caption)).foregroundColor(.secondaryText)
        }
      }
    }

    @ViewBuilder
    private var message: some View {
      VStack(alignment: .leading, spacing: 4) {
        if let rendered = form.rendered {
          HStack {
            Text(rendered.caption).font(.ui(.caption)).foregroundColor(.secondaryText)
            Spacer()
            Button(CreationWording.editAsText) {
              screen.edit { $0.editAsText() }
              screen.focus(.prompt)
            }
          }
          ScrollView { Text(rendered.text) }.frame(height: 96)
        } else {
          AttachedFiles(files: form.attachments) { file in
            screen.edit { $0.removeAttachment(file) }
          }
          prompt
        }
      }
    }

    private var buttons: some View {
      HStack(spacing: 8) {
        SymbolButton(
          CreationWording.attachFiles, symbol: .attach, look: .subtle, showsTitle: false
        ) {
          attachFiles()
        }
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
          Text(summary).font(.ui(.caption)).foregroundColor(.secondaryText).lineLimit(1)
        }
        Spacer()
        Button(CreationWording.addToToDo) { screen.send(launching: false) }
          .disabled(!form.canSubmit)
        SymbolButton(CreationWording.createAndLaunch, symbol: .send, look: .accent) {
          screen.send(launching: true)
        }
        .help(CreationWording.keys)
        .disabled(!form.canSubmit)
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
        ComposerInput.frame(element, placeholder: CreationWording.promptPlaceholder)
        screen.register(element, as: .prompt)
        NativeAccessibility.setLabel(CreationWording.initialPrompt, of: element)
        NativeInput.observeKeys(of: element) { screen.promptKey($0) }
      }
      .frame(height: 84)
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
    let model: AppModel
    /// Reads the agents again once a program was chosen.
    let detected: @MainActor () async -> Void
    let select: @MainActor (String) -> Void
    @Environment(\.chooseFile) private var chooseFile

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(agents) { agent in
          VStack(alignment: .leading, spacing: 4) {
            ChoiceRow(
              title: agent.name, detail: agent.detail, symbol: .agent,
              isSelected: agent.isSelected, isFailing: !agent.isUsable
            ) {
              select(agent.id)
            }
            .disabled(!agent.isUsable)
            if agent.installationPage != nil || agent.signInCommand != nil
              || agent.chooseTitle != nil
            {
              HStack(spacing: 8) {
                if let title = agent.installTitle, let page = agent.installationPage {
                  // Opens outside: the agent's own installation page, checked by `ExternalOpening`.
                  Button(title) { SystemActions.hooks.openURL(page) }
                }
                if let title = agent.signInTitle, let command = agent.signInCommand {
                  Button(title) { SystemActions.hooks.copy(command) }
                }
                if let title = agent.chooseTitle {
                  Button(title) { choose(for: agent.id) }
                }
                Spacer()
              }
              .padding(.leading, 28)
              .padding(.bottom, 4)
            }
          }
        }
      }
    }

    private func choose(for agent: String) {
      Task { @MainActor in
        await model.chooseAgentExecutable(for: AgentProviderID(agent)) { [chooseFile] title in
          await chooseFile(title: title, allowSelectingDirectories: false)
        }
        await detected()
      }
    }
  }

  /// An option: its title on the left, its control beside it, and under it the problems, else the
  /// help.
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
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
          if isMissing {
            Text(CreationWording.required).font(.ui(.caption)).foregroundColor(.warningText)
          }
        }
        .padding(.top, 6)
        .frame(width: 150, alignment: .leading)
        VStack(alignment: .leading, spacing: 5) {
          content
          ForEach(issues, id: \.self) { IssueText($0) }
          if issues.isEmpty, let help {
            Text(help).font(.ui(.caption)).foregroundColor(.secondaryText)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  struct IssueText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
      Text(text).font(.ui(.caption)).foregroundColor(.errorText)
    }
  }
#endif
