#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// The switch of agent on Windows and Linux (#497): the Mac's `AgentSwitchSheet`, in the main
  /// area. Everything the switch will do is on it before it is done.
  struct AgentSwitchView: View {
    let screen: CreationScreen
    let form: AgentSwitchForm

    private var pending: AgentSwitchModel? { screen.model.pendingSwitch }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            Text(form.title).font(.title2)
            HStack(spacing: 8) {
              Text(AgentSwitchWording.now).font(.headline)
              Text(form.current).foregroundColor(.gray)
              Spacer()
            }
            FormField(title: AgentSwitchWording.switchTo) {
              VStack(alignment: .leading, spacing: 6) {
                if let notice = form.agentsNotice { Text(notice).foregroundColor(.gray) }
                AgentChoices(agents: form.agents) { id in
                  if let pending { Task { await pending.select(agent: id) } }
                }
                Button(CreationWording.detectAgain) {
                  if let pending { Task { await pending.refreshAgents(forceRefresh: true) } }
                }
                .disabled(form.isLoadingAgents)
              }
            }
            FormField(title: CreationWording.model) {
              ChoicePicker(choices: form.models, selection: form.selectedModel) {
                pending?.select(model: $0)
              }
              .disabled(form.models.count < 2)
            }
            if let warning = form.stopWarning { Text(warning).foregroundColor(.orange) }
            Text(form.continuity)
            if !form.contexts.isEmpty {
              FormField(title: AgentSwitchWording.conversation) {
                ChoicePicker(choices: form.contexts, selection: form.selectedContext) { id in
                  if let choice = AgentSwitchForm.context(id) { pending?.contextChoice = choice }
                }
              }
            }
            if let title = form.retryTitle {
              Toggle(
                title,
                isOn: Binding(
                  get: { form.retriesResume }, set: { pending?.retriesFailedResume = $0 })
              )
              .toggleStyle(.checkbox)
            }
            if let summary = form.summary { summaryField(summary) }
          }
          .padding(20)
          .frame(maxWidth: 760, alignment: .leading)
        }
        Divider()
        HStack(spacing: 8) {
          Spacer()
          Button(AgentSwitchWording.cancel) { cancel() }
          Button(form.confirmTitle) {
            Task { await screen.model.confirmAgentSwitch() }
          }
          .disabled(!form.canSwitch)
        }
        .padding(12)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .inspect(.onCreate) { element in
        NativeAccessibility.setLabel(form.accessibilityLabel, of: element)
        screen.register(element, as: .agentSwitch)
        NativeInput.observeKeys(of: element) { key in
          if key.name == .escape, key.isPlain {
            cancel()
            return true
          }
          // Ctrl+Enter, for the Mac's ⌘↩: Enter belongs to the summary being edited.
          guard key.name == .enter, key.control, !key.shift, !key.alt else { return false }
          Task { await screen.model.confirmAgentSwitch() }
          return true
        }
      }
    }

    private func cancel() {
      screen.model.cancelAgentSwitch()
      _ = screen.model.focusSession()
    }

    private func summaryField(_ summary: AgentSwitchForm.Summary) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(summary.title).font(.headline)
          Spacer()
          Text(summary.size).font(.caption).foregroundColor(summary.isTooLong ? .red : .gray)
          Button(AgentSwitchWording.regenerate) { pending?.regenerateSummary() }
            .disabled(!summary.isEdited)
        }
        TextEditor(
          text: Binding(
            get: { pending?.summaryText ?? "" }, set: { pending?.summaryText = $0 })
        )
        .frame(height: 220)
        ForEach(summary.notes, id: \.self) { note in
          Text(note).font(.caption).foregroundColor(summary.isTooLong ? .red : .gray)
        }
      }
    }
  }

  /// A switch or an action that did not happen, over the session it is about.
  struct FailureView: View {
    let notice: FailureNotice
    let model: AppModel

    var body: some View {
      HStack(spacing: 8) {
        if let text = notice.text { Text(text).foregroundColor(.orange) }
        Spacer()
        Button(notice.retryTitle) { model.retry(notice) }
        if let dismiss = notice.dismissTitle {
          Button(dismiss) { model.dismiss(notice) }
        }
      }
      .padding(12)
    }
  }
#endif
