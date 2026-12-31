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
    @State private var presence = SettingsPresence.shared
    #if os(Windows)
      @State private var titleBar = TitleBarParts()
    #endif

    init(shell: Shell) {
      self.shell = shell
      _snapshot = State(wrappedValue: shell.settings)
    }

    var body: some View {
      VStack(spacing: 0) {
        #if os(Windows)
          PlainTitleBar(parts: titleBar, title: SettingsForm.windowTitle.string)
        #endif
        NavigationSplitView {
          NavigationList(
            navigationLines, selected: Self.lineID(shownInList),
            name: SettingsForm.windowTitle.string
          ) { [shell] id in
            let pages = shell.settings.value.groups.flatMap(\.pages)
            guard let page = pages.first(where: { Self.lineID($0) == id }) else { return }
            shell.environment.appModel.settingsPage = page
          }
          .padding(.top, 8)
          .frame(minWidth: Look.settingsSidebarWidth)
          .surface(.sidebar)
        } detail: {
          SettingsPageFrame {
            if presence.isShown { page }
          }
          .surface(.content)
        }
      }
      .surface(.window)
      .inspect(.onCreate) {
        NativeHooks.prepareSplitView($0, sidebarWidth: Look.settingsSidebarWidth)
      }
      .inspectWindow { [isDark = colorScheme == .dark] in
        #if os(Windows)
          guard !presence.isClosed($0) else { return }
        #endif
        NativeHooks.decorate(window: $0)
        #if os(Windows)
          WindowPlacement.showIcon(on: $0)
          titleBar.attach(to: $0)
          titleBar.dress($0, isDark: isDark)
          presence.keep($0) { [shell] in Self.closed(shell) }
          presence.drawn()
        #else
          _ = isDark
        #endif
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
        prepare()
      }
      // Shown again: at the page it was left at.
      .onChange(of: presence.isShown) {
        if presence.isShown { prepare() }
      }
      .onDisappear { [shell] in Self.closed(shell) }
    }

    /// The window is closed, or hidden.
    private static func closed(_ shell: Shell) {
      SettingsQuestion.closed()
      shell.environment.archiveRules.closed()
    }

    private var page: some View {
      VStack(alignment: .leading, spacing: Look.large) {
        if let parent = snapshot.value.page.parent {
          SymbolButton(AvatarPageWording.back, symbol: .back, look: .subtle) {
            shell.environment.appModel.settingsPage = parent
          }
        }
        Text(snapshot.value.names[snapshot.value.page] ?? "").font(.ui(.title))
        if snapshot.value.page == .avatars, let avatars = shell.avatars {
          AvatarsPage(screen: avatars)
        }
        ForEach(snapshot.value.sections) { section in
          if snapshot.value.page == .conversation, section.id == "theme" {
            // Another theme, under those there are: with them, as on the Mac.
            VStack(alignment: .leading, spacing: Look.medium) {
              ConversationPreview(workspace: shell.environment.appModel.conversations)
              SettingsSectionView(section: section)
              DesktopThemeWorkshop(workspace: shell.environment.appModel.conversations)
            }
          } else {
            SettingsSectionView(section: section)
          }
        }
        Spacer()
      }
      .padding(Look.pageMargin)
      .frame(maxWidth: Look.pageWidth)
    }

    /// What the page shown needs, each time it is.
    private func prepare() {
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

    /// The page of the list the one shown was opened from.
    private var shownInList: SettingsPage { snapshot.value.page.parent ?? snapshot.value.page }

    private static func lineID(_ page: SettingsPage) -> String { String(describing: page) }

    private var navigationLines: [NavigationLine] {
      snapshot.value.groups.flatMap { group in
        let title = group.title.map {
          NavigationLine(id: "group " + group.id, title: String(localized: $0), symbol: nil)
        }
        return [title].compactMap { $0 }
          + group.pages.map { page in
            NavigationLine(
              id: Self.lineID(page), title: snapshot.value.names[page] ?? "", symbol: Symbol(page))
          }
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
    /// At first, what a new window leaves beside the list: any other width shows, the page moving a
    /// moment after it opens.
    @State private var drawn = ViewSize(
      Double(Look.settingsSize.width - Look.settingsSidebarWidth), 0)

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

  /// A group of settings (#881): on Windows a card per setting, on GNOME one card for them all.
  struct SettingsSectionView: View {
    let section: SettingsFormSection

    var body: some View {
      VStack(alignment: .leading, spacing: Look.small) {
        if let title = section.title { Text(title.string).font(.ui(.headline)) }
        if !section.rows.isEmpty {
          #if os(Windows)
            VStack(alignment: .leading, spacing: Look.rowSpacing) {
              ForEach(section.rows) { row in
                if row.isBare {
                  BareSettingsRow(row: row)
                } else {
                  SettingsRowView(row: row).card()
                }
              }
            }
          #else
            ForEach(section.cards) { card in
              if card.rows[0].isBare {
                BareSettingsRow(row: card.rows[0])
              } else {
                VStack(alignment: .leading, spacing: Look.rowSpacing) {
                  ForEach(card.rows) { row in
                    if row.id != card.rows.first?.id { Hairline() }
                    SettingsRowView(row: row)
                  }
                }
                .card()
              }
            }
          #endif
        }
        if let footer = section.footer {
          Text(footer.string).font(.ui(.caption)).foregroundColor(.secondaryText)
        }
      }
    }
  }

  extension SettingsRow {
    /// A button under its own name, or a sentence: neither is a setting, and a card around it says
    /// it is one.
    fileprivate var isBare: Bool { command != nil || isSentence }

    /// The one button of a row that says nothing more than it does.
    fileprivate var command: SettingsButton? {
      guard case .text = control, detail == nil, buttons.count == 1,
        title.string.isEmpty || buttons[0].title.string == title.string
      else { return nil }
      return buttons[0]
    }

    private var isSentence: Bool {
      guard case .text = control else { return false }
      return detail == nil && buttons.isEmpty && !title.string.isEmpty
    }
  }

  /// The rows of a section between two bare ones: on GNOME, a card.
  private struct SettingsCard: Identifiable {
    var rows: [SettingsRow]
    var id: String { rows[0].id }
  }

  extension SettingsFormSection {
    fileprivate var cards: [SettingsCard] {
      rows.reduce(into: []) { cards, row in
        if row.isBare || cards.last?.rows[0].isBare != false {
          cards.append(SettingsCard(rows: [row]))
        } else {
          cards[cards.count - 1].rows.append(row)
        }
      }
    }
  }

  private struct BareSettingsRow: View {
    let row: SettingsRow

    var body: some View {
      if let button = row.command {
        Button(button.title.string) { SettingsQuestion.press(button) }
          .disabled(!button.isEnabled || !row.isEnabled)
      } else {
        Text(row.title.string).font(.ui(.caption))
          .foregroundColor(row.tone == .warning ? .warningText : .secondaryText)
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

    /// A free name, a theme's or a model's, can be longer than the page is wide: its menu is under
    /// the title then, which would be left a letter a line beside it.
    private var isWideChoice: Bool {
      guard case .choice(_, let options, _) = row.control else { return false }
      return options.contains {
        guard case .verbatim = $0.title else { return false }
        return $0.menuTitle.count > 32
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: Look.small) {
        if !hasOnlyButtons {
          HStack(spacing: Look.medium) {
            if case .swatch(let hex) = row.control { swatch(hex) }
            if let symbol = row.symbolName.flatMap({ Symbol(session: $0) }) { SymbolView(symbol) }
            VStack(alignment: .leading, spacing: 2) {
              title
              if case .value(let value) = row.control, !value.string.isEmpty {
                Text(value.string).font(.ui(.caption)).foregroundColor(.secondaryText)
              }
              if let detail = row.detail {
                Text(detail.string).font(.ui(.caption)).foregroundColor(.secondaryText)
              }
            }
            Spacer(minLength: 0)
            // At its own size first: the words take what is left, on as many lines as they need.
            HStack(spacing: Look.small) {
              if !isWideChoice { trailingControl }
              if let button = trailingButton { view(of: button) }
            }
            .layoutPriority(1)
          }
        }
        if isWideChoice { trailingControl }
        wideControl
        if trailingButton == nil {
          ForEach(row.buttonLines) { line in
            HStack(spacing: Look.small) {
              // One after the other, not in equal shares of the row's own width, where SwiftCrossUI
              // cut the shorter title of two. The last ones first: a template's own name gives way.
              ForEach(Array(line.buttons.enumerated()), id: \.element.id) { index, button in
                view(of: button).layoutPriority(Double(index))
              }
              // The row is as wide as the page: a title of one letter, narrower than "…", stays
              // whole.
              Spacer(minLength: 0)
            }
          }
        }
      }
      .padding(.horizontal, Look.rowPadding.horizontal)
      .padding(.vertical, Look.rowPadding.vertical)
      .frame(maxWidth: .infinity, alignment: .leading)
      .disabled(!row.isEnabled)
    }

    /// Nothing over its buttons: no empty line there, nor a name its first button has already.
    private var hasOnlyButtons: Bool {
      guard case .text = row.control, row.detail == nil else { return false }
      return row.title.string.isEmpty || row.buttons.first?.title.string == row.title.string
    }

    /// The one button of a row that says something, at its end as a control would be.
    private var trailingButton: SettingsButton? {
      let buttons = row.buttonLines.flatMap(\.buttons)
      guard buttons.count == 1, !row.title.string.isEmpty else { return nil }
      return switch row.control {
      case .text, .value, .swatch: buttons[0]
      default: nil
      }
    }

    private func view(of button: SettingsButton) -> some View {
      Button(button.title.string, spoken: spokenTitle(of: button)) {
        SettingsQuestion.press(button)
      }
      .disabled(!button.isEnabled)
    }

    @ViewBuilder private var title: some View {
      if !row.title.string.isEmpty {
        if row.tone == .warning {
          Text(row.title.string).foregroundColor(.warningText)
        } else if !row.isEnabled {
          Text(row.title.string).foregroundColor(.secondaryText)
        } else {
          Text(row.title.string)
        }
      }
    }

    /// A button of a row that names something says what it acts on: a list has one "Remove" a row.
    private func spokenTitle(of button: SettingsButton) -> String {
      let (title, subject) = (button.title.string, row.title.string)
      // "No templates yet." names nothing.
      if let last = subject.last, ".。।".contains(last) { return title }
      return subject.isEmpty || title.contains(subject) ? title : "\(title), \(subject)"
    }

    /// What fits at the end of the row.
    @ViewBuilder private var trailingControl: some View {
      switch row.control {
      case .toggle(let isOn, let set):
        Toggle(row.title.string, isOn: Binding(get: { isOn }, set: set))
          .toggleStyle(.switch).labelsHidden()
      case .choice(let selection, let options, let set):
        Picker(
          of: options.map { SettingsChoice(option: $0) },
          selection: Binding(
            get: { options.first { $0.id == selection }.map { SettingsChoice(option: $0) } },
            set: { if let choice = $0 { set(choice.option.id) } })
        ).pickerStyle(.menu).spoken(row.title.string)
      case .stepper(let value, let range, let set):
        HStack(spacing: 4) {
          // Said by the title already, in most of them.
          if !row.title.string.contains("\(value)") { Text("\(value)").padding(.trailing, 4) }
          SymbolButton(
            "", symbol: .remove, showsTitle: false,
            spoken: SpokenState.decrease("\(row.title.string), \(value)")
          ) { set(value - 1) }
          .disabled(value <= range.lowerBound)
          SymbolButton(
            "", symbol: .add, showsTitle: false,
            spoken: SpokenState.increase("\(row.title.string), \(value)")
          ) { set(value + 1) }
          .disabled(value >= range.upperBound)
        }
      default:
        EmptyView()
      }
    }

    /// What takes the row's width, under its title.
    @ViewBuilder private var wideControl: some View {
      switch row.control {
      case .choice(let selection, let options, let set) where options.contains { $0.theme != nil }:
        ThemeStrip(selection: selection, options: options, isEnabled: row.isEnabled, choose: set)
      case .editor(_, let get, let set):
        TextEditor(text: Binding(get: get, set: set), least: 160, most: 320) {
          ComposerInput.show($0, placeholder: "", isEditable: row.isEnabled)
          NativeAccessibility.setLabel(row.title.string, of: $0)
        }
      case .field(_, let get, let set):
        TextField(text: Binding(get: get, set: set)).spoken(row.title.string)
      case .entry(let placeholder, let submit, let perform):
        HStack(spacing: Look.small) {
          TextField(placeholder.string, text: $entered).spoken(row.title.string)
          Button(submit.string) { if perform(entered) { entered = "" } }
            .disabled(entered.isEmpty)
        }
      default:
        EmptyView()
      }
    }

    @ViewBuilder private func swatch(_ hex: String) -> some View {
      if let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
      {
        Color(
          red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
          blue: Double(value & 255) / 255
        )
        .frame(width: 24, height: 24).cornerRadius(6)
      }
    }
  }
#endif
