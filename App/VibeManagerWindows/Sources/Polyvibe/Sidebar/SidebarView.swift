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
    var question: SidebarQuestion?
    var notice: SidebarNotice?
    var hasArchived: Bool

    @MainActor
    init(_ sidebar: SidebarPresentation) {
      tabs = sidebar.tabs
      footer = sidebar.footer
      footerMenu = sidebar.footerMenu
      searchText = sidebar.searchText
      emptyState = sidebar.emptyState
      rename = sidebar.rename
      question = sidebar.question
      notice = sidebar.notice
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
            Button("‹ " + sidebar.listName) { showArchived(false) }
            Text(shown.footer.archivedTitle).font(.headline)
          }
        } else {
          tabs(shown.tabs)
        }
        TextField(sidebar.searchPlaceholder, text: searchBinding(shown.searchText))
        if let rename = shown.rename {
          renameBar(rename)
        }
        if showsArchived, !shown.hasArchived {
          Text(sidebar.noArchivedSession).foregroundColor(.gray)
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
      .alert(alertTitle(shown.question), isPresented: questionBinding(shown.question)) {
        if let title = answer(.withoutRestart, in: shown.question) {
          Button(title) { sidebar.answer(.withoutRestart) }
        }
        if let title = answer(.confirm, in: shown.question) {
          Button(title) { sidebar.answer(.confirm) }
        }
        if let title = answer(.keepOpen, in: shown.question) {
          Button(title) { sidebar.answer(.keepOpen) }
        }
        if let title = answer(.summarize, in: shown.question) {
          Button(title) { sidebar.answer(.summarize) }
        }
        if let title = answer(.cancel, in: shown.question) {
          Button(title) { sidebar.answer(.cancel) }
        }
      }
      // After the question, never with it: WinUI shows one dialog at a time.
      .alert(noticeTitle(shown.notice), isPresented: noticeBinding(shown)) {
        Button(shown.notice?.dismissTitle ?? "") { sidebar.dismissNotice() }
      }
    }

    // MARK: - The columns

    private func tabs(_ tabs: [SidebarColumnTab]) -> some View {
      HStack(spacing: 2) {
        ForEach(tabs) { tab in
          Toggle(Self.label(of: tab), isOn: tabBinding(tab))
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
            .onSubmit { commit(rename) }
          Button(rename.confirmTitle) { commit(rename) }
          Button(rename.cancelTitle) {
            draft = nil
            renameIssue = nil
            sidebar.cancelRename()
          }
        }
        if let renameIssue, renameIssue.target == rename.target {
          Text(renameIssue.text).font(.caption).foregroundColor(.red)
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
        Text(empty.title).font(.headline)
        Text(empty.message).font(.caption).foregroundColor(.gray)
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
          return .button(Button(item.title) { sidebar.perform(command, on: []) })
        case .toggle(let command, let isOn):
          return .toggle(
            Toggle(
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

    // MARK: - The question of a command on several sessions

    /// SwiftCrossUI's alert has a title and no message: both, one after the other.
    private func alertTitle(_ question: SidebarQuestion?) -> String {
      guard let question else { return "" }
      return question.message.isEmpty ? question.title : question.title + "\n\n" + question.message
    }

    private func noticeTitle(_ notice: SidebarNotice?) -> String {
      guard let notice else { return "" }
      return notice.message.isEmpty ? notice.title : notice.title + "\n\n" + notice.message
    }

    private func noticeBinding(_ chrome: SidebarChrome) -> Binding<Bool> {
      // Closed by its button, which dismisses it.
      Binding(get: { chrome.notice != nil && chrome.question == nil }, set: { _ in })
    }

    private func questionBinding(_ question: SidebarQuestion?) -> Binding<Bool> {
      // Closed by its buttons, each of which answers.
      Binding(get: { question != nil }, set: { _ in })
    }

    private func answer(
      _ kind: SidebarQuestion.Answer.Kind, in question: SidebarQuestion?
    ) -> String? {
      question?.answers.first { $0.kind == kind }?.title
    }
  }
#endif
