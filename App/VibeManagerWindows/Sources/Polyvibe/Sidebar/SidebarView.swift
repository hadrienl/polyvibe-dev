#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibePresentation

  #if os(Linux)
    import GtkBackend
  #endif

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
      VStack(alignment: .leading, spacing: Look.small) {
        HStack(spacing: 6) {
          SidebarSearchField(
            placeholder: sidebar.searchPlaceholder, text: searchBinding)
          #if os(Windows)
            // In the header bar on Linux.
            SymbolButton(CreationWording.newSession, symbol: .add, showsTitle: false) {
              sidebar.model.beginNewSession()
            }
          #endif
        }
        if showsArchived {
          HStack(spacing: Look.small) {
            SymbolButton(sidebar.listName, symbol: .back, look: .subtle, showsTitle: false) {
              showArchived(false)
            }
            Text(shown.footer.archivedTitle).font(.ui(.headline))
          }
        } else {
          ColumnTabs(shown.tabs) { sidebar.choose($0) }
        }
        if let rename = shown.rename {
          renameBar(rename)
        }
        if showsArchived, !shown.hasArchived {
          Text(sidebar.noArchivedSession).foregroundColor(.secondaryText)
        } else if !showsArchived, let empty = shown.emptyState {
          emptyView(empty)
        }
        SidebarListView(list: shell.nativeSidebarList())
        Hairline()
        VStack(alignment: .leading, spacing: 0) {
          // One over the other: side by side, their titles are too long in most languages.
          if !showsArchived {
            SymbolButton(shown.footer.archivedTitle, symbol: .archive, look: .subtle) {
              showArchived(true)
            }
          }
          // Its icon and its title under those of the button above: the menu's title has a margin.
          HStack(spacing: Look.small - Look.buttonInset) {
            SymbolView(.sort)
            footerMenu(shown).subtleButton()
          }
          .padding(.leading, Look.buttonInset)
        }
      }
      .padding(Look.medium)
      .onAppear { shell.showArchivedForProof = { showArchived($0) } }
    }

    // MARK: - The search

    private var searchBinding: Binding<String> {
      let sidebar = sidebar
      return Binding(get: { sidebar.typedSearchText }, set: { sidebar.setSearchText($0) })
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
        // The tab above says which column it is.
        if empty.clearFilterTitle != nil { Text(empty.title).font(.ui(.headline)) }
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

  /// The search, with its magnifier: at the end of the field on Windows, where a text typed has its
  /// button to clear it, at its start on GNOME.
  private struct SidebarSearchField: View {
    let placeholder: String
    let text: Binding<String>

    var body: some View {
      #if os(Windows)
        ZStack(alignment: .trailing) {
          TextField(placeholder, text: text).spoken(placeholder)
          if text.wrappedValue.isEmpty {
            SymbolView(.search, size: 14, tone: .secondary).padding(.trailing, 10)
          }
        }
      #else
        TextField(placeholder, text: text) { NativeLook.addSearchIcon(to: $0) }
          .spoken(placeholder)
      #endif
    }
  }
#endif
