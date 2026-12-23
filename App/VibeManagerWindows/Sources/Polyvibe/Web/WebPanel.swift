#if os(Linux) || os(Windows)
  import Foundation
  import Observation
  import SwiftCrossUI
  import VibeApplication
  import VibeBrowser
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  /// The web view's panel (#506): what its views observe, and the native view the page in front is
  /// shown in. One for the window, made with the shell.
  @MainActor
  final class WebPanel {
    let desktop: DesktopWebPanel
    let content: ModelMirror<WebPanelContent>
    let width: ModelMirror<Double>
    let arrangement: ModelMirror<WebPanelArrangement>
    /// The choice between the session and the web view is in the window, for the interface proof.
    var isChoiceShown = false
    let editing = WebPanelEditing()
    private var page: ModelWatch<PageOnScreen>?
    private var focusRequest = 0
    private var addressWatch: ModelWatch<AddressShown>?
    private var addressRequest = 0

    /// The native view of the pages, made once the toolkit runs.
    private(set) lazy var holder = WebPageHolder()
    /// The native address field: SwiftCrossUI's cannot be followed for the keyboard on Windows, and
    /// takes it from the whole window on GTK.
    private(set) lazy var address = WebAddressField(
      placeholder: DesktopWebPanel.label(.address),
      submit: { [weak self] in
        guard let self else { return }
        self.desktop.go(to: $0)
        // The page takes the keyboard, and the field shows its address.
        self.holder.focus(self.desktop.pageOnScreen())
      },
      focusChanged: { [weak self] in self?.addressFocusChanged($0) })

    /// What decides which page is on screen.
    private struct PageOnScreen: Equatable {
      /// Held: another page may be made where one that is gone was in memory.
      let page: (any BrowserPage)?
      let focusRequest: Int

      static func == (one: Self, other: Self) -> Bool {
        one.page === other.page && one.focusRequest == other.focusRequest
      }
    }

    private struct AddressShown: Equatable {
      let isShown: Bool
      let tab: BrowserTabID?
      let address: String
      let request: Int
    }

    init?(environment: DesktopEnvironment) {
      guard let desktop = environment.webPanel else { return nil }
      self.desktop = desktop
      content = ModelMirror { desktop.content }
      width = ModelMirror { desktop.panelWidth }
      arrangement = ModelMirror { desktop.arrangement }
      // Kept here, not in the view: the panel comes and goes with the session selected.
      addressRequest = environment.appModel.addressBarFocusRequest
      desktop.edit = { [editing] in editing.start($0) }
    }

    /// Follows the tab in front, once the panel's native view is in the window.
    func start() {
      guard page == nil else { return }
      let model = desktop.model
      focusRequest = model.webViewFocusRequest
      page = ModelWatch({ [desktop] in
        PageOnScreen(
          page: desktop.pageOnScreen(),
          focusRequest: model.webViewFocusRequest)
      }) { [weak self] shown in
        guard let self else { return }
        let page = shown.page
        self.holder.show(page)
        if shown.focusRequest != self.focusRequest {
          self.focusRequest = shown.focusRequest
          self.holder.focus(page)
        }
      }
    }

    /// Follows the address of the tab in front, once the field is in the window.
    func startAddress() {
      guard addressWatch == nil else { return }
      var last: BrowserTabID?
      addressWatch = ModelWatch({ [desktop] in
        let content = desktop.content
        return AddressShown(
          isShown: content.isShown, tab: content.tab, address: content.address,
          request: content.addressFocus)
      }) { [weak self] shown in
        guard let self else { return }
        guard shown.isShown else {
          // Out of the window, the field may not say that the keyboard left it.
          self.desktop.model.isAddressBarFocused = false
          return
        }
        // Another tab shows its address, whatever was half typed; the same one lets it be.
        if shown.tab != last || !self.address.isFocused { self.address.set(shown.address) }
        last = shown.tab
        guard shown.request > self.addressRequest else { return }
        self.addressRequest = shown.request
        Task { @MainActor [weak self] in
          // The panel may open for it: the field is laid out first.
          try? await Task.sleep(for: .milliseconds(50))
          self?.address.focus()
        }
      }
    }

    private func addressFocusChanged(_ isFocused: Bool) {
      desktop.model.isAddressBarFocused = isFocused
      // Left half typed: it shows the page again.
      if !isFocused { address.set(desktop.content.address) }
    }

    func resize(by offset: Double, from start: Double) {
      // The panel is on the right: its edge pulled to the left widens it.
      desktop.model.layout.browserWidthChanged(to: start - offset)
    }
  }

  /// The field over the page while a group or the ticket is named.
  final class WebPanelEditing: SwiftCrossUI.ObservableObject {
    @SwiftCrossUI.Published var current: DesktopWebPanel.Editing?
    @SwiftCrossUI.Published var text = ""

    func start(_ editing: DesktopWebPanel.Editing) {
      text = editing.text
      current = editing
    }
  }

  /// The panel beside the conversation: a handle to resize it, the address bar, what a page asks,
  /// the list of tabs beside the page, and the page or what stands in its place.
  ///
  /// The questions and the list take room rather than cover the page: on Windows a page is drawn
  /// over anything the window puts on it.
  struct WebPanelView: View {
    let panel: WebPanel
    /// In turn with the session, it takes all the room; beside it, the width the user gave it.
    let fills: Bool
    @State var content: ModelMirror<WebPanelContent>
    @State var width: ModelMirror<Double>
    @State var editing: WebPanelEditing

    init(panel: WebPanel, fills: Bool) {
      self.panel = panel
      self.fills = fills
      _content = State(wrappedValue: panel.content)
      _width = State(wrappedValue: panel.width)
      _editing = State(wrappedValue: panel.editing)
    }

    var body: some View {
      if content.value.isShown {
        HStack(spacing: 0) {
          if !fills { WebPanelEdge(panel: panel).frame(width: DesktopWebPanel.handleWidth) }
          VStack(spacing: 0) {
            WebAddressBar(panel: panel, content: content.value)
            Divider()
            if let question = content.value.question {
              WebQuestionBar(panel: panel, question: question)
              Divider()
            }
            if let current = editing.current {
              editingBar(current)
              Divider()
            }
            HStack(spacing: 0) {
              if content.value.showsTabs {
                WebTabList(panel: panel, rows: content.value.rows).frame(width: 220)
                Divider()
              }
              if let notice = content.value.notice {
                WebNotice(panel: panel, notice: notice)
              } else {
                WebPageView(panel: panel)
              }
            }
          }
        }
        .frame(
          minWidth: fills ? WorkspaceLayout.browserWidthRange.lowerBound : besideWidth,
          maxWidth: fills ? .infinity : besideWidth)
      }
    }

    private var besideWidth: Double { width.value + DesktopWebPanel.handleWidth }

    private func editingBar(_ current: DesktopWebPanel.Editing) -> some View {
      HStack(spacing: 6) {
        TextField(current.title, text: $editing.text).spoken(current.title)
          .onSubmit { finish(current) }
        Button(DesktopWebPanel.label(.save)) { finish(current) }
        Button(DesktopWebPanel.label(.cancel)) { editing.current = nil }
      }
      .padding(8)
    }

    private func finish(_ current: DesktopWebPanel.Editing) {
      let text = editing.text
      editing.current = nil
      panel.desktop.finish(current, with: text)
    }
  }

  private struct WebAddressBar: View {
    let panel: WebPanel
    let content: WebPanelContent

    var body: some View {
      HStack(spacing: 4) {
        button(
          (content.hasUnseenTabs ? "☰• " : "☰ ") + String(content.tabCount),
          content.showsTabs ? .hideTabs : .showTabs, .toggleTabs)
        button("←", .back, .back, isEnabled: content.canGoBack)
        button("→", .forward, .forward, isEnabled: content.canGoForward)
        if content.isLoading {
          button("✕", .stop, .stop)
        } else {
          button("⟳", .reload, .reload, isEnabled: content.tab != nil)
        }
        switch content.badge {
        case .local:
          Text(DesktopWebPanel.label(.local)).font(.ui(.caption)).foregroundColor(.secondaryText)
        case .secure:
          Text("🔒").font(.ui(.caption)).help(DesktopWebPanel.label(.secure))
        case nil:
          EmptyView()
        }
        WebAddressView(panel: panel)
        button("+", .newTab, .newTab)
        WebMenu.make("⋯", content.more, panel: panel).spoken(DesktopWebPanel.label(.more))
      }
      .padding(6)
    }

    /// A button drawn as a sign: what it does is its tooltip, and its name.
    private func button(
      _ sign: String, _ label: DesktopWebPanel.Label, _ action: WebPanelAction,
      isEnabled: Bool = true
    ) -> some View {
      Button(sign, spoken: DesktopWebPanel.label(label)) { panel.desktop.perform(action) }
        .disabled(!isEnabled)
        // On one line: the address gives way, not the number of tabs.
        .fixedSize()
        .help(DesktopWebPanel.label(label))
    }
  }

  /// What a page asks: over the page, until it is answered or two minutes pass.
  private struct WebQuestionBar: View {
    let panel: WebPanel
    let question: WebPanelContent.Question

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(question.text).font(.ui(.headline))
        HStack(spacing: 8) {
          Button(question.deny) { panel.desktop.answer(question.id, allowing: false) }
          Button(question.allow) { panel.desktop.answer(question.id, allowing: true) }
          Spacer()
        }
      }
      .padding(10)
    }
  }

  private struct WebTabList: View {
    let panel: WebPanel
    let rows: [WebPanelContent.Row]

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(rows) { row in
            switch row.kind {
            case .heading:
              Text(row.title).font(.ui(.caption)).foregroundColor(.secondaryText)
            case .group(let isCollapsed):
              line(
                row, title: (isCollapsed ? "▸ " : "▾ ") + row.title,
                spoken: SpokenState.expanded(row.title, !isCollapsed))
            case .tab(let isActive, let isUnseen):
              line(
                row, title: Self.mark(isActive: isActive, isUnseen: isUnseen) + row.title,
                spoken: SpokenState.selected(row.title, isActive))
            }
          }
          Button("+ " + DesktopWebPanel.label(.newTab), spoken: DesktopWebPanel.label(.newTab)) {
            panel.desktop.perform(.newTab)
          }
        }
        .padding(6)
      }
    }

    private static func mark(isActive: Bool, isUnseen: Bool) -> String {
      if isActive { return "● " }
      return isUnseen ? "• " : ""
    }

    private func line(
      _ row: WebPanelContent.Row, title: String, spoken: String
    ) -> some View {
      HStack(spacing: 2) {
        Button(Self.shortened(title), spoken: spoken) {
          if let action = row.action { panel.desktop.perform(action) }
        }
        .help(row.title)
        Spacer()
        WebMenu.make("⋯", row.menu, panel: panel)
          .spoken("\(DesktopWebPanel.label(.more)), \(row.title)")
      }
      .padding(.leading, row.isIndented ? 12 : 0)
    }

    /// A button is as wide as its title: a long one is cut, and whole in the tooltip.
    private static func shortened(_ title: String) -> String {
      title.count > 22 ? title.prefix(21) + "…" : title
    }
  }

  @MainActor
  private enum WebMenu {
    static func make(_ title: String, _ items: [WebPanelContent.Item], panel: WebPanel) -> Menu {
      var menu = Menu(title) { Text("") }
      menu.items = items.map { item -> MenuItem in
        if !item.children.isEmpty { return .submenu(make(item.title, item.children, panel: panel)) }
        guard item.isEnabled, let action = item.action else { return .text(Text(item.title)) }
        return .button(SwiftCrossUI.Button(item.title) { panel.desktop.perform(action) })
      }
      return menu
    }
  }

  /// Why there is no page, and what to do about it.
  private struct WebNotice: View {
    let panel: WebPanel
    let notice: WebPanelContent.Notice

    var body: some View {
      VStack(spacing: 12) {
        Spacer()
        Text(notice.title).font(.ui(.title2))
        Text(notice.message).foregroundColor(.secondaryText)
        if let command = notice.command {
          Text(command).font(.ui(.system(size: 13, design: .monospaced)))
        }
        HStack(spacing: 8) {
          ForEach(Array(notice.actions.enumerated()), id: \.offset) { entry in
            Button(entry.element.title) {
              if let action = entry.element.action { panel.desktop.perform(action) }
            }
          }
        }
        Spacer()
      }
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
#endif
