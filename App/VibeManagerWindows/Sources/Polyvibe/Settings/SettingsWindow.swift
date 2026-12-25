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
    init(model: AppModel, archiveRules: ArchiveRulesForm, alertSounds: AlertSoundsForm) {
      groups = model.settingsGroups(hasPermissions: false, scope: .desktop)
      let pages = groups.flatMap(\.pages)
      page = model.shownSettingsPage(in: groups, scope: .desktop)
      sections =
        switch page {
        case .archiveRules: archiveRules.sections
        case .alertSounds: alertSounds.sections
        case .updates: model.updates.map(UpdatesForm.sections(of:)) ?? []
        default: SettingsForm.sections(of: page, model: model)
        }
      // Those of the sidebar, and the one reached from one of them.
      names = Dictionary(
        (pages + [page]).map { ($0, model.settingsTitle(for: $0)) }, uniquingKeysWith: { $1 })
    }
  }

  struct SettingsWindow: View {
    let shell: Shell
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chooseFile) private var chooseFile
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
                    Text(String(localized: title)).font(.ui(.caption))
                      .foregroundColor(.secondaryText)
                  }
                  ForEach(group.pages, id: \.self) { page in
                    Button(
                      snapshot.value.names[page] ?? "",
                      spoken: SpokenState.selected(
                        snapshot.value.names[page] ?? "",
                        (snapshot.value.page.parent ?? snapshot.value.page) == page)
                    ) {
                      shell.environment.appModel.settingsPage = page
                    }
                    .disabled((snapshot.value.page.parent ?? snapshot.value.page) == page)
                  }
                }
              }
              Spacer()
            }
            .padding(12)
          }
          .frame(minWidth: 220)
        } detail: {
          SettingsPageFrame {
            VStack(alignment: .leading, spacing: 20) {
              if let parent = snapshot.value.page.parent {
                Button("‹ " + AvatarPageWording.back, spoken: AvatarPageWording.back) {
                  shell.environment.appModel.settingsPage = parent
                }
              }
              Text(snapshot.value.names[snapshot.value.page] ?? "").font(.ui(.title))
              if snapshot.value.page == .avatars, let avatars = shell.avatars {
                AvatarsPage(screen: avatars)
              }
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
      .inspectWindow {
        NativeHooks.decorate(window: $0)
        NativeHooks.fitContent(of: $0)
        SettingsQuestion.attach($0)
        shell.avatars?.window = $0
        shell.environment.alertSounds.chooseDestination = { [weak window = $0] name, chosen in
          ArchiveDestination.choose(over: window, named: name, kind: "WAV", chosen)
        }
      }
      .onChange(of: colorScheme, initial: true) { report() }
      .onChange(of: snapshot.value) { report() }
      .onChange(of: snapshot.value.page, initial: true) {
        let environment = shell.environment
        let page = snapshot.value.page
        if page != .archiveRules { environment.archiveRules.closed() }
        environment.alertSounds.chooseFile = { [chooseFile] title in
          await chooseFile(title: title, allowSelectingDirectories: false)
        }
        environment.appModel.agentExecutables?.chooseFile = { [chooseFile] title in
          await chooseFile(title: title, allowSelectingDirectories: false)
        }
        environment.appModel.agentExecutables?.copy = { SystemActions.hooks.copy($0) }
        Task {
          switch page {
          case .archiveRules: await environment.archiveRules.opened()
          case .alertSounds: await environment.alertSounds.opened()
          case .requests: await environment.appModel.refreshNotificationPermission()
          default: break
          }
        }
      }
      .onDisappear { [shell] in
        SettingsQuestion.closed()
        shell.environment.archiveRules.closed()
      }
    }

    private func report() {
      SettingsReport.write(snapshot: snapshot.value, dark: colorScheme == .dark)
    }
  }

  /// What holds any page of the settings (#828): it takes the width it is given and never asks the
  /// window for more. On GTK, content wider than the window makes SwiftCrossUI and GTK resize it in
  /// turn without end, down to its title bar, a processor busy. A page is laid out at the width there
  /// is; one that cannot be that narrow scrolls sideways.
  private struct SettingsPageFrame<Page: View>: View {
    /// The size of the last layout proposed: read once it is drawn, it is the final one.
    @MainActor
    private final class Proposal {
      var size = ViewSize(0, 0)
    }

    let page: () -> Page
    @State private var proposal = Proposal()
    /// The size drawn, not the one the reader is given: a view that scrolls sideways has its content
    /// laid out once for all the widths tried in one update, the split view's narrowest included.
    /// At first, about what a new window leaves beside the list.
    @State private var drawn = ViewSize(740, 0)

    init(@ViewBuilder page: @escaping () -> Page) { self.page = page }

    var body: some View {
      GeometryReader { [proposal, drawn] proxy in
        let _ = proposal.size = proxy.size
        // One view that scrolls both ways, not one in another: the wheel goes where it should.
        ScrollView([.horizontal, .vertical]) {
          // At its own height whatever is left under it: a text editor would take it.
          page()
            .fixedSize(horizontal: false, vertical: true)
            .frame(
              minWidth: drawn.width, idealWidth: drawn.width, minHeight: drawn.height,
              alignment: .top)
        }
      }
      .inspect(.afterUpdate) { [proposal] _ in
        guard proposal.size != drawn else { return }
        NativeHooks.afterIdle {
          if drawn != proposal.size { drawn = proposal.size }
        }
      }
    }
  }

  struct SettingsSectionView: View {
    let section: SettingsFormSection

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        if let title = section.title { Text(title.string).font(.ui(.headline)) }
        ForEach(section.rows) { row in SettingsRowView(row: row) }
        if let footer = section.footer {
          Text(footer.string).font(.ui(.caption)).foregroundColor(.secondaryText)
        }
        Divider()
      }
    }
  }

  private struct SettingsChoice: Equatable, CustomStringConvertible {
    let option: SettingsOption
    /// A menu is as wide as its longest line: a free name is cut, never a text of the application.
    var description: String { option.menuTitle }
  }

  private struct SettingsRowView: View {
    let row: SettingsRow
    @State private var entered = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        control
        if let detail = row.detail {
          Text(detail.string).font(.ui(.caption)).foregroundColor(.secondaryText)
        }
        ForEach(row.buttonLines) { line in
          HStack {
            // One after the other, not in equal shares of the row's own width, where SwiftCrossUI cut
            // the shorter title of two. The last ones first: a template's own name gives way.
            ForEach(Array(line.buttons.enumerated()), id: \.element.id) { index, button in
              Button(button.title.string, spoken: spokenTitle(of: button)) {
                SettingsQuestion.press(button)
              }
              .disabled(!button.isEnabled)
              .layoutPriority(Double(index))
            }
            // The row is as wide as the page: a title of one letter, narrower than "…", stays whole.
            Spacer()
          }
        }
      }
      .disabled(!row.isEnabled)
    }

    /// A button of a row that names something says what it acts on: a list has one "Remove" a row.
    private func spokenTitle(of button: SettingsButton) -> String {
      let (title, subject) = (button.title.string, row.title.string)
      return subject.isEmpty || title.contains(subject) ? title : "\(title), \(subject)"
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
          ).pickerStyle(.menu).spoken(row.title.string)
        }
      case .stepper(let value, let range, let set):
        HStack {
          Text(row.title.string)
          Button("−", spoken: SpokenState.decrease("\(row.title.string), \(value)")) {
            set(value - 1)
          }
          .disabled(value <= range.lowerBound)
          Text("\(value)")
          Button("+", spoken: SpokenState.increase("\(row.title.string), \(value)")) {
            set(value + 1)
          }
          .disabled(value >= range.upperBound)
        }
      case .editor(let text, let set):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          TextEditor(text: Binding(get: { text }, set: set))
            .inspect(.afterUpdate) {
              ComposerInput.show($0, placeholder: "", isEditable: row.isEnabled)
              NativeAccessibility.setLabel(row.title.string, of: $0)
            }
            .frame(minHeight: 160)
        }
      case .field(let text, let set):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          TextField(text: Binding(get: { text }, set: set)).spoken(row.title.string)
        }
      case .entry(let placeholder, let submit, let perform):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          HStack {
            TextField(placeholder.string, text: $entered).spoken(row.title.string)
            Button(submit.string) { if perform(entered) { entered = "" } }
              .disabled(entered.isEmpty)
          }
        }
      case .value(let value):
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title.string)
          Text(value.string).foregroundColor(.secondaryText)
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
          Text(row.title.string).foregroundColor(.warningText)
        } else {
          Text(row.title.string)
        }
      }
    }
  }
#endif
