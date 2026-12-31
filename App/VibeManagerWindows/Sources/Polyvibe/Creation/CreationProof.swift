#if os(Linux) || os(Windows)
  import Dispatch
  import Foundation
  import Observation
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  /// Opt-in report of a session's creation for the interface proof (#497), when
  /// `POLYVIBE_CREATION_REPORT` names a file: what the window shows, written four times a second,
  /// while the script presses the real keys and clicks. What it cannot do from outside is asked by
  /// a line in the file `<report>.command`:
  ///   folder <path>   what the system's folder picker answers
  ///   ask <session>   the mock agent of the session named asks for a permission
  ///   menu <session>  its terminal ends on a menu no hook reports (#886)
  ///   write <text>    the agent of the session selected is sent this line, and says it again
  ///   select <session>  shows the session named
  ///   button <state>  takes the button of the agent's menu off the bar when "hidden" (GTK)
  ///   present <form>  shows the session selected as "conversation" or as "terminal"
  ///   askfor <session>  the same, for a command that reads as markup
  ///   content detail  shows the command in the notifications, as its setting does
  ///   panel on        turns the floating panel on, as its setting does: it is off by default
  ///   compose <count> puts a text of that many characters in the composer, none for 0 (#892)
  ///   size <w>x<h>    gives the window another size
  ///   focus composer  puts the caret in the composer of the session selected
  ///   announce <text> says it to the screen reader (#500)
  ///   settings <number> opens the settings' window on a page (#500)
  ///   cut <number>    looks for titles of the settings drawn cut, and gives the number back (#500)
  ///   overview <what> the overview beside the conversation (#903): "on" and "off" as its setting,
  ///                   "focus" gives it the keyboard; on Linux, "styles" writes the page again and
  ///                   counts the spans that lost their style, "unread" forgets that count
  ///   sample <count>  shows a made-up conversation of that many entries (#500)
  ///   find <text>     types in Open Quickly, and measures until the frame with its rows is painted
  ///   allow first     answers the first request of the palette
  ///   page <name>     opens a page of the settings: "sounds", or its name in `SettingsPage`
  ///   workshop <text> unfolds the panel that makes a theme, its description written (#887); a "|"
  ///                   starts a line, alone it empties the description
  ///   theme <name>    chooses a theme for the conversation, there or not (#828)
  ///   screen <name>   puts one of the session's screens in the window, for its screenshot (#896):
  ///                   `LookProof` has their names
  ///   coordinate <tool> <json>  the first coordinator runs one of its tools, as its agent would:
  ///                   how children are created while their coordinator is folded (#914)
  ///   late draft      opens a draft whose view comes late, as on a machine at work (#960)
  ///   hold <seconds>  how long a draft holds the keyboard it asks for (GTK)
  ///   lose keyboard   takes the keyboard from what has it in the window, as GTK may (GTK)
  ///   import <path>   what the system's panel answers for a sound's file, put in use
  @MainActor
  enum CreationProof {
    /// The sounds played, which a runner cannot hear, by the names of their files.
    private static var sounds: [String] = []

    /// Plays as the application does, and writes down what it played; `nil` outside a proof.
    static func soundPlayer(beep: @escaping @MainActor () -> Void) -> (any AlertSoundPlaying)? {
      guard ProcessInfo.processInfo.environment["POLYVIBE_CREATION_REPORT"] != nil else {
        return nil
      }
      return SoundPlayer(beep: beep)
    }

    private final class SoundPlayer: AlertSoundPlaying {
      private let player: DesktopAlertSoundPlayer
      init(beep: @escaping @MainActor () -> Void) { player = DesktopAlertSoundPlayer(beep: beep) }
      func play(_ url: URL) {
        sounds.append(url.lastPathComponent)
        player.play(url)
      }
      func playSystemAlert() {
        sounds.append("system")
        player.playSystemAlert()
      }
    }

    private static var milliseconds: [Double] = []
    /// The part of it before the answer of the search.
    private static var searching: [Double] = []
    /// The text typed last, until its rows are given.
    private static var typed: (text: String, at: ContinuousClock.Instant, isAnswered: Bool)?
    /// When the text was typed whose rows are given, and not yet painted.
    private static var unpainted: ContinuousClock.Instant?
    private static var observesFrames = false
    /// What the terminal of the session selected says: the mock agent repeats what it is sent.
    private static var terminal = ""
    /// The number of the last `cut`, and the titles it found.
    private static var cut: (number: Int, titles: [String]) = (-1, [])

    /// While it is late, the window does not show yet what the model asks for.
    @MainActor @Observable
    final class LateStage {
      fileprivate(set) var isLate = false
    }
    static let lateStage = LateStage()
    /// How many times the keyboard was taken.
    private static var losses = 0

    static func run(
      on screen: CreationScreen, requests: RequestPalettePresentation,
      panel: FloatingPanelController, launcher: SessionLauncher
    ) {
      guard let path = ProcessInfo.processInfo.environment["POLYVIBE_CREATION_REPORT"] else {
        return
      }
      let model = screen.model
      let command = URL(fileURLWithPath: path + ".command")
      NativeHooks.every(milliseconds: 250) {
        if let line = try? String(contentsOf: command, encoding: .utf8) {
          try? FileManager.default.removeItem(at: command)
          let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1).map(String.init)
          if words.count == 2 {
            perform(words[0], words[1], on: screen, requests: requests, launcher: launcher)
          }
        }
        if let session = model.selectedSessionID.flatMap({ model.pane(for: $0) })?.session {
          Task { terminal = String(decoding: await session.history().bytes, as: UTF8.self) }
        }
        let conversation = Shell.shared.conversation
        let composer = conversation.composer.element
        let place = composer.flatMap(composerPlace)
        let form = QuickOpenForm(model)
        let point = panel.answerPoint
        let avatar = panel.avatarPoint
        #if os(Windows)
          let columns = ColumnTabsProof.reading
          let bareBand = TitleBarParts.bareBand() ?? 1_000
        #else
          let columns: [String: Any] = [:]
          let bareBand = 0.0
        #endif
        write(
          [
            "columns": columns,
            "bareBand": bareBand,
            // The title bar's button of the web view (#918): what it says, where it is, and what is
            // shown.
            "webButton": WebViewButton.titleForProof,
            "webButtonPoint": WebViewButton.pointForProof(in: screen.window),
            "webShown": Shell.shared.web.map { String(describing: $0.arrangement.value) } ?? "",
            // Every account's quotas (#920): their button, and the popover it opens.
            "quotasButton": QuotasButton.titleForProof,
            "quotasButtonPoint": QuotasButton.pointForProof(in: screen.window),
            "quotasOpen": QuotasButton.shown?.isOpen ?? false,
            "quotasCaptions": QuotasButton.captionsForProof,
            // The requests that wait while the sidebar is folded (#922): empty without the button.
            "requestsButton": RequestsButton.titleForProof,
            "requestsButtonPoint": RequestsButton.pointForProof(in: screen.window),
            "webInTurn": Shell.shared.web?.arrangement.value == .inTurn(showsWeb: true),
            "stage": screen.showsQuickOpen.value ? "quickOpen" : name(of: screen.stage.value),
            "canCreate": model.newSessionModel?.canSubmit ?? false,
            "prompt": model.newSessionModel?.draft.initialPrompt ?? "",
            "promptFocused": screen.isFocused(.prompt),
            "asks": screen.asks,
            "nameFocused": screen.isFocused(.name),
            "draftKeyboard": draftKeyboard(on: screen),
            "draftNamePoint": draftNamePoint(on: screen),
            "switchFocused": screen.isFocused(.agentSwitch),
            "sessions": model.sessions.count,
            "running": model.sessions.filter { launcher.isRunning($0.id) }.map(\.name),
            "listening": model.sessions.filter {
              model.activity(for: $0.id)?.source == .structured
            }.map(\.name),
            "selected": model.selectedSession?.name ?? "",
            "quickFocused": screen.isFocused(.quickOpen),
            "quickText": model.quickOpen.text,
            "quickRows": form.rows.map(\.name),
            "quickMilliseconds": milliseconds,
            "quickReading": model.quickOpen.indexing.map { [$0.done, $0.total] } ?? [],
            "quickSearching": searching,
            "cards": requests.cards.map(\.sessionName),
            "conversationCard": requests.conversationCard.map {
              ["title": $0.title, "answers": $0.answers.count, "terminalOnly": $0.isTerminalOnly]
                as [String: Any]
            } ?? [:],
            "waiting": model.sessions.filter {
              if case .awaitingUser = model.shownActivity(for: $0.id)?.activity {
                true
              } else {
                false
              }
            }.map(\.name),
            "showsTerminal": model.selectedSession.map { model.presentation(of: $0) == .terminal }
              ?? false,
            "outcome": requests.outcome?.text ?? "",
            "composerFocused": composer.map(NativeInput.hasFocus) ?? false,
            "composerText": composer.flatMap(NativeInput.editorText) ?? "",
            "composerDraft": conversation.reader.model?.draft ?? "",
            "composerHeight": place?.height ?? 0,
            "composerRoom": place?.room ?? -1,
            "composerCaret": composer.map { NativeInput.showsCaret(in: $0) } ?? false,
            "windowWidth": screen.window.map { NativeHooks.size(of: $0).width } ?? 0,
            "composerReady": conversation.reader.model?.composerState == .ready,
            "echoes": terminal.components(separatedBy: "echo: ").dropFirst().map {
              String($0.prefix { !$0.isNewline && $0 != "\u{1B}" })
            },
            // The menu of the agent (#901): where it is, whether it is open, what it says, and the
            // model the mock agent says it was started with.
            "agentMenuPoint": agentMenuPoint(in: screen.window),
            // Where the window was as that was read: a script that moves it waits for the new place.
            "windowPoint": screen.window.map { NativeDrawerTab.pointer(at: (0, 0), in: $0) } ?? [],
            "agentMenuOpen": Shell.shared.inspector.barMenus.isOpen,
            "agentMenuKeyboard": agentMenuHasKeyboard,
            "agentMenu": Shell.shared.inspector.bar.value.map { titles($0.agent.items) } ?? [],
            "switch": model.pendingSwitch.map {
              ["model": $0.modelID ?? "", "ready": $0.canSwitch] as [String: Any]
            } ?? [:],
            "agentModel": terminal.components(separatedBy: "model: ").dropFirst().last.map {
              String($0.prefix { !$0.isNewline && $0 != "\u{1B}" })
            } ?? "",
            "active": panel.isApplicationActive,
            "sidebar": sidebarLines,
            "childrenPoint": childrenPoint(in: screen.window),
            "sidebarShown": model.layout.columns.isSidebarVisible,
            "settings": model.settingsPage == .alertSounds
              ? "sounds"
              : model.settingsPage == .requests
                ? "requests" : model.settingsPage == .conversation ? "conversation" : "",
            "settingsPage": String(describing: model.settingsPage),
            "theme": model.conversations.appearance.lightTheme,
            "themePrompt": model.conversations.themes.prompt,
            "sounds": sounds,
            "alertSound": model.alertSounds.map { $0.inUse.rawValue } ?? "",
            "soundProblem": model.alertSounds?.problem.map { String(describing: $0) } ?? "",
            "allowed": model.systemAllowsNotifications.map { $0 ? "yes" : "no" } ?? "unknown",
            "panel": panel.isOnScreen,
            "panelAvatar": avatar.map { [$0.x, $0.y] } ?? [],
            "panelFolded": model.floatingPanel?.isCollapsed ?? false,
            "avatarExpressions": panel.expressionsShown.map(\.rawValue).sorted(),
            "panelAnswer": point.map { [$0.x, $0.y] } ?? [],
            "announced": Announcer.lastAnnouncement ?? "",
            "increasedContrast": DesktopDisplay.shared.increasedContrast,
            "settingsPages": Shell.shared.settings.value.groups.flatMap(\.pages).count,
            "textScale": DesktopDisplay.shared.textScale,
            "cutNumber": cut.number,
            "cutTitles": cut.titles,
            "overview": OverviewProof.state(of: conversation, in: screen.window),
            "screen": LookProof.shown,
            "screenProblem": LookProof.problem,
          ], to: path)
        return true
      }
    }

    /// The sessions listed, and what a coordinator's row says of its children (#914).
    private static var sidebarLines: [[String: Any]] {
      Shell.shared.sidebar.lines.compactMap { line in
        guard case .session(let row) = line.content else { return nil }
        return [
          "name": row.name, "isChild": row.isChild, "children": row.children?.words ?? "",
          "action": row.children?.action ?? "", "expanded": row.children?.isExpanded ?? false,
        ]
      }
    }

    /// Where a script clicks to fold the first coordinator's children, under GTK: UI Automation tells
    /// it on Windows.
    private static func childrenPoint(in window: NativeWindow?) -> [Double] {
      #if os(Linux)
        let list = Shell.shared.nativeSidebarList()
        for line in Shell.shared.sidebar.lines {
          guard let window, let point = list.childrenPoint(of: line.id.token),
            let origin = NativeDrawerTab.point(of: list.widget, x: 0, y: 0)
          else { continue }
          return NativeDrawerTab.pointer(at: (origin.x + point.x, origin.y + point.y), in: window)
        }
      #endif
      return []
    }

    /// How the draft holds the keyboard (#960).
    private static func draftKeyboard(on screen: CreationScreen) -> [String: Any] {
      #if os(Linux)
        return [
          "held": screen.draftKeyboard.isHeld, "seconds": screen.draftKeyboard.seconds,
          "losses": losses,
        ]
      #else
        return [:]
      #endif
    }

    /// Where a script clicks to go to the name of the draft.
    private static func draftNamePoint(on screen: CreationScreen) -> [Double] {
      #if os(Linux)
        if let window = screen.window, let field = screen.element(of: .name),
          let place = NativeDrawerTab.middle(of: field)
        {
          return NativeDrawerTab.pointer(at: place, in: window)
        }
      #endif
      return []
    }

    /// Every entry, those of the submenus after the one that opens them.
    private static func titles(_ items: [InspectorMenuItem]) -> [String] {
      items.flatMap { item -> [String] in
        guard case .submenu(let children) = item.kind else { return [item.title] }
        return [item.title] + titles(children)
      }
    }

    /// Read under GTK alone, whose menu takes the focus of the window it opens in.
    private static var agentMenuHasKeyboard: Bool {
      #if os(Linux)
        Shell.shared.inspector.barMenus.hasKeyboard
      #else
        false
      #endif
    }

    /// Where a script clicks to open the menu of the agent.
    private static func agentMenuPoint(in window: NativeWindow?) -> [Double] {
      guard let window, let button = Shell.shared.inspector.barMenus.elements[.agent],
        let place = NativeDrawerTab.point(of: button, x: 0.5, y: 0.5)
      else { return [] }
      return NativeDrawerTab.pointer(at: place, in: window)
    }

    /// The height of the composer's field as it is drawn, and what is left under it for its buttons,
    /// down to the bar at the bottom of the window.
    private static func composerPlace(_ field: NativeInput.Element) -> (
      height: Double, room: Double
    )? {
      guard let top = NativeDrawerTab.point(of: field, x: 0, y: 0)?.y,
        let bottom = NativeDrawerTab.point(of: field, x: 0, y: 1)?.y,
        let window = NativeDrawerTab.windowHeight(of: field),
        let bar = Shell.shared.terminals.barEdges?()
      else { return nil }
      #if os(Linux)
        // GTK measures a widget inside its padding and its border: three points on each side.
        let frame = 3.0
      #else
        let frame = 0.0
      #endif
      return (
        bottom - top + 2 * frame, window - bar.under - bar.height - bottom - frame
      )
    }

    private static func perform(
      _ command: String, _ argument: String, on screen: CreationScreen,
      requests: RequestPalettePresentation, launcher: SessionLauncher
    ) {
      let model = screen.model
      switch command {
      case "folder":
        if let draft = model.newSessionModel { Task { await draft.folderChosen(argument) } }
      case "ask", "askfor":
        guard let id = model.sessions.first(where: { $0.name == argument })?.id else { return }
        let work =
          command == "ask" ? "make release" : "cat <notes.txt; rm -rf project >log"
        let payload =
          #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"\#(work)"}}"#
        Task {
          _ = await launcher.writeAnswer(
            Array("event:PermissionRequest \(payload)\r".utf8), to: id)
        }
      case "menu":
        // The mock agent repeats what it is sent: a menu's hint, which no hook reports (#886).
        guard let id = model.sessions.first(where: { $0.name == argument })?.id else { return }
        Task {
          _ = await launcher.writeAnswer(
            Array("Enter to confirm · Esc to cancel\r".utf8), to: id)
        }
      case "coordinate":
        let words = argument.split(separator: " ", maxSplits: 1).map(String.init)
        guard words.count == 2,
          let id = model.sessions.first(where: { $0.coordination?.isCoordinator == true })?.id
        else { return }
        Task {
          _ = await model.runCoordinationToolForProof(words[0], json: words[1], caller: id)
        }
      case "write":
        guard let id = model.selectedSessionID else { return }
        Task { _ = await launcher.writeAnswer(Array("\(argument)\r".utf8), to: id) }
      case "select":
        guard let id = model.sessions.first(where: { $0.name == argument })?.id else { return }
        model.select(id)
      case "button":
        #if os(Linux)
          Shell.shared.inspector.barMenus.showForProof(.agent, argument != "hidden")
        #endif
      case "present":
        guard let id = model.selectedSessionID else { return }
        model.setPresentation(argument == "terminal" ? .terminal : .conversation, of: id)
      case "content":
        model.requestNotificationContent = argument == "detail" ? .detail : .kind
      case "compose":
        // Words of every length, as a message has.
        let words = "The cart is off by a few cents when books and other products are mixed. "
        let count = Int(argument) ?? 0
        Shell.shared.conversation.reader.model?.draft = String(
          String(repeating: words, count: count / words.count + 1).prefix(count))
      case "size":
        let size = argument.split(separator: "x").compactMap { Int($0) }
        if size.count == 2, let window = screen.window {
          NativeHooks.resize(window, width: size[0], height: size[1])
        }
      case "focus":
        if let composer = Shell.shared.conversation.composer.element { NativeInput.focus(composer) }
      case "leave":
        if model.isPresentingNewSession { model.discardNewSessionDraft() }
      case "late":
        lateStage.isLate = true
        model.beginNewSession()
        NativeHooks.afterDelay(seconds: 0.4) { lateStage.isLate = false }
      case "hold":
        #if os(Linux)
          if let seconds = Double(argument) { screen.draftKeyboard.seconds = seconds }
        #endif
      case "lose":
        #if os(Linux)
          if let window = screen.window {
            NativeHooks.dropFocus(in: window)
            losses += 1
          }
        #endif
      case "allow":
        guard let request = requests.cards.first else { return }
        Task { await model.answer(.allowOnce, to: request.id) }
      case "import":
        guard let sounds = model.alertSounds else { return }
        Task {
          await sounds.importFile(URL(fileURLWithPath: argument))
          if let sound = sounds.selectedEntry { sounds.use(.custom(sound.id)) }
        }
      case "page":
        model.settingsPage =
          switch argument {
          case "sounds": .alertSounds
          case "conversation": .conversation
          case "avatars": .avatars
          case "templates": .templates
          case "worktrees": .worktrees
          default: .requests
          }
        Shell.shared.openSettings?()
      case "workshop":
        model.conversations.themes.open(systemIsDark: false)
        model.conversations.themes.prompt =
          argument == "|" ? "" : argument.replacingOccurrences(of: "|", with: "\n")
      case "theme":
        model.conversations.appearance.lightTheme = argument
        model.conversations.appearance.darkTheme = argument
      case "overview":
        OverviewProof.perform(argument, on: Shell.shared.conversation, model: model)
      case "announce": Announcer.announce(argument)
      case "cut":
        #if os(Linux)
          // No answer without a window: the script fails, instead of taking nothing for whole.
          if let number = Int(argument), let titles = SettingsQuestion.cutTitlesForProof {
            cut = (number, titles)
          }
        #endif
      case "sample":
        if let count = Int(argument) {
          let session = model.selectedSessionID
          Shell.shared.conversation.reader.show(
            session.map { ConversationSample.model(count: count, of: $0) }
              ?? ConversationSample.model(count: count))
        }
      case "settings":
        let pages = Shell.shared.settings.value.groups.flatMap(\.pages)
        if let index = Int(argument), pages.indices.contains(index) {
          model.settingsPage = pages[index]
        }
        Shell.shared.openSettings?()
      case "screen": LookProof.show(argument)
      case "panel": model.floatingPanel?.isEnabled = argument == "on"
      case "find":
        if !observesFrames, let window = screen.window {
          observesFrames = true
          QuickOpenList.observeFrameStarts { frameStarts(on: screen) }
          NativeHooks.observeFrames(of: window) {
            guard let started = unpainted else { return }
            unpainted = nil
            milliseconds.append(elapsed(since: started))
          }
        }
        let started = ContinuousClock.now
        typed = (argument, started, false)
        model.typeQuickOpen(argument)
        waitForRows(of: argument, since: started, on: screen)
      default: break
      }
    }

    /// Asks for a frame once the rows are given: there is none when the letter changed no row.
    private static func waitForRows(
      of text: String, since started: ContinuousClock.Instant, on screen: CreationScreen
    ) {
      Task {
        guard typed?.text == text else { return }
        if hasRows(screen) {
          if !QuickOpenList.tellsFrameStarts { frameStarts(on: screen) }
          screen.quickOpenList?.requestFrame()
        } else if ContinuousClock.now - started < .seconds(10) {
          try? await Task.sleep(for: .milliseconds(1))
          waitForRows(of: text, since: started, on: screen)
        }
      }
    }

    /// The next frame painted shows the rows, if the list has them by now. Told by the frame itself
    /// where the platform does: the one that shows them can come before the wait above looks again,
    /// and one started before them can be painted after.
    private static func frameStarts(on screen: CreationScreen) {
      guard let last = typed, hasRows(screen) else { return }
      typed = nil
      unpainted = last.at
    }

    /// Whether the list has the rows of the text typed last.
    private static func hasRows(_ screen: CreationScreen) -> Bool {
      guard let last = typed, screen.model.quickOpen.answer?.query.text == last.text else {
        return false
      }
      if !last.isAnswered {
        typed?.isAnswered = true
        searching.append(elapsed(since: last.at))
      }
      return screen.quickOpenList?.shown == QuickOpenForm(screen.model)
    }

    private static func elapsed(since started: ContinuousClock.Instant) -> Double {
      let time = (ContinuousClock.now - started).components
      return Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15
    }

    private static func name(of stage: MainStage) -> String {
      switch stage {
      case .none: "none"
      case .hooks: "hooks"
      case .switching: "switching"
      case .draft: "draft"
      case .creating: "creating"
      }
    }

    /// Where the report is written, one after the other. Never on the main thread: an atomic write
    /// waits for the disk (`fsync`), up to 200 ms on a runner, and it was counted in the search that
    /// it held up (#838).
    private static let reports = DispatchQueue(label: "com.hadrienl.VibeManager.creation-proof")

    private static func write(_ content: [String: Any], to path: String) {
      guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
      else { return }
      let file = URL(fileURLWithPath: path)
      reports.async { try? data.write(to: file, options: .atomic) }
    }
  }
#endif
