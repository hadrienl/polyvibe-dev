#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibePresentation

  /// What the sidebar shows around its list, read from the model as one value: SwiftCrossUI lays
  /// the sidebar out again when it changes, and only then — the list itself is given its lines
  /// by the driver, not by SwiftCrossUI.
  struct SidebarChrome: Equatable {
    var tabs: [SidebarColumnTab]
    var footer: SidebarFooter
    var footerMenu: [SidebarMenuItem]
    var searchText: String
    var emptyState: SidebarEmptyState?
    var rename: SidebarRename?
    var hasArchived: Bool

    @MainActor
    init(_ sidebar: SidebarPresentation) {
      tabs = sidebar.tabs
      footer = sidebar.footer
      footerMenu = sidebar.footerMenu
      searchText = sidebar.searchText
      emptyState = sidebar.emptyState
      rename = sidebar.rename
      hasArchived = !sidebar.model.archivedSessions.isEmpty
    }
  }

  /// The sidebar of Windows and Linux (#494): the Mac's `SessionSidebar` and its foot, on
  /// SwiftCrossUI, around a native list. The four columns as toggle buttons, the search, the bar
  /// that renames, the list, the foot's menu of sort and filters, and the archived sessions. The
  /// Mac's swipe on a row is not ported: its actions are in the row's menu.
  struct SidebarView: View {
    let shell: Shell
    @State var chrome: ModelMirror<SidebarChrome>
    @State var showsArchived = false
    /// The name being typed, for the line it was started on.
    @State var draft: Draft?
    /// Why the name typed was refused, for the line it was typed for: another line renamed
    /// starts without it.
    @State var renameIssue: RenameIssue?
    /// Changed to draw the tabs again when a click turned the selected one off.
    @State var tabsGeneration = 0

    struct Draft: Equatable {
      var target: SidebarRename.Target
      var text: String
    }

    struct RenameIssue: Equatable {
      var target: SidebarRename.Target
      var text: String
    }

    init(shell: Shell) {
      self.shell = shell
      _chrome = State(wrappedValue: shell.sidebarChrome)
    }

    private var sidebar: SidebarPresentation { shell.sidebar }

    var body: some View {
      let shown = chrome.value
      VStack(alignment: .leading, spacing: 6) {
        if showsArchived {
          HStack(spacing: 8) {
            Button("‹ " + sidebar.listName, spoken: sidebar.listName) { showArchived(false) }
            Text(shown.footer.archivedTitle).font(.ui(.headline))
          }
        } else {
          tabs(shown.tabs)
        }
        TextField(sidebar.searchPlaceholder, text: searchBinding(shown.searchText))
          .spoken(sidebar.searchPlaceholder)
        if let rename = shown.rename {
          renameBar(rename)
        }
        if showsArchived, !shown.hasArchived {
          Text(sidebar.noArchivedSession).foregroundColor(.secondaryText)
        } else if !showsArchived, let empty = shown.emptyState {
          emptyView(empty)
        }
        SidebarListView(list: shell.nativeSidebarList())
        HStack(spacing: 8) {
          footerMenu(shown)
          Spacer()
          if !showsArchived {
            Button(shown.footer.archivedTitle) { showArchived(true) }
          }
        }
      }
      .padding(8)
      .frame(minWidth: 260)
    }

    // MARK: - The columns

    private func tabs(_ tabs: [SidebarColumnTab]) -> some View {
      HStack(spacing: 2) {
        ForEach(tabs) { tab in
          Toggle(
            Self.label(of: tab), spoken: tab.accessibilityLabel, isOn: tabBinding(tab)
          )
          .toggleStyle(.button)
        }
      }
    }

    /// "In Progress 3", and a dot when one of them waits for the user.
    private static func label(of tab: SidebarColumnTab) -> String {
      tab.title + " " + String(tab.count) + (tab.needsAttention ? " •" : "")
    }

    private func tabBinding(_ tab: SidebarColumnTab) -> Binding<Bool> {
      let sidebar = sidebar
      return Binding(
        get: { tab.isSelected },
        set: { isOn in
          if isOn {
            sidebar.choose(tab.column)
          } else {
            // The column on screen stays: the tab is drawn on again.
            tabsGeneration += 1
          }
        })
    }

    private func searchBinding(_ text: String) -> Binding<String> {
      let sidebar = sidebar
      return Binding(get: { text }, set: { sidebar.setSearchText($0) })
    }

    // MARK: - Renaming

    private func renameBar(_ rename: SidebarRename) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          TextField(rename.placeholder, text: renameBinding(rename))
            .spoken(rename.placeholder)
            .onSubmit { commit(rename) }
          Button(rename.confirmTitle) { commit(rename) }
          Button(rename.cancelTitle) {
            draft = nil
            renameIssue = nil
            sidebar.cancelRename()
          }
        }
        if let renameIssue, renameIssue.target == rename.target {
          Text(renameIssue.text).font(.ui(.caption)).foregroundColor(.errorText)
        }
      }
    }

    private func renameBinding(_ rename: SidebarRename) -> Binding<String> {
      Binding(
        get: { draft?.target == rename.target ? draft?.text ?? rename.name : rename.name },
        set: {
          draft = Draft(target: rename.target, text: $0)
          renameIssue = nil
        })
    }

    private func commit(_ rename: SidebarRename) {
      let text = draft?.target == rename.target ? draft?.text ?? rename.name : rename.name
      let sidebar = sidebar
      let target = rename.target
      Task { @MainActor in
        let issue = await sidebar.commitRename(text)
        renameIssue = issue.map { RenameIssue(target: target, text: $0) }
        if issue == nil { draft = nil }
      }
    }

    // MARK: - Around the list

    private func emptyView(_ empty: SidebarEmptyState) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(empty.title).font(.ui(.headline))
        Text(empty.message).font(.ui(.caption)).foregroundColor(.secondaryText)
        if let clear = empty.clearFilterTitle {
          Button(clear) { sidebar.perform(.clearFilter, on: []) }
        }
      }
    }

    private func showArchived(_ shown: Bool) {
      showsArchived = shown
      shell.sidebarDriver.show(shown ? .archived : .column)
    }

    /// The foot's menu: the sort, the agents and the folders to filter on, the grouping, and the
    /// way out of a filter.
    private func footerMenu(_ chrome: SidebarChrome) -> Menu {
      var menu = Menu(chrome.footer.sortTitle) { Text("") }
      menu.items = Self.menuItems(chrome.footerMenu, sidebar: sidebar)
      return menu
    }

    private static func menuItems(
      _ items: [SidebarMenuItem], sidebar: SidebarPresentation
    ) -> [MenuItem] {
      items.map { item -> MenuItem in
        switch item.kind {
        case .action(let command):
          return .button(SwiftCrossUI.Button(item.title) { sidebar.perform(command, on: []) })
        case .toggle(let command, let isOn):
          return .toggle(
            SwiftCrossUI.Toggle(
              item.title,
              isOn: Binding(get: { isOn }, set: { _ in sidebar.perform(command, on: []) })))
        case .separator:
          return .separator(Divider())
        case .submenu(let children):
          var submenu = Menu(item.title) { Text("") }
          submenu.items = menuItems(children, sidebar: sidebar)
          return .submenu(submenu)
        }
      }
    }
  }
#endif
