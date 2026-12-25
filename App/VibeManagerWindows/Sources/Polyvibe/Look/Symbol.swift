#if os(Linux) || os(Windows)
  import VibeDomain
  import VibePresentation

  /// The icons of the interface (#881), as each system draws its own: a glyph of Segoe Fluent
  /// Icons on Windows, a symbolic icon of the desktop's theme on Linux.
  enum Symbol: Hashable, Sendable {
    case add, remove, search, settings, back, archive, sort, notes, warning, sessions
    case todo, doing, waiting, done
    case general, conversation, badges, notifications, agent, endpoint, web, people, swap, branch
    case attach, send, stop, sound, muted, terminal
    case phone, template, microphone, ticket, privacy, updates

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
        case .branch: "\u{E9D5}"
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
        }
      }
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
          case .general: ["preferences-system", "emblem-system"]
          case .back: ["go-previous"]
          case .archive: ["package-x-generic", "folder"]
          case .sort: ["view-sort-descending", "view-list"]
          case .notes: ["document-edit", "text-editor", "text-x-generic"]
          case .warning: ["dialog-warning"]
          case .sessions: ["view-grid", "view-app-grid", "utilities-terminal"]
          case .todo: ["radio", "media-record"]
          case .doing: ["media-playback-start"]
          case .waiting: ["media-playback-pause"]
          case .done: ["object-select", "emblem-ok"]
          case .conversation: ["chat-message-new", "user-available", "mail-unread"]
          case .badges: ["color-select", "applications-graphics"]
          case .notifications: ["preferences-system-notifications", "alarm"]
          case .agent: ["utilities-terminal", "starred"]
          case .endpoint: ["network-server"]
          case .web: ["web-browser", "network-workgroup"]
          case .people: ["system-users", "avatar-default"]
          case .swap: ["object-flip-horizontal", "view-refresh"]
          case .branch: ["view-list-tree", "network-workgroup", "view-list"]
          case .attach: ["mail-attachment", "document-open"]
          case .send: ["go-up"]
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
