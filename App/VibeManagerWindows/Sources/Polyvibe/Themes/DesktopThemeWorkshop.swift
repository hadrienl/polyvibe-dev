#if os(Windows) || os(Linux)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibePresentation

  struct DesktopThemeWorkshop: View {
    private struct Snapshot: Equatable {
      let open: Bool
      let busy: Bool
      let ready: Bool
      let dark: Bool
      let prompt: String
      let name: String
      let agents: [String]
      let canSave: Bool
      let canGenerate: Bool
      let problem: String?

      @MainActor init(_ model: ConversationThemesModel) {
        open = model.isOpen
        busy = model.isGenerating
        ready = model.optionsLoaded
        dark = model.targetDark
        prompt = model.prompt
        name = model.name
        agents = model.options.map { $0.descriptor.displayName }
        canSave = model.canSave
        canGenerate = model.canGenerate
        problem = model.problem.map { String(localized: $0.message) }
      }
    }

    private let workspace: ConversationWorkspace
    @State private var state: ModelMirror<Snapshot>
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chooseFile) private var chooseFile

    init(workspace: ConversationWorkspace) {
      self.workspace = workspace
      _state = State(wrappedValue: ModelMirror { Snapshot(workspace.themes) })
    }

    var body: some View {
      let model = workspace.themes
      let value = state.value
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Button(DesktopThemeLabels.create.string) {
            model.toggle(systemIsDark: colorScheme == .dark)
          }
          // Measured first: in equal shares, SwiftCrossUI cut the shorter of the two titles.
          .layoutPriority(1)
          Button(DesktopThemeLabels.importTheme.string) { Task { await importTheme() } }
        }
        if value.open {
          Toggle(
            DesktopThemeLabels.dark.string,
            isOn: Binding(get: { value.dark }, set: { model.targetDark = $0 })
          )
          .disabled(value.busy || value.canSave)
          TextField(
            DesktopThemeLabels.prompt.string,
            text: Binding(get: { value.prompt }, set: { model.prompt = $0 })
          )
          .spoken(DesktopThemeLabels.prompt.string)
          if value.ready && value.agents.isEmpty {
            Text(DesktopThemeLabels.noAgent.string)
            Button(DesktopThemeLabels.retry.string) { Task { await model.refreshOptions() } }
          }
          ForEach(value.agents, id: \.self) { name in
            Button(name) {
              if let option = model.options.first(where: { $0.descriptor.displayName == name }) {
                model.generate(with: option)
              }
            }.disabled(!value.canGenerate)
          }
          if value.busy {
            Button(DesktopThemeLabels.cancel.string) { model.cancel() }
          }
          if value.canSave {
            TextField(
              DesktopThemeLabels.name.string,
              text: Binding(get: { value.name }, set: model.editName)
            )
            .spoken(DesktopThemeLabels.name.string)
            Button(DesktopThemeLabels.save.string) {
              Task {
                if let appearance = await model.save(into: workspace.appearance) {
                  workspace.appearance = appearance
                }
              }
            }
          }
        }
        if let message = value.problem { Text(message) }
      }
      // Leaving the page, or closing the window, drops the theme on trial, as on the Mac.
      .onDisappear { [workspace] in workspace.themes.close() }
    }

    private func importTheme() async {
      guard
        let url = await chooseFile(
          title: DesktopThemeLabels.importTheme.string, allowSelectingDirectories: false)
      else { return }
      let name = url.lastPathComponent
      switch ChosenArchive.contents(of: url) {
      case .success(let bytes):
        if let appearance = await workspace.themes.importArchive(
          bytes, named: name, appearance: { workspace.appearance })
        {
          workspace.appearance = appearance
        }
      case .failure(.tooLarge): workspace.themes.refuseImport(name, .tooLarge)
      case .failure(.unreadable): workspace.themes.refuseImport(name, .notATheme)
      }
    }
  }
#endif
