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
    private var question: ModelWatch<UUID?>?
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
      announceQuestions()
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

    /// Says to a screen reader that something is asked, as the Mac does (#507).
    private func announceQuestions() {
      question = ModelWatch({ [desktop] in desktop.content.question?.id }) { [desktop] id in
        guard id != nil, let asked = desktop.content.question else { return }
        Announcer.announce(asked.announcement)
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
        if shown.tab != last || !self.address.isFocused {
          self.address.set(self.address.isFocused ? shown.address : Self.short(shown.address))
        }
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
      // Left half typed: it shows the page again. Whole while it is edited.
      let whole = desktop.content.address
      if !isFocused {
        address.set(Self.short(whole))
      } else if address.text == Self.short(whole) {
        address.set(whole)
        address.selectAll()
      }
    }

    /// Whole, as on the Mac: a distant page read without encryption says `http://`. A server of this
    /// computer goes without it: beside a session, the field has room for the host and its port only.
    /// The host is read, not looked for in the text: `localhost.example.com` is not this computer.
    private static func short(_ address: String) -> String {
      let scheme = "http://"
      guard address.hasPrefix(scheme), let url = URL(string: address), url.user == nil,
        ["localhost", "127.0.0.1"].contains(url.host)
      else { return address }
      return String(address.dropFirst(scheme.count))
    }

    func resize(by offset: Double, from start: Double) {
      // The panel is on the right: its edge pulled to the left widens it.
      desktop.model.layout.browserWidthChanged(to: start - offset)
    }
  }

  /// The field over the page while a group or the ticket is named.
  final class WebPanelEditing: SwiftCrossUI.ObservableObject {
    let didChange = SwiftCrossUI.Publisher()
    var current: DesktopWebPanel.Editing? { didSet { didChange.send() } }
    var text = "" { didSet { didChange.send() } }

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
    /// What the session and the panel are given: above the drawer when it is shown.
    let height: Double
    @State var content: ModelMirror<WebPanelContent>
    @State var width: ModelMirror<Double>
    @State var editing: WebPanelEditing

    init(panel: WebPanel, fills: Bool, height: Double) {
      self.panel = panel
      self.fills = fills
      self.height = height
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
            Hairline()
            if let question = content.value.question {
              WebQuestionBar(panel: panel, question: question)
              Hairline()
            }
            if let trace = content.value.trace {
              WebTraceView(panel: panel, trace: trace).frame(height: 220)
              Hairline()
            }
            if let current = editing.current {
              editingBar(current)
              Hairline()
            }
            HStack(spacing: 0) {
              if content.value.showsTabs {
                WebTabList(panel: panel, rows: content.value.rows).frame(width: 220)
                VerticalHairline()
              }
              if let notice = content.value.notice {
                WebNotice(
                  panel: panel, notice: notice,
                  showsSymbol: height > 320 * DesktopDisplay.shared.textScale
                    && content.value.trace == nil && content.value.question == nil
                    && editing.current == nil)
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
      HStack(spacing: Look.small) {
        TextField(current.title, text: $editing.text).spoken(current.title)
          .onSubmit { finish(current) }
        SymbolButton(DesktopWebPanel.label(.cancel)) { [editing] in editing.current = nil }
          .fixedSize()
        SymbolButton(DesktopWebPanel.label(.save), look: .accent) { finish(current) }.fixedSize()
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
      HStack(spacing: 2) {
        let tabs = DesktopWebPanel.label(content.showsTabs ? .hideTabs : .showTabs)
        IconButton(
          // An agent acting in a tab behind is seen without opening the list.
          name: tabs, symbol: content.isAgentActingBehind ? .spark : .list,
          text: String(content.tabCount), isMarked: content.hasUnseenTabs, isOn: content.showsTabs
        ) { panel.desktop.perform(.toggleTabs) }
        button(.previous, .back, .back, isEnabled: content.canGoBack)
        button(.next, .forward, .forward, isEnabled: content.canGoForward)
        if content.isLoading {
          button(.dismiss, .stop, .stop)
        } else {
          button(.refresh, .reload, .reload, isEnabled: content.tab != nil)
        }
        HStack(spacing: 6) {
          switch content.badge {
          case .local:
            Text(DesktopWebPanel.label(.local)).font(.ui(.caption)).foregroundColor(.secondaryText)
              .fixedSize()
              .help(DesktopWebPanel.label(.localDetail))
          case .secure:
            SymbolView(.lock, size: 14, tone: .secondary).help(DesktopWebPanel.label(.secure))
          case nil:
            EmptyView()
          }
          WebAddressView(panel: panel)
        }
        .padding(.horizontal, 4)
        button(.add, .newTab, .newTab)
        IconButton(
          name: DesktopWebPanel.traceLabel(unseen: content.unseenActions), symbol: .spark,
          text: content.unseenActions > 0 ? String(min(content.unseenActions, 99)) : "",
          isOn: content.trace != nil
        ) { panel.desktop.perform(.toggleTrace) }
        WebMenu.make("⋯", content.more, panel: panel).icon(name: DesktopWebPanel.label(.more))
      }
      .padding(6)
    }

    /// What it does is its tooltip, and its name.
    private func button(
      _ symbol: Symbol, _ label: DesktopWebPanel.Label, _ action: WebPanelAction,
      isEnabled: Bool = true
    ) -> some View {
      IconButton(name: DesktopWebPanel.label(label), symbol: symbol) {
        panel.desktop.perform(action)
      }
      .disabled(!isEnabled)
    }
  }

  /// What an agent or a page asks: over the page, until it is answered or two minutes pass.
  private struct WebQuestionBar: View {
    let panel: WebPanel
    let question: WebPanelContent.Question

    var body: some View {
      HStack(alignment: .top, spacing: Look.medium) {
        SymbolView(question.isThePagesOwn ? .web : .spark, size: 20, tone: .accent)
        VStack(alignment: .leading, spacing: Look.small) {
          Text(question.text).font(.ui(.headline))
          Text(question.detail).font(.ui(.caption)).foregroundColor(.secondaryText)
          HStack(spacing: Look.small) {
            SymbolButton(question.deny) { panel.desktop.answer(question.id, with: .deny) }
            SymbolButton(question.allow, look: .accent) {
              panel.desktop.answer(question.id, with: .allowOnce)
            }
            Spacer()
          }
          // On a line of its own: it names the site, which may be long.
          if let always = question.always {
            SymbolButton(always) { panel.desktop.answer(question.id, with: .alwaysAllow) }
          }
        }
      }
      .padding(Look.medium)
    }
  }

  /// What agents did in this web view, the latest first, over the page (#507).
  private struct WebTraceView: View {
    let panel: WebPanel
    let trace: WebPanelContent.Trace

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: Look.small) {
          Text(DesktopWebPanel.label(.agentActions)).font(.ui(.headline))
          Spacer()
          SymbolButton(DesktopWebPanel.label(.clear), look: .subtle) {
            panel.desktop.perform(.clearTrace)
          }
          .disabled(trace.lines.isEmpty)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(trace.sites) { site in
              HStack(spacing: Look.small) {
                SymbolView(.web, size: 14, tone: .secondary)
                Text(site.id)
                Text(site.status).foregroundColor(.secondaryText)
                Spacer()
                IconButton(
                  name: site.removeLabel, symbol: .dismiss, side: Look.rowButton
                ) { panel.desktop.perform(.forgetReading(site.id)) }
              }
            }
            if trace.lines.isEmpty {
              Text(DesktopWebPanel.label(.noAction)).foregroundColor(.secondaryText)
            }
            ForEach(trace.lines) { line in
              VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Look.small) {
                  Text(line.time).font(.ui(.caption)).foregroundColor(.secondaryText)
                  Text(line.tool).font(.ui(.fixed(size: 13, design: .monospaced)))
                  Spacer()
                  Text(line.decision).font(.ui(.caption)).foregroundColor(Self.color(line.tone))
                }
                if !line.target.isEmpty {
                  Text(line.target).font(.ui(.caption)).foregroundColor(.secondaryText)
                }
              }
            }
          }
        }
        // Tells the list goes on under it, and this line from the last action.
        Hairline()
        Text(DesktopWebPanel.label(.traceKept)).font(.ui(.caption))
          .foregroundColor(.secondaryText)
      }
      .padding(.horizontal, Look.medium)
      .padding(.vertical, Look.small)
    }

    private static func color(_ tone: WebPanelContent.Trace.Line.Tone) -> Color {
      switch tone {
      case .good: .secondaryText
      case .failed: .warningText
      case .allowed: .accentText
      case .refused: .errorText
      }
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
              HStack(spacing: 6) {
                SymbolView(.pin, size: 12, tone: .secondary)
                Text(row.title).font(.ui(.caption)).foregroundColor(.secondaryText)
              }
              .padding(.horizontal, Look.small)
              .padding(.vertical, 4)
            case .group(let isCollapsed):
              WebTabRow(
                title: row.title, symbol: isCollapsed ? .closed : .open, isGroup: true,
                help: row.title, spoken: SpokenState.expanded(row.title, !isCollapsed),
                menu: menu(of: row)
              ) { press(row) }
            case .tab(let isActive, let isUnseen, let agent):
              WebTabRow(
                title: row.title, symbol: agent == .none ? .web : .spark,
                tone: agent == .acting ? .accent : .secondary, isActive: isActive,
                isMarked: isUnseen,
                help: row.description.isEmpty ? row.title : row.description,
                spoken: SpokenState.selected(row.description, isActive), menu: menu(of: row)
              ) { press(row) }
              .padding(.leading, row.isIndented ? Look.medium : 0)
            }
          }
          WebTabRow(
            title: DesktopWebPanel.label(.newTab), symbol: .add,
            help: DesktopWebPanel.label(.newTab), spoken: DesktopWebPanel.label(.newTab), menu: nil
          ) { panel.desktop.perform(.newTab) }
        }
        .padding(6)
      }
    }

    private func press(_ row: WebPanelContent.Row) {
      if let action = row.action { panel.desktop.perform(action) }
    }

    private func menu(of row: WebPanelContent.Row) -> WebTabRow.RowMenu {
      WebTabRow.RowMenu(
        menu: WebMenu.make("⋯", row.menu, panel: panel),
        name: "\(DesktopWebPanel.label(.more)), \(row.title)")
    }
  }

  /// A line of the list, across it: its icon, its title cut where the list ends, its menu.
  private struct WebTabRow: View {
    struct RowMenu {
      let menu: Menu
      let name: String
    }

    let title: String
    let symbol: Symbol
    var tone = SymbolTone.secondary
    var isGroup = false
    var isActive = false
    var isMarked = false
    let help: String
    let spoken: String
    let menu: RowMenu?
    let action: @MainActor @Sendable () -> Void

    var body: some View {
      let (title, symbol, tone, isGroup) = (title, symbol, tone, isGroup)
      let (isMarked, spoken) = (isMarked, spoken)
      HStack(spacing: 0) {
        FiniteWidth {
          SwiftCrossUI.Button(action: action) {
            HStack(spacing: Look.small) {
              SymbolView(symbol, size: isGroup ? 12 : 14, tone: tone)
              Text(title).font(.ui(isGroup ? .caption : .body)).lineLimit(1)
              Spacer(minLength: 0)
              if isMarked { NewMark() }
            }
            .padding(.horizontal, Look.small)
            .frame(maxWidth: .infinity, minHeight: 30)
            .fillsBareButton()
          }
          .inspect([.onCreate, .afterUpdate]) { button in
            NativeLook.makeBare(button)
            NativeAccessibility.setLabel(spoken, of: button)
          }
          .bareButton()
          .help(help)
        }
        if let menu {
          menu.menu.icon(side: Look.rowButton, name: menu.name).padding(.trailing, 2)
        }
      }
      .background(
        RoundedRectangle(cornerRadius: Double(Look.chosenRowRadius))
          .fill(isActive ? Color.chosenRow : Color.clear))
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
    /// Under a drawer at its highest there is room for the words and the button only.
    let showsSymbol: Bool

    var body: some View {
      // Centred by its frame and not between two spacers: their spacing and a wide margin made it
      // taller than what the drawer at its highest leaves, and pushed the drawer over the bar under
      // the session (#857).
      VStack(spacing: Look.medium) {
        if showsSymbol {
          SymbolView(notice.isProblem ? .warning : .web, size: 48, tone: .secondary)
        }
        VStack(spacing: 4) {
          Text(notice.title).font(.ui(.title2)).multilineTextAlignment(.center)
          Text(notice.message).foregroundColor(.secondaryText).multilineTextAlignment(.center)
        }
        if let command = notice.command {
          Text(command).font(.ui(.fixed(size: 13, design: .monospaced)))
            .padding(.horizontal, Look.medium)
            .padding(.vertical, Look.small)
            .card()
        }
        HStack(spacing: Look.small) {
          ForEach(Array(notice.actions.enumerated()), id: \.offset) { entry in
            // Naming a ticket is not what an empty web view is there for.
            SymbolButton(
              entry.element.title,
              look: entry.offset == 0 && notice.isProblem ? .accent : .standard
            ) {
              if let action = entry.element.action { panel.desktop.perform(action) }
            }
            .fixedSize()
          }
        }
      }
      .padding(.horizontal, 24)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
#endif
