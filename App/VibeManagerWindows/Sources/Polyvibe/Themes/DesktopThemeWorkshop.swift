#if os(Windows) || os(Linux)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  struct DesktopThemeWorkshop: View {
    private struct Snapshot: Equatable {
      let open: Bool
      let busy: Bool
      let ready: Bool
      let dark: Bool
      /// Whether what is described changes a version already on trial.
      let changes: Bool
      /// These two for the layout they ask for when the model changes them: their fields read the
      /// model itself.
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
        changes = !model.versions.isEmpty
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
          VStack(alignment: .leading, spacing: Look.medium) {
            description(changes: value.changes, isBusy: value.busy)
            HStack {
              let (light, dark) = (Self.words("Light"), DesktopThemeLabels.dark.string)
              Text(Self.words("For"))
              Spacer()
              Picker(
                of: [light, dark],
                selection: Binding(
                  get: { value.dark ? dark : light }, set: { model.targetDark = $0 == dark })
              )
              .spoken(Self.words("The mode the theme is made for"))
              .disabled(value.busy || value.canSave)
            }
            if value.ready && value.agents.isEmpty {
              Text(DesktopThemeLabels.noAgent.string).foregroundColor(.secondaryText)
              Button(DesktopThemeLabels.retry.string) { Task { await model.refreshOptions() } }
            }
            ForEach(value.agents, id: \.self) { name in
              SymbolButton(
                String(
                  localized: "Generate with \(name)", bundle: .target("VibeConversationUI")),
                symbol: .agent,
                // What the page is there for, until a theme is there to be saved. One button alone:
                // between several agents, none comes first.
                look: value.agents.count == 1 && !value.canSave ? .accent : .standard
              ) {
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
                text: Binding(get: { model.name }, set: model.editName)
              )
              .spoken(DesktopThemeLabels.name.string)
              SymbolButton(DesktopThemeLabels.save.string, look: .accent) {
                Task {
                  if let appearance = await model.save(into: workspace.appearance) {
                    workspace.appearance = appearance
                  }
                }
              }
            }
          }
          .padding(.horizontal, Look.rowPadding.horizontal)
          .padding(.vertical, Look.rowPadding.vertical)
          .frame(maxWidth: .infinity, alignment: .leading)
          .card()
        }
        if let message = value.problem { Text(message).foregroundColor(.warningText) }
      }
      // Leaving the page, or closing the window, drops the theme on trial, as on the Mac.
      .onDisappear { [workspace] in workspace.themes.close() }
    }

    /// The Mac's own words for it.
    private static func words(_ key: String.LocalizationValue) -> String {
      String(localized: key, bundle: .target("VibeConversationUI"))
    }

    /// Several lines, as on the Mac, under what they are for.
    private func description(changes: Bool, isBusy: Bool) -> some View {
      let model = workspace.themes
      let title =
        changes
        ? String(localized: "What should change?", bundle: .target("VibeConversationUI"))
        : DesktopThemeLabels.prompt.string
      let example =
        changes
        ? String(
          localized: "More contrast, a green accent, darker code…",
          bundle: .target("VibeConversationUI"))
        : String(
          localized: "A forest at night: moss greens, quiet, easy on the eyes…",
          bundle: .target("VibeConversationUI"))
      return VStack(alignment: .leading, spacing: 4) {
        Text(title)
        TextEditor(
          text: Binding(get: { model.prompt }, set: { model.prompt = $0 }), least: 84, most: 180
        ) { field in
          ComposerInput.show(field, placeholder: example, isEditable: !isBusy)
          NativeAccessibility.setLabel(title, of: field)
          #if os(Windows)
            NativeLook.makeBoxed(field)
          #endif
        }
        .disabled(isBusy)
      }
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
