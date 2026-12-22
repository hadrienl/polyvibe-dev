#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeDesktopComposition
  import VibePresentation

  /// Read under Observation by ModelMirror, including the page selected by another surface.
  struct SettingsSnapshot: Equatable {
    let groups: [SettingsSidebarGroup]
    let page: SettingsPage
    let sections: [SettingsFormSection]
    let names: [SettingsPage: String]

    @MainActor
    init(model: AppModel, archiveRules: ArchiveRulesForm) {
      groups = model.settingsGroups(hasPermissions: false, scope: .desktop)
      let pages = groups.flatMap(\.pages)
      page = pages.contains(model.settingsPage) ? model.settingsPage : .general
      sections =
        page == .archiveRules
        ? archiveRules.sections : SettingsForm.sections(of: page, model: model)
      names = Dictionary(uniqueKeysWithValues: pages.map { ($0, model.settingsTitle(for: $0)) })
    }
  }

  struct SettingsWindow: View {
    let shell: Shell
    @Environment(\.colorScheme) private var colorScheme
    @State var snapshot: ModelMirror<SettingsSnapshot>

    init(shell: Shell) {
      self.shell = shell
      _snapshot = State(wrappedValue: shell.settings)
    }

    var body: some View {
      VStack(spacing: 0) {
        NavigationSplitView {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              ForEach(snapshot.value.groups) { group in
                VStack(alignment: .leading, spacing: 4) {
                  if let title = group.title {
                    Text(String(localized: title)).font(.caption).foregroundColor(.gray)
                  }
                  ForEach(group.pages, id: \.self) { page in
                    Button(snapshot.value.names[page] ?? "") {
                      shell.environment.appModel.settingsPage = page
                    }
                    .disabled(snapshot.value.page == page)
                  }
                }
              }
              Spacer()
            }
            .padding(12)
          }
          .frame(minWidth: 220)
        } detail: {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              Text(snapshot.value.names[snapshot.value.page] ?? "").font(.title)
              if snapshot.value.page == .conversation {
                DesktopThemeWorkshop(workspace: shell.environment.appModel.conversations)
              }
              ForEach(snapshot.value.sections) { section in
                SettingsSectionView(section: section)
              }
              Spacer()
            }
            .padding(24)
          }
        }
      }
      .inspect(.onCreate) { NativeHooks.prepareSplitView($0) }
      .inspectWindow { NativeHooks.decorate(window: $0) }
      .onChange(of: colorScheme, initial: true) { report() }
      .onChange(of: snapshot.value) { report() }
      .onChange(of: snapshot.value.page, initial: true) {
        let rules = shell.environment.archiveRules
        guard snapshot.value.page == .archiveRules else {
          rules.closed()
          return
        }
        Task { await rules.opened() }
      }
      .onDisappear { [shell] in shell.environment.archiveRules.closed() }
    }

    private func report() {
      SettingsReport.write(snapshot: snapshot.value, dark: colorScheme == .dark)
    }
  }

  struct SettingsSectionView: View {
    let section: SettingsFormSection

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        if let title = section.title { Text(title.string).font(.headline) }
        ForEach(section.rows) { row in SettingsRowView(row: row) }
        if let footer = section.footer {
          Text(footer.string).font(.caption).foregroundColor(.gray)
        }
        Divider()
      }
    }
  }

  private struct SettingsChoice: Equatable, CustomStringConvertible {
    let option: SettingsOption
    var description: String { option.title.string }
  }

  private struct SettingsRowView: View {
    let row: SettingsRow
    @State private var entered = ""
    @State private var confirming = false
    @State private var pending: SettingsButton?

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        control
        if let detail = row.detail {
          Text(detail.string).font(.caption).foregroundColor(.gray)
        }
        if !row.buttons.isEmpty {
          HStack {
            ForEach(row.buttons) { button in
              Button(button.title.string) {
                if button.confirmation != nil {
                  pending = button
                  confirming = true
                } else {
                  button.perform()
                }
              }
              .disabled(!button.isEnabled)
            }
          }
        }
      }
      .disabled(!row.isEnabled)
      .alert(
        [pending?.confirmation?.title.string, pending?.confirmation?.message.string]
          .compactMap { $0 }.joined(separator: "\n\n"),
        isPresented: $confirming
      ) {
        Button(SettingsForm.cancelTitle.string) { pending = nil }
        Button(pending?.confirmation?.confirm.string ?? "") {
          pending?.perform()
          pending = nil
        }
      }
    }

    @ViewBuilder private var control: some View {
      switch row.control {
      case .toggle(let isOn, let set):
        Toggle(row.title.string, isOn: Binding(get: { isOn }, set: set))
          .toggleStyle(.checkbox)
      case .choice(let selection, let options, let set):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          Picker(
            of: options.map { SettingsChoice(option: $0) },
            selection: Binding(
              get: { options.first { $0.id == selection }.map { SettingsChoice(option: $0) } },
              set: { if let choice = $0 { set(choice.option.id) } })
          ).pickerStyle(.menu)
        }
      case .stepper(let value, let range, let set):
        HStack {
          Text(row.title.string)
          Button("−") { set(value - 1) }.disabled(value <= range.lowerBound)
          Text("\(value)")
          Button("+") { set(value + 1) }.disabled(value >= range.upperBound)
        }
      case .editor(let text, let set):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          TextEditor(text: Binding(get: { text }, set: set))
            .inspect(.afterUpdate) {
              ComposerInput.show($0, placeholder: "", isEditable: row.isEnabled)
            }
            .frame(minHeight: 160)
        }
      case .field(let text, let set):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          TextField(text: Binding(get: { text }, set: set))
        }
      case .entry(let placeholder, let submit, let perform):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          HStack {
            TextField(placeholder.string, text: $entered)
            Button(submit.string) { if perform(entered) { entered = "" } }
              .disabled(entered.isEmpty)
          }
        }
      case .value(let value):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          Text(value.string).foregroundColor(.gray)
        }
      case .swatch(let hex):
        HStack {
          if let value = UInt32(
            hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
          {
            Color(
              red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255
            ).frame(width: 24, height: 24)
          }
          Text(row.title.string)
        }
      case .text:
        if row.title.string.isEmpty {
          // Its buttons alone.
          EmptyView()
        } else if row.tone == .warning {
          Text(row.title.string).foregroundColor(.orange)
        } else {
          Text(row.title.string)
        }
      }
    }
  }
#endif
