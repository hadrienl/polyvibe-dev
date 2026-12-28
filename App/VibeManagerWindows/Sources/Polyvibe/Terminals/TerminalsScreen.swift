#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import SwiftTerm
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation
  import VibeTerminalReading
  import VibeTerminalScreen

  /// A terminal of the window: a session's agent, or a tab of the drawer on screen.
  enum ShownTerminal: Hashable {
    case agent(SessionID)
    case side(TerminalID)
  }

  /// What the detail shows of the selected session's terminals, as its views draw it.
  struct TerminalsSnapshot: Equatable {
    /// The agent's terminal takes the place of the conversation.
    struct AgentTerminal: Equatable {
      let failure: TerminalPaneModel.Failure?
      let isStarting: Bool
      let isCatchingUp: Bool
    }

    /// The agent's terminal, in the conversation, while it waits in one of its panels (#219).
    struct Block: Equatable {
      let agentName: String
      let command: String?
    }

    let sessionID: SessionID
    let sessionName: String
    let agentTerminal: AgentTerminal?
    let block: Block?
    /// Whether the session can be shown as a conversation and as a terminal.
    let canTogglePresentation: Bool
    /// `nil` for a session that can have none: closed, archived.
    let drawer: DrawerSnapshot?
    /// What the last drop of files has to say (#820).
    let dropMessages: [String]

    @MainActor
    init?(_ model: AppModel) {
      guard let session = model.selectedSession else { return nil }
      sessionID = session.id
      sessionName = session.name
      let pane = model.pane(for: session.id)
      // Without a terminal, the conversation stays: it can still be read.
      if let pane, model.presentation(of: session) == .terminal {
        agentTerminal = AgentTerminal(
          failure: pane.failure, isStarting: pane.status == .starting && pane.session == nil,
          isCatchingUp: pane.isCatchingUp)
        block = nil
      } else {
        agentTerminal = nil
        let conversation = model.conversations.existingModel(for: session.id)
        block =
          pane == nil
          ? nil
          : conversation.flatMap { conversation in
            conversation.terminalPanel.map {
              // A conversation read before its agent was found has no name for it yet.
              Block(
                agentName: conversation.agentName.isEmpty
                  ? session.agent.map { model.agentNames[$0.providerID] ?? "" } ?? ""
                  : conversation.agentName,
                command: $0.command)
            }
          }
      }
      canTogglePresentation = model.canTogglePresentation && pane != nil
      drawer = model.selectedDrawer.map(DrawerSnapshot.init)
      dropMessages =
        model.dropNotice.flatMap { $0.sessionID == session.id ? $0.messages : nil } ?? []
    }
  }

  /// The terminals of Windows and Linux's window (#504): the drawer's tabs, the agent's terminal
  /// in place of its conversation, and the one a panel opens in it. One for the window, made with
  /// the shell.
  ///
  /// Every agent's terminal is fed from its launch, whether it is ever shown: its questions are
  /// answered, as by the Mac's, which are all mounted. The drawer's are while its session is the
  /// one selected, and replay their history when it comes back. A native view is made the first
  /// time its terminal is shown, and kept: it has one parent, the slot that shows it now.
  @MainActor
  final class TerminalsScreen {
    let model: AppModel
    let conversation: ConversationScreen
    let snapshot: ModelMirror<TerminalsSnapshot?>
    /// The terminal the user asked to close while a command runs in it.
    let pendingClose: ModelMirror<PendingTerminalClose?>

    private var mounted: [ShownTerminal: MountedTerminal] = [:]
    private var watches: [AnyObject] = []
    private var preparation: Task<Void, Never>?

    init(model: AppModel, conversation: ConversationScreen) {
      self.model = model
      self.conversation = conversation
      snapshot = ModelMirror { TerminalsSnapshot(model) }
      pendingClose = ModelMirror { model.pendingTerminalClose }
    }

    /// Follows the sessions and the selection, once the window is there.
    func start() {
      guard watches.isEmpty else { return }
      watches = [
        ModelWatch({ [model] in Arrangement(model) }) { [weak self] in self?.arrange($0) },
        ModelWatch({ [model] in model.selectedDrawer?.sessionID }) { [weak self] id in
          // Asked again when the session becomes active: a drawer left open comes back with it.
          guard let self, let id else { return }
          self.preparation = Task { [model = self.model] in await model.terminals?.prepare(id) }
        },
        ModelWatch({ [model] in
          model.selectedSessionID.flatMap { model.conversations.existingModel(for: $0) }
            .map { [$0.sessionID.description, "\($0.terminalPanelFocusRequest)"] } ?? []
        }) { [weak self] _ in self?.focusBlock() },
        ModelWatch({ [model] in
          model.selectedSessionID.flatMap { model.conversations.existingModel(for: $0) }
            .map { [$0.sessionID.description, "\($0.focusComposerRequest)"] } ?? []
        }) { [weak self] _ in self?.focusComposer() },
      ]
    }

    // MARK: - The terminals

    /// Which terminals the window holds, and where each one is.
    private struct Arrangement: Equatable {
      struct Item: Equatable {
        let terminal: ShownTerminal
        /// A relaunch can give a session another pane.
        let pane: ObjectIdentifier
        let place: TerminalPaneFeed.Place
        let name: String
      }
      let items: [Item]
      let shownDrawer: SessionID?

      @MainActor
      init(_ model: AppModel) {
        let snapshot = TerminalsSnapshot(model)
        var items: [Item] = model.paneSessionIDs.compactMap { id in
          guard let pane = model.pane(for: id) else { return nil }
          let isSelected = snapshot?.sessionID == id
          let place: TerminalPaneFeed.Place =
            isSelected && snapshot?.agentTerminal != nil
            ? .own : isSelected && snapshot?.block != nil ? .mirror : .hidden
          return Item(
            terminal: .agent(id), pane: ObjectIdentifier(pane), place: place,
            name: model.session(withID: id)?.name ?? "")
        }
        let drawer = model.selectedDrawer
        let isShown = snapshot?.drawer?.isShown == true
        for terminal in drawer?.terminals ?? [] {
          items.append(
            Item(
              terminal: .side(terminal.id), pane: ObjectIdentifier(terminal.pane),
              place: isShown && terminal.id == drawer?.activeTerminalID ? .own : .hidden,
              name: TerminalWords.sideTerminal(
                terminal.title, session: snapshot?.sessionName ?? "")))
        }
        self.items = items
        shownDrawer = isShown ? drawer?.sessionID : nil
      }
    }

    private var shownDrawer: SessionID?
    /// The session selected when the terminals were last arranged.
    private var arrangedSession: SessionID?

    private func arrange(_ arrangement: Arrangement) {
      let kept = Set(arrangement.items.map(\.terminal))
      var closedWithKeyboard = false
      for (terminal, mount) in mounted where !kept.contains(terminal) {
        if case .side = terminal, mount.feed.screen.isFocused { closedWithKeyboard = true }
        mount.close()
        mounted[terminal] = nil
      }
      // Put away first: a terminal shown takes the keyboard from none that still thinks it has it.
      for item in arrangement.items.sorted(by: { $0.place == .hidden && $1.place != .hidden }) {
        guard let pane = pane(of: item.terminal), let mount = mount(item.terminal) else { continue }
        mount.feed.adopt(pane)
        mount.name = item.name
        mount.feed.show(in: item.place)
      }
      if shownDrawer != arrangement.shownDrawer {
        shownDrawer.flatMap { model.terminals?.existingDrawer(for: $0) }?.isOnScreen = false
        shownDrawer = arrangement.shownDrawer
      }
      if let drawer = model.selectedDrawer, drawer.sessionID == shownDrawer, !drawer.isOnScreen {
        drawer.isOnScreen = true
      }
      let isAnotherSession = arrangedSession != model.selectedSessionID
      arrangedSession = model.selectedSessionID
      let shownAgent = arrangement.items.first { item in
        if case .agent = item.terminal { item.place == .own } else { false }
      }
      if isAnotherSession, let shownAgent, model.terminalClaimsKeyboardOnActivation {
        // A session shown as a terminal takes the keyboard when it is selected, as on the Mac.
        mounted[shownAgent.terminal]?.takeKeyboard()
      } else if closedWithKeyboard, !isAnotherSession, let id = shownDrawerTerminal {
        // The tab closed had it: the one that takes its place goes on with it.
        mounted[.side(id)]?.takeKeyboard()
      }
    }

    private var shownDrawerTerminal: TerminalID? {
      model.selectedDrawer.flatMap { $0.sessionID == shownDrawer ? $0.activeTerminalID : nil }
    }

    private func pane(of terminal: ShownTerminal) -> TerminalPaneModel? {
      switch terminal {
      case .agent(let id): model.pane(for: id)
      case .side(let id): model.selectedDrawer?.terminals.first { $0.id == id }?.pane
      }
    }

    /// The terminal's feed and view, made the first time; `nil` once its pane is gone.
    func mount(_ terminal: ShownTerminal) -> MountedTerminal? {
      if let mount = mounted[terminal] { return mount }
      guard let pane = pane(of: terminal) else { return nil }
      let mount = MountedTerminal(pane: pane, isDark: isDark) {
        [weak self, model] in model.canClaimKeyboard && self?.isKeyboardHeld != true
      }
      switch terminal {
      case .agent(let id):
        mount.feed.onEscape = { [model] in
          model.conversations.existingModel(for: id)?.escapeInTerminalPanel()
        }
        mount.feed.onScreen = { [model] in
          model.conversations.existingModel(for: id)?.terminalScreenChanged($0)
        }
      case .side:
        mount.feed.onMoveTab = { [model] backward in
          guard model.movesThroughDrawerTabs else { return false }
          if backward {
            model.selectPreviousDrawerTerminal()
          } else {
            model.selectNextDrawerTerminal()
          }
          return true
        }
      }
      mounted[terminal] = mount
      return mount
    }

    /// The block's terminal takes the keyboard once the composer has let it go.
    private func focusBlock() {
      guard let id = model.selectedSessionID,
        model.conversations.existingModel(for: id)?.terminalPanel != nil,
        model.canClaimKeyboard
      else { return }
      mounted[.agent(id)]?.takeKeyboard()
    }

    private func focusComposer() {
      guard let id = model.selectedSessionID,
        let conversation = model.conversations.existingModel(for: id)
      else { return }
      self.conversation.composerFocus.takePending(of: conversation) { [model] in
        // A menu opened since has the keyboard: what it was asked for is behind the user (#901).
        model.selectedSessionID == id && model.canClaimKeyboard
          && !Shell.shared.inspector.barMenus.isOpen
      }
    }

    // MARK: - What the native slots read

    /// Where the window puts a terminal. SwiftCrossUI keeps a native view's first value for as long
    /// as it lives, on both platforms: a slot reads here which terminal it shows now, at each
    /// update, rather than being given it.
    enum SlotPlace {
      case session
      case block
      case drawer
    }

    func terminal(in place: SlotPlace) -> ShownTerminal? {
      guard let shown = snapshot.value else { return nil }
      return switch place {
      case .session: shown.agentTerminal == nil ? nil : .agent(shown.sessionID)
      case .block: shown.block == nil ? nil : .agent(shown.sessionID)
      case .drawer:
        shown.drawer.flatMap { $0.isShown ? $0.activeID : nil }.map(ShownTerminal.side)
      }
    }

    /// The appearance of the desktop, told by the slots: a program asks its terminal for its
    /// colours as it starts, before the terminal was ever shown.
    var isDark = false {
      didSet {
        guard isDark != oldValue else { return }
        for mount in mounted.values { mount.feed.screen.setTheme(isDark ? .dark : .light) }
      }
    }

    /// The themes of the conversation on screen, for the same reason.
    var themes: DesktopConversationThemes?

    // MARK: - What the views ask

    func toggleDrawer() {
      Shell.shared.environment.diagnostics.step("ui.terminalsToggled") { model.toggleDrawer() }
    }

    func resizeDrawer(to height: Double) { model.selectedDrawer?.setHeight(height) }

    func retry(_ terminal: ShownTerminal) {
      guard let pane = pane(of: terminal) else { return }
      Task { await pane.start() }
    }

    /// The handle over the drawer, one for the window.
    private(set) lazy var handle = NativeDrawerHandle(
      label: TerminalWords.divider,
      height: { [weak self] in self?.shownHeight ?? SessionTerminalsDocument.defaultHeight },
      resize: { [weak self] in self?.resizeDrawer(to: $0) })

    /// The height the drawer was last laid out at, fitted to the window: where a drag starts.
    var shownHeight = SessionTerminalsDocument.defaultHeight
    /// What the drawer's height was fitted to, and the bar under the session: read by the proof.
    var drawerRoom = (total: 0.0, reserved: 0.0)
    var barEdges: (@MainActor () -> (height: Double, under: Double)?)?
    var barDrawn: (@MainActor () -> (step: Int, needed: Double, offered: Double))?

    /// A tab dragged along the drawer's bar.
    private(set) lazy var tabDrag = DrawerTabDrag(
      drawer: { [weak self] in self?.snapshot.value?.drawer },
      move: { [weak self] in self?.model.selectedDrawer?.move($0, to: $1) })

    /// The field of a tab's name is shown.
    var isRenamingTab = false
    /// Gives it the keyboard; the field is kept from one tab to the next.
    var focusRenameField: (@MainActor () -> Void)?
    private var keyboardHeldUntil: ContinuousClock.Instant?

    /// The terminal shown by the first of the two clicks asks for the keyboard for a second: it is
    /// the field's. A terminal asked for later has it.
    private var isKeyboardHeld: Bool { keyboardHeldUntil.map { $0 > .now } ?? false }

    func giveKeyboardToRenameField() {
      keyboardHeldUntil = .now + .seconds(1)
      focusRenameField?()
    }

    func endRenaming() { keyboardHeldUntil = nil }

    /// Files dropped on a terminal, or on a tab: typed there, as on the Mac.
    func dropFiles(_ files: [URL], on terminal: ShownTerminal?) -> Bool {
      switch terminal {
      case nil: false
      case .agent(let id): model.dropFiles(files, on: id)
      case .side(let id):
        model.selectedSessionID.map { model.dropFiles(files, on: $0, target: .sideTerminal(id)) }
          ?? false
      }
    }

    // MARK: - For the interface proof

    /// What a terminal shows, read from its screen.
    func text(of terminal: ShownTerminal) -> String {
      mounted[terminal].map { TerminalText.visibleScreen(of: $0.feed.screen.terminal) } ?? ""
    }

    /// Its scrollback, then its screen.
    func buffer(of terminal: ShownTerminal) -> String {
      guard let mount = mounted[terminal] else { return "" }
      let kept: Data = mount.feed.screen.terminal.getBufferAsData()
      return String(decoding: kept, as: UTF8.self)
    }

    func type(_ text: String, in terminal: ShownTerminal) {
      mounted[terminal]?.feed.screen.insert(text: text)
    }

    func grid(of terminal: ShownTerminal) -> [Int] {
      mounted[terminal].map { [$0.feed.screen.terminal.cols, $0.feed.screen.terminal.rows] } ?? []
    }

    /// How far a terminal's bottom is above the window's, in points: what stands under it.
    func roomUnder(_ terminal: ShownTerminal) -> Double? {
      guard let view = mounted[terminal]?.view else { return nil }
      #if os(Windows)
        guard let bottom = NativeDrawerTab.point(of: view.root, x: 0, y: 1)?.y,
          let height = view.root.xamlRoot?.size.height
        else { return nil }
        return Double(height) - bottom
      #else
        guard let bottom = NativeDrawerTab.point(of: view.area, x: 0, y: 1)?.y,
          let height = NativeDrawerTab.windowHeight(of: view.area)
        else { return nil }
        return height - bottom
      #endif
    }

    func hasKeyboard(_ terminal: ShownTerminal) -> Bool {
      mounted[terminal]?.feed.screen.isFocused ?? false
    }
  }

  /// A terminal's feed, and the native view that draws it once it has been shown.
  @MainActor
  final class MountedTerminal {
    let feed: TerminalPaneFeed
    private(set) var view: PlatformTerminalView?
    private var isClosed = false
    /// False while Open Quickly, a draft or the switch of agent covers the session (#497): a
    /// terminal under them would take what is typed.
    private let mayTakeKeyboard: @MainActor () -> Bool
    /// What a screen reader calls it.
    var name = "" { didSet { view?.accessibleName = name } }

    init(
      pane: TerminalPaneModel, isDark: Bool, mayTakeKeyboard: @escaping @MainActor () -> Bool
    ) {
      self.mayTakeKeyboard = mayTakeKeyboard
      feed = TerminalPaneFeed(
        pane: pane, palette: isDark ? .dark : .light, onMain: { NativeHooks.afterIdle($0) })
      feed.takeKeyboard = { [weak self] in self?.takeKeyboard() }
    }

    func shownView() -> PlatformTerminalView {
      if let view { return view }
      let view = PlatformTerminalView(model: feed)
      view.accessibleName = name
      self.view = view
      return view
    }

    /// Asked for as the terminal is about to be shown: its view may not be in the window yet.
    func takeKeyboard() { takeKeyboard(attempts: 20) }

    private func takeKeyboard(attempts: Int) {
      guard !isClosed, feed.place != .hidden, attempts > 0 else { return }
      if mayTakeKeyboard() { view?.focus() }
      NativeHooks.afterDelay(seconds: 0.05) { [weak self] in
        guard let self, !self.feed.screen.isFocused else { return }
        self.takeKeyboard(attempts: attempts - 1)
      }
    }

    func close() {
      isClosed = true
      if let view { TerminalSlots.release(view) }
      feed.close()
    }
  }

  /// What the terminals' views say: the Mac's own strings, in `VibeUI`'s catalog and those of its
  /// neighbours, compiled next to the executable for every language.
  enum TerminalWords {
    static func sideTerminal(_ title: String, session: String) -> String {
      String(localized: "Side terminal — \(title) — \(session)", bundle: .target("VibeUI"))
    }
    static var divider: String {
      String(
        localized: "Divider between the session and its side terminals", bundle: .target("VibeUI"))
    }
    static var newTerminal: String { String(localized: "New Terminal", bundle: .target("VibeUI")) }
    static var hide: String { String(localized: "Hide Terminals", bundle: .target("VibeUI")) }
    static var show: String {
      String(localized: "Show Terminals", bundle: .target("VibeDesktopComposition"))
    }
    static var reopen: String {
      String(
        localized: "Reopen the session to find its terminals again", bundle: .target("VibeUI"))
    }
    static var rename: String { String(localized: "Rename…", bundle: .target("VibeUI")) }
    static var renameNow: String { String(localized: "Rename", bundle: .target("VibeUI")) }
    static var name: String { String(localized: "Name", bundle: .target("VibeUI")) }
    static var renameHelp: String {
      String(
        localized: "Leave empty to follow the shell's folder or command.",
        bundle: .target("VibeUI"))
    }
    static var moveLeft: String { String(localized: "Move Left", bundle: .target("VibeUI")) }
    static var moveRight: String { String(localized: "Move Right", bundle: .target("VibeUI")) }
    static var closeTerminal: String {
      String(localized: "Close Terminal", bundle: .target("VibeUI"))
    }
    static func close(_ title: String) -> String {
      String(localized: "Close \(title)", bundle: .target("VibeUI"))
    }
    static var close: String { String(localized: "Close", bundle: .target("VibeUI")) }
    static var cancel: String { String(localized: "Cancel", bundle: .target("VibeUI")) }
    static var restart: String { String(localized: "Restart", bundle: .target("VibeUI")) }

    static func ended(_ status: TerminalPaneModel.Status) -> String {
      switch status {
      case .exited(let code):
        String(localized: "The shell ended with code \(String(code)).", bundle: .target("VibeUI"))
      case .terminated(let signal):
        String(
          localized: "The shell was stopped by signal \(String(signal)).",
          bundle: .target("VibeUI"))
      case .starting, .running, .failed: ""
      }
    }

    /// A tab for a screen reader: its title, what its shell does, and its news.
    static func spoken(_ tab: DrawerSnapshot.Tab) -> String {
      let state =
        switch tab.state {
        case .waiting: String(localized: "waiting at its prompt", bundle: .target("VibeUI"))
        case .runningCommand: String(localized: "running a command", bundle: .target("VibeUI"))
        case .ended(let status): ended(status)
        }
      let news =
        tab.news == .output ? [String(localized: "new output", bundle: .target("VibeUI"))] : []
      return ([tab.title, state] + news).joined(separator: ", ")
    }

    /// The button of the drawer for a screen reader: how many terminals, shown or not, and which
    /// has something to say.
    static func spoken(_ drawer: DrawerSnapshot?) -> String {
      let count = drawer?.count ?? 0
      var parts = [String(localized: "Side terminals, \(count) open", bundle: .target("VibeUI"))]
      if let drawer {
        if let title = drawer.notice {
          parts.append(
            drawer.attention == .ended
              ? String(localized: "\(title) ended", bundle: .target("VibeUI"))
              : String(localized: "new output in \(title)", bundle: .target("VibeUI")))
        }
        parts.append(
          drawer.isShown
            ? String(localized: "Shown", bundle: .target("VibeUI"))
            : String(localized: "Hidden", bundle: .target("VibeUI")))
      }
      return parts.joined(separator: ", ")
    }

    static var unavailable: String {
      String(localized: "Terminal unavailable", bundle: .target("VibeTerminalUI"))
    }
    static var tryAgain: String {
      String(localized: "Try Again", bundle: .target("VibeTerminalUI"))
    }
    static var starting: String {
      String(localized: "Starting terminal…", bundle: .target("VibeTerminalUI"))
    }

    static var updating: String {
      String(localized: "Updating the terminal…", bundle: .target("VibeTerminalUI"))
    }

    static func block(_ block: TerminalsSnapshot.Block) -> String {
      block.command == nil
        ? String(
          localized: "\(block.agentName) waits for an answer in its terminal",
          bundle: .target("VibeConversationUI"))
        : String(
          localized: "waits for your choice in \(block.agentName)’s terminal",
          bundle: .target("VibeConversationUI"))
    }
    /// Under a request of the conversation (#886), in the Mac's words.
    static var answerInTerminal: String {
      String(localized: "Answer in the Terminal", bundle: .target("VibeConversationUI"))
    }
    static var answeredInTerminalOnly: String {
      String(
        localized: "This request can only be answered in the terminal.",
        bundle: .target("VibeConversationUI"))
    }
    static var openInTerminal: String {
      String(localized: "Open in the Terminal", bundle: .target("VibeConversationUI"))
    }
    static var closeBlock: String {
      String(localized: "Close", bundle: .target("VibeConversationUI")) + " ("
        + String(localized: "Esc", bundle: .target("VibeConversationUI")) + ")"
    }
    static var closeBlockHelp: String {
      String(
        localized: "Closes the panel, as Escape does in the terminal",
        bundle: .target("VibeConversationUI"))
    }
    static func presentation(showsTerminal: Bool) -> String {
      showsTerminal
        ? String(localized: "Show Conversation", bundle: .target("VibeDesktopComposition"))
        : String(localized: "Show Terminal", bundle: .target("VibeDesktopComposition"))
    }
  }
#endif
