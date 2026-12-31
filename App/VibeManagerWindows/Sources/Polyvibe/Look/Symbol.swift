#if os(Linux) || os(Windows)
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinSDK
  #endif

  /// The icons of the interface (#881), as each system draws its own: a glyph of Segoe Fluent
  /// Icons on Windows, a symbolic icon of the desktop's theme on Linux.
  enum Symbol: Hashable, Sendable {
    case add, remove, search, settings, back, archive, sort, notes, warning, sessions
    case todo, doing, waiting, done
    case general, conversation, badges, notifications, agent, endpoint, web, people, swap, branch
    case attach, send, stop, sound, muted, terminal, refresh
    case phone, template, microphone, ticket, privacy, updates
    case sidebar, tools, document, bolt, bug, experiment, network
    case open, closed, copy, edit, picture, question, list, plugin, failed, refused, folder, dismiss
    case bookmark, commit, filter
    /// Back to the end of the conversation.
    case down
    /// The web view's: a page before and after, a connection nobody else reads, a tab kept, what an
    /// agent does.
    case previous, next, lock, pin, spark
    /// `fold` puts a drawer away.
    case more, link, detach, reattach, fold
    /// An option of a question: one of them, or several.
    case radio, radioChosen, box, boxChosen
    /// What an agent asks.
    case keyboard, unlock, hand
    /// A question beside the session's conversation (#921): `asideShown` while there is one.
    case aside, asideShown
    case erase

    #if os(Windows)
      /// Segoe Fluent Icons', which Windows 11 has; Segoe MDL2 Assets, Windows 10's, has the same
      /// code points.
      var glyph: String {
        switch self {
        case .add: "\u{E710}"
        case .remove: "\u{E738}"
        case .search: "\u{E721}"
        case .settings, .general: "\u{E713}"
        case .back: "\u{E72B}"
        case .archive: "\u{E7B8}"
        case .sort: "\u{E8CB}"
        case .notes: "\u{E70B}"
        case .warning: "\u{E7BA}"
        case .sessions: "\u{E8A9}"
        case .todo: "\u{EA3A}"
        case .doing: "\u{E768}"
        case .waiting: "\u{E769}"
        case .done: "\u{E73E}"
        case .conversation: "\u{E8BD}"
        case .badges: "\u{E790}"
        case .notifications: "\u{EA8F}"
        case .agent: "\u{E99A}"
        case .endpoint: "\u{E968}"
        case .web: "\u{E774}"
        case .people: "\u{E716}"
        case .swap: "\u{E8AB}"
        case .branch: "\u{E8F4}"
        case .attach: "\u{E723}"
        case .send: "\u{E74A}"
        case .stop: "\u{E71A}"
        case .sound: "\u{E767}"
        case .muted: "\u{E74F}"
        case .terminal: "\u{E756}"
        case .phone: "\u{E8EA}"
        case .template: "\u{E8A5}"
        case .microphone: "\u{E720}"
        case .ticket: "\u{E8EC}"
        case .privacy: "\u{E72E}"
        case .updates: "\u{E895}"
        case .refresh: "\u{E72C}"
        case .sidebar: "\u{E90C}"
        case .tools: "\u{E90F}"
        case .document: "\u{E8A5}"
        case .bolt: "\u{E945}"
        case .bug: "\u{EBE8}"
        case .experiment: Self.hasBeaker ? "\u{F196}" : "\u{E9D9}"
        case .network: "\u{E968}"
        case .open, .fold: "\u{E70D}"
        case .closed: "\u{E76C}"
        case .copy: "\u{E8C8}"
        case .edit: "\u{E70F}"
        case .picture: "\u{E8B9}"
        case .question: "\u{E897}"
        case .list: "\u{E8FD}"
        case .plugin: "\u{EA86}"
        case .failed: "\u{EA39}"
        case .refused: "\u{E733}"
        case .folder: "\u{E8B7}"
        case .dismiss: "\u{E711}"
        case .bookmark: "\u{E8A4}"
        case .commit: "\u{EA3B}"
        case .filter: "\u{E71C}"
        case .down: "\u{E74B}"
        case .previous: "\u{E72B}"
        case .next: "\u{E72A}"
        case .lock: "\u{E72E}"
        case .pin: "\u{E718}"
        case .spark: "\u{E99A}"
        case .more: "\u{E712}"
        case .link: "\u{E71B}"
        case .detach: "\u{E8A7}"
        case .reattach: "\u{E73F}"
        case .radio: "\u{ECCA}"
        case .radioChosen: "\u{ECCB}"
        case .box: "\u{E739}"
        case .boxChosen: "\u{E73A}"
        case .keyboard: "\u{E765}"
        case .unlock: "\u{E785}"
        case .hand: "\u{E7BA}"
        // The title bar draws the Mac's two bubbles (`AsideIcon`), which the font has not.
        case .aside, .asideShown: "\u{E8F2}"
        case .erase: "\u{E74D}"
        }
      }

      /// Segoe Fluent Icons' beaker came after its first version: an empty box where it is missing.
      private static let hasBeaker: Bool = {
        guard let screen = GetDC(nil) else { return false }
        defer { ReleaseDC(nil, screen) }
        let font = "Segoe Fluent Icons".withCString(encodedAs: UTF16.self) {
          CreateFontW(16, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, $0)
        }
        guard let font else { return false }
        defer { DeleteObject(font) }
        let previous = SelectObject(screen, font)
        defer { SelectObject(screen, previous) }
        let beaker: [WCHAR] = [0xF196]
        var index: WORD = 0xFFFF
        // Marked 0xFFFF where the font has none.
        let count = GetGlyphIndicesW(screen, beaker, 1, &index, DWORD(GGI_MARK_NONEXISTING_GLYPHS))
        return count == 1 && index != 0xFFFF
      }()
    #else
      /// The first one the theme has: Adwaita's names change with its versions, and other desktops
      /// bring themes of their own. The last one is among those GTK carries itself, where it can be.
      var names: [String] {
        let names: [String] =
          switch self {
          case .add: ["list-add"]
          case .remove: ["list-remove"]
          case .search: ["system-search", "edit-find"]
          case .settings: ["emblem-system", "preferences-system"]
          case .general: ["emblem-system", "preferences-system"]
          case .back: ["go-previous"]
          case .archive: ["polyvibe-archive", "package-x-generic", "folder"]
          case .sort: ["view-sort-descending", "view-list"]
          case .notes: ["document-edit", "text-editor", "text-x-generic"]
          case .warning: ["dialog-warning"]
          case .sessions: ["view-grid", "view-app-grid", "utilities-terminal"]
          case .todo: ["radio", "media-record"]
          case .doing: ["media-playback-start"]
          case .waiting: ["media-playback-pause"]
          case .done: ["object-select", "emblem-ok"]
          case .conversation: ["polyvibe-conversation", "chat-message-new", "mail-unread"]
          case .badges: ["polyvibe-badges", "color-select", "applications-graphics"]
          case .notifications: ["preferences-system-notifications", "alarm"]
          case .agent: ["utilities-terminal", "starred"]
          case .endpoint: ["network-server"]
          case .web: ["polyvibe-web", "web-browser", "network-workgroup"]
          case .people: ["system-users", "avatar-default"]
          case .swap: ["object-flip-horizontal", "view-refresh"]
          case .branch: ["polyvibe-branch", "view-list-tree", "view-list"]
          case .attach: ["mail-attachment", "document-open"]
          case .send: ["polyvibe-send", "go-up"]
          case .stop: ["media-playback-stop"]
          case .sound: ["audio-volume-high"]
          case .muted: ["audio-volume-muted"]
          case .terminal: ["utilities-terminal"]
          case .phone: ["phone"]
          case .template: ["text-x-generic", "document-new"]
          case .microphone: ["audio-input-microphone"]
          case .ticket: ["user-bookmarks", "bookmark-new"]
          case .privacy: ["security-high", "changes-prevent"]
          case .updates: ["software-update-available", "emblem-synchronizing", "view-refresh"]
          case .refresh: ["view-refresh"]
          case .sidebar: ["sidebar-show", "view-sidebar", "view-list"]
          case .tools: ["applications-engineering", "applications-utilities", "preferences-system"]
          case .document: ["text-x-generic"]
          case .bolt: ["thunderbolt", "weather-storm", "starred"]
          case .bug: ["polyvibe-bug", "bug", "applications-debugging", "dialog-question"]
          case .experiment: ["applications-science", "applications-other", "starred"]
          case .network: ["polyvibe-network", "network-workgroup"]
          case .open: ["pan-down", "go-down"]
          case .fold: ["go-down", "pan-down"]
          case .closed: ["pan-end", "go-next"]
          case .copy: ["edit-copy"]
          case .edit: ["document-edit", "text-editor"]
          case .picture: ["image-x-generic"]
          case .question: ["dialog-question"]
          case .list: ["view-list", "view-list-bullet"]
          case .plugin: ["application-x-addon", "applications-engineering"]
          case .failed: ["dialog-error"]
          case .refused: ["action-unavailable", "process-stop"]
          case .folder: ["folder"]
          case .dismiss: ["window-close"]
          case .bookmark: ["polyvibe-bookmark", "user-bookmarks", "starred"]
          case .commit: ["polyvibe-commit", "media-record"]
          case .filter: ["polyvibe-filter", "view-list"]
          case .down: ["go-down", "pan-down"]
          case .previous: ["go-previous"]
          case .next: ["go-next"]
          case .lock: ["polyvibe-lock", "changes-prevent"]
          case .pin: ["polyvibe-pin", "view-pin"]
          case .spark: ["polyvibe-spark", "starred"]
          case .more: ["view-more-horizontal", "view-more", "open-menu"]
          case .link: ["insert-link"]
          case .detach: ["window-new"]
          case .reattach: ["view-restore"]
          case .radio: ["radio"]
          case .radioChosen: ["radio-checked"]
          case .box: ["checkbox"]
          case .boxChosen: ["checkbox-checked"]
          case .keyboard: ["input-keyboard"]
          case .unlock: ["changes-allow"]
          case .hand: ["dialog-warning"]
          case .aside: ["polyvibe-aside", "polyvibe-conversation", "chat-message-new"]
          case .asideShown: ["polyvibe-aside-shown", "polyvibe-conversation", "chat-message-new"]
          case .erase: ["user-trash", "edit-delete"]
          }
        return names.map { $0 + "-symbolic" }
      }
    #endif

    /// A page of the settings.
    init(_ page: SettingsPage) {
      self =
        switch page {
        case .general: .general
        case .conversation: .conversation
        case .sessionAppearance: .badges
        case .requests, .avatars, .alertSounds: .notifications
        case .agent: .agent
        case .newAccount, .newEndpoint: .add
        case .endpoint: .endpoint
        case .webView: .web
        case .coordination: .people
        case .backupAccounts: .swap
        case .worktrees: .branch
        case .companion: .phone
        case .templates: .template
        case .dictation: .microphone
        case .archiveRules: .archive
        case .tickets, .ticketResolvers: .ticket
        case .privacy: .privacy
        case .updates: .updates
        }
    }

    /// A session's symbol: those the application ships. One the user took from SF Symbols on a Mac
    /// has nothing here.
    init?(session name: String) {
      switch name {
      case "terminal": self = .terminal
      case "wrench.and.screwdriver": self = .tools
      case "doc.text": self = .document
      case "bolt": self = .bolt
      case "ladybug": self = .bug
      case "flask": self = .experiment
      case "shippingbox": self = .archive
      case "point.3.connected.trianglepath.dotted": self = .network
      default: return nil
      }
    }

    /// An agent beside its account's quota (#920), by the symbol the Mac shows
    /// (`AgentDescriptor.symbolName`).
    init(agent name: String) {
      self =
        switch name {
        case "asterisk", "sparkles": .spark
        case "chevron.left.forwardslash.chevron.right": .terminal
        case "ladybug", "ant": .bug
        case "point.3.connected.trianglepath.dotted": .network
        default: .agent
        }
    }

    /// What a tool did, by the symbol the Mac shows (`ToolCallSummary`).
    init(tool name: String) {
      self =
        switch name {
        case "checklist", "list.bullet.clipboard", "list.bullet": .list
        case "doc.badge.plus", "doc.text": .document
        case "globe": .web
        case "magnifyingglass": .search
        case "pencil": .edit
        case "person.2": .people
        case "photo": .picture
        case "puzzlepiece.extension": .plugin
        case "questionmark.bubble": .question
        case "terminal": .terminal
        default: .tools
        }
    }

    /// What an agent asks, by the symbol the Mac shows (`RequestPresentation.symbolName`).
    init(request name: String) {
      self =
        switch name {
        case "doc.on.doc": .copy
        case "hand.raised": .hand
        case "keyboard": .keyboard
        case "link": .link
        case "list.bullet.rectangle": .list
        case "lock.open": .unlock
        case "network": .network
        default: Symbol(tool: name)
        }
    }

    /// An option of a question.
    init(mark: FloatingPanelForm.Button.Mark) {
      self =
        mark.allowsMultipleChoices
        ? (mark.isChosen ? .boxChosen : .box) : (mark.isChosen ? .radioChosen : .radio)
    }

    /// A button of the floating panel's header; the others have words.
    init?(_ action: FloatingPanelForm.Action) {
      switch action {
      case .previous: self = .previous
      case .next: self = .next
      case .fold: self = .fold
      default: return nil
      }
    }

    /// A column of the sidebar.
    init(_ status: SessionTaskStatus) {
      self =
        switch status {
        case .todo: .todo
        case .doing: .doing
        case .waiting: .waiting
        case .done: .done
        case .archived: .archive
        }
    }
  }
#endif
