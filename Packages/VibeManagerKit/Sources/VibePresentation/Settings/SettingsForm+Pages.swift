import Foundation
import VibeApplication
import VibeDomain

/// The pages of the settings window of Windows and Linux (#499), as sections of rows: what the
/// Mac's pages set, through the same models and the same calls, without the Mac's views.
///
/// What only the Mac has is not offered — Full Disk Access, the Dock, macOS's own settings —, nor
/// what a part of the window not ported yet would show; ADR 0047, "Settings (#499)", lists both.
/// Nothing here names a system: a sentence of the Mac's that says "this Mac" is said here with
/// "this computer".
@MainActor
public enum SettingsForm {
  public static var windowTitle: SettingsText {
    .localized(LocalizedStringResource("Settings", bundle: .module))
  }

  public static var cancelTitle: SettingsText {
    .localized(LocalizedStringResource("Cancel", bundle: .module))
  }

  /// The sections of `page`, read now from `model`. Read again whenever the model changes.
  public static func sections(
    of page: SettingsPage, model: AppModel, scope: SettingsWindowScope = .desktop
  ) -> [SettingsFormSection] {
    switch page {
    case .general: general(model)
    case .conversation: conversation(model.conversations)
    case .sessionAppearance: badges(model.appearancePalette)
    case .agent(let id): agent(id, model: model)
    case .coordination: coordination(model.coordination)
    case .templates: templates(model.templates)
    case .worktrees: worktrees(model)
    case .privacy: privacy(model, scope: scope)
    case .requests: requests(model)
    case .webView: webView(model)
    case .dictation: voice(model)
    default: []
    }
  }

  private static func text(_ resource: LocalizedStringResource) -> SettingsText {
    .localized(resource)
  }

  // MARK: - Requests

  /// The floating panel and the palette (#497), the notifications and the alert sound (#508).
  private static func requests(_ model: AppModel) -> [SettingsFormSection] {
    var sections: [SettingsFormSection] = []
    if let panel = model.floatingPanel {
      sections.append(
        SettingsFormSection(
          id: "floating-panel",
          title: text(
            LocalizedStringResource(
              "Floating Panel", bundle: .module, comment: "A section of the Settings window.")),
          rows: [
            SettingsRow(
              id: "floating-panel",
              title: text(
                LocalizedStringResource(
                  "Show requests above other applications", bundle: .module)),
              detail: text(
                LocalizedStringResource(
                  "When Polyvibe is not in front, a small window presents the requests, without taking the keyboard.",
                  bundle: .module,
                  comment: "Under the floating panel's setting, on Windows and Linux.")
              ),
              control: .toggle(isOn: panel.isEnabled, set: { panel.isEnabled = $0 }))
          ] + avatar(model) + (keepsPanelAboveByHand ? [] : [idle(panel)]),
          footer: keepsPanelAboveByHand
            ? text(
              LocalizedStringResource(
                "Under Wayland, the window's menu (Alt+Space) keeps it above the others: “Always on Top”.",
                bundle: .module,
                comment:
                  "Under the floating panel's setting, on Linux. “Always on Top” is the item of GNOME's window menu."
              )) : nil))
    }
    if model.requestNotifier != nil { sections.append(notifications(model)) }
    if let sounds = model.alertSounds { sections.append(sound(sounds, model: model)) }
    sections.append(
      SettingsFormSection(
        id: "palette",
        title: text(
          LocalizedStringResource(
            "Palette", bundle: .module, comment: "A section of the Settings window.")),
        rows: (model.requestNotifier == nil ? [] : [badge(model)]) + [
          SettingsRow(
            id: "expands-palette",
            title: text(
              LocalizedStringResource(
                "Unfold the palette when a request arrives", bundle: .module)),
            control: .toggle(
              isOn: model.expandsPaletteOnRequest, set: { model.expandsPaletteOnRequest = $0 }))
        ]))
    return sections
  }

  /// The system's notifications, greyed out while the floating panel replaces them, as on the Mac.
  private static func notifications(_ model: AppModel) -> SettingsFormSection {
    let isReplaced = model.floatingPanel?.isEnabled ?? false
    var rows = [
      SettingsRow(
        id: "notifies-requests",
        title: text(
          LocalizedStringResource("Notify me of requests and replies", bundle: .module)),
        detail: text(
          LocalizedStringResource(
            "Also when an agent stops. Only while Polyvibe is not in front.", bundle: .module)),
        isEnabled: !isReplaced,
        control: .toggle(isOn: model.notifiesRequests, set: { model.notifiesRequests = $0 })),
      SettingsRow(
        id: "notification-content",
        title: text(LocalizedStringResource("Notifications show", bundle: .module)),
        isEnabled: !isReplaced && model.notifiesRequests,
        control: .choice(
          selection: model.requestNotificationContent == .detail ? "detail" : "kind",
          options: [
            SettingsOption(
              id: "kind",
              title: text(LocalizedStringResource("The kind of request", bundle: .module))
            ),
            SettingsOption(
              id: "detail",
              title: text(LocalizedStringResource("The command or the question", bundle: .module))),
          ],
          set: { model.requestNotificationContent = $0 == "detail" ? .detail : .kind })),
    ]
    if model.systemAllowsNotifications == false, model.notifiesRequests, !isReplaced {
      rows.append(
        SettingsRow(
          id: "notifications-off",
          title: text(
            LocalizedStringResource("Notifications are turned off for Polyvibe.", bundle: .module)),
          tone: .warning, control: .text,
          buttons: model.openNotificationSettings.map { open in
            [
              SettingsButton(
                id: "open-notification-settings",
                title: text(
                  LocalizedStringResource(
                    "Open Notification Settings…", bundle: .module,
                    comment: "Opens the system's own settings, on Windows.")), perform: open)
            ]
          } ?? []))
    }
    return SettingsFormSection(
      id: "notifications",
      title: text(
        LocalizedStringResource(
          "Notifications", bundle: .module, comment: "A section of the Settings window.")),
      rows: rows,
      footer: isReplaced
        ? text(
          LocalizedStringResource(
            "The floating panel presents the requests: no notification is posted while it is on.",
            bundle: .module)) : nil)
  }

  /// The alert sound: the one in use, heard when it is chosen, and the way to the page that makes
  /// others.
  private static func sound(
    _ sounds: AlertSoundLibraryModel, model: AppModel
  ) -> SettingsFormSection {
    SettingsFormSection(
      id: "sound",
      title: text(
        LocalizedStringResource(
          "Sound", bundle: .module, comment: "A section of the Settings window.")),
      rows: [
        SettingsRow(
          id: "alert-sound", title: text(LocalizedStringResource("Alert sound", bundle: .module)),
          detail: text(
            LocalizedStringResource(
              "When a session out of sight needs you. Others are made in Sounds.", bundle: .module)),
          control: .choice(
            selection: sounds.inUse.rawValue,
            options: sounds.choices.map {
              SettingsOption(
                id: $0.rawValue,
                title: .verbatim(
                  SettingsRow.fitted(AlertSoundPresentation.name(of: $0, in: sounds))))
            },
            set: {
              guard let choice = AlertSoundChoice(rawValue: $0), choice != sounds.inUse else {
                return
              }
              sounds.use(choice)
              sounds.play(choice)
            }),
          buttons: [
            SettingsButton(
              id: "play-alert-sound",
              title: text(LocalizedStringResource("Play the Alert Sound", bundle: .module)),
              isEnabled: sounds.inUse != .none, perform: { sounds.play(sounds.inUse) }),
            SettingsButton(
              id: "manage-alert-sounds",
              title: text(LocalizedStringResource("Manage Sounds…", bundle: .module)),
              perform: { model.settingsPage = .alertSounds }),
          ])
      ])
  }

  private static func badge(_ model: AppModel) -> SettingsRow {
    SettingsRow(
      id: "request-badge",
      title: text(
        LocalizedStringResource(
          "Show the number of requests on the application’s icon", bundle: .module,
          comment: "The icon in the taskbar of Windows, or in the dock of Linux.")),
      control: .toggle(
        isOn: model.showsRequestDockBadge, set: { model.showsRequestDockBadge = $0 }))
  }

  /// The avatar the floating panel shows (#510): the default one or one kept, never a draft, and
  /// the way to the page that makes them.
  private static func avatar(_ model: AppModel) -> [SettingsRow] {
    guard let avatars = model.avatarLibrary as? any AvatarChoosing else { return [] }
    // One that cannot be read, or lacks expressions, cannot be chosen; in use, it is still shown.
    let choices = avatars.entries.filter {
      !$0.isDraft && ($0.problem == nil || $0.id == avatars.inUse)
    }
    let damage: String? =
      switch choices.first(where: { $0.id == avatars.inUse })?.problem {
      case .incomplete(let missing)?: AvatarPageWording.incompleteHelp(missing.count)
      case .unreadable?: AvatarPageWording.unreadableHelp
      default: nil
      }
    return [
      SettingsRow(
        id: "avatar",
        title: text(
          LocalizedStringResource(
            "Avatar", bundle: .module, comment: "The avatar of the floating panel.")),
        detail: damage.map { .verbatim($0) }
          ?? (avatars.problem == .using
            ? text(AvatarPresentation.message(for: .using))
            : text(
              LocalizedStringResource(
                "The one that presents the requests. Others are made in Avatars.", bundle: .module))),
        control: .choice(
          selection: avatars.inUse.description,
          options: choices.map {
            SettingsOption(
              id: $0.id.description,
              title: .verbatim(DisplaySafeText.visible(AvatarPresentation.name(of: $0))))
          },
          set: { choice in
            guard let id = AvatarID(choice) else { return }
            Task { await avatars.use(id) }
          }),
        buttons: [
          SettingsButton(
            id: "manage-avatars",
            title: text(LocalizedStringResource("Manage Avatars…", bundle: .module)),
            perform: { model.settingsPage = .avatars })
        ])
    ]
  }

  private static func idle(_ panel: FloatingRequestPanelModel) -> SettingsRow {
    SettingsRow(
      id: "floating-panel-idle",
      title: text(LocalizedStringResource("With no pending request", bundle: .module)),
      isEnabled: panel.isEnabled,
      control: .choice(
        selection: panel.idle == .avatarOnly ? "avatar" : "hidden",
        options: [
          SettingsOption(
            id: "hidden", title: text(LocalizedStringResource("Hide the panel", bundle: .module))),
          SettingsOption(
            id: "avatar",
            title: text(LocalizedStringResource("Keep the avatar on screen", bundle: .module))),
        ],
        set: { panel.idle = $0 == "avatar" ? .avatarOnly : .hidden }))
  }

  /// No application puts its window above the others under Wayland: only its user does.
  private static var keepsPanelAboveByHand: Bool {
    #if os(Linux)
      ProcessInfo.processInfo.environment["WAYLAND_DISPLAY"]?.isEmpty == false
    #else
      false
    #endif
  }

  // MARK: - General

  private static func general(_ model: AppModel) -> [SettingsFormSection] {
    let conversations = model.conversations
    var sections = [
      SettingsFormSection(
        id: "sessions",
        title: text(
          LocalizedStringResource(
            "Sessions", bundle: .module, comment: "A section of the Settings window.")),
        rows: [
          SettingsRow(
            id: "open-sessions-in",
            title: text(LocalizedStringResource("Open sessions in", bundle: .module)),
            detail: text(
              LocalizedStringResource(
                "Each session can then be switched, and keeps its choice.", bundle: .module,
                comment:
                  "Under the setting that opens new sessions on their conversation or their terminal."
              )),
            control: .choice(
              selection: conversations.appearance.defaultPresentation.rawValue,
              options: [
                SettingsOption(
                  id: SessionPresentation.conversation.rawValue,
                  title: text(LocalizedStringResource("Conversation", bundle: .module))),
                SettingsOption(
                  id: SessionPresentation.terminal.rawValue,
                  title: text(LocalizedStringResource("Terminal", bundle: .module))),
              ],
              set: { id in
                guard let presentation = SessionPresentation(rawValue: id) else { return }
                conversations.appearance.defaultPresentation = presentation
              })),
          SettingsRow(
            id: "confirm-stopping",
            title: text(
              LocalizedStringResource(
                "Ask before closing or archiving a session where work is running",
                bundle: .module)),
            control: .toggle(
              isOn: model.confirmsStoppingRunningAgent,
              set: { model.confirmsStoppingRunningAgent = $0 })),
          SettingsRow(
            id: "set-aside-close",
            title: text(
              LocalizedStringResource(
                "When a running session moves to To Do or Waiting", bundle: .module)),
            detail: text(
              LocalizedStringResource("Moving a session to Done always closes it.", bundle: .module)
            ),
            control: .choice(
              selection: model.setAsideClose.rawValue,
              options: [
                SettingsOption(id: SetAsideClose.ask.rawValue, title: ask),
                SettingsOption(
                  id: SetAsideClose.close.rawValue,
                  title: text(
                    LocalizedStringResource(
                      "Close it", bundle: .module,
                      comment: "What to do when a running session moves to To Do or Waiting."))),
                SettingsOption(
                  id: SetAsideClose.keepOpen.rawValue,
                  title: text(
                    LocalizedStringResource(
                      "Keep it open", bundle: .module,
                      comment: "What to do when a running session moves to To Do or Waiting."))),
              ],
              set: { id in
                guard let close = SetAsideClose(rawValue: id) else { return }
                model.setAsideClose = close
              })),
          SettingsRow(
            id: "quit-behavior",
            title: text(
              LocalizedStringResource("When quitting with agents running", bundle: .module)),
            detail: text(
              LocalizedStringResource(
                """
                Agents kept running go on working in the background, and are back on screen as \
                they are the next time Polyvibe is opened. A restart of the computer stops them.
                """,
                bundle: .module, comment: "Under the setting of what quitting does to agents.")),
            control: .choice(
              selection: model.quitBehavior.rawValue,
              options: [
                SettingsOption(
                  id: QuitBehavior.ask.rawValue,
                  title: text(
                    LocalizedStringResource(
                      "Ask", bundle: .module,
                      comment: "What to do when quitting with agents running."))),
                SettingsOption(
                  id: QuitBehavior.keepRunning.rawValue,
                  title: text(
                    LocalizedStringResource(
                      "Keep them running", bundle: .module,
                      comment: "What to do when quitting with agents running."))),
                SettingsOption(
                  id: QuitBehavior.stopAll.rawValue,
                  title: text(
                    LocalizedStringResource(
                      "Stop them", bundle: .module,
                      comment: "What to do when quitting with agents running."))),
              ],
              set: { id in
                guard let behavior = QuitBehavior(rawValue: id) else { return }
                model.quitBehavior = behavior
              })),
        ])
    ]
    if let terminals = model.terminals {
      sections.append(
        SettingsFormSection(
          id: "side-terminals",
          title: text(
            LocalizedStringResource(
              "Side Terminals", bundle: .module, comment: "A section of the Settings window.")),
          rows: [
            SettingsRow(
              id: "keep-scrollback",
              title: text(
                LocalizedStringResource("Keep the history of side terminals", bundle: .module)),
              detail: text(
                LocalizedStringResource(
                  """
                  What each side terminal showed is written to disk, so that it is still there \
                  when its session is reopened or Polyvibe relaunched. It stays on this computer, \
                  readable by you alone. Turned off, the histories already kept are erased.
                  """,
                  bundle: .module,
                  comment: "Under the setting that keeps what the side terminals showed.")),
              control: .toggle(
                isOn: terminals.keepsScrollback,
                set: { keeps in Task { await terminals.setKeepsScrollback(keeps) } }))
          ]))
    }
    if let usage = model.usage {
      sections.append(quotas(usage))
    }
    return sections
  }

  private static var ask: SettingsText {
    text(
      LocalizedStringResource(
        "Ask", bundle: .module, comment: "A setting's answer: the question is asked each time."))
  }

  private static func quotas(_ usage: UsageModel) -> SettingsFormSection {
    let quotas = usage.quotas
    var rows = [
      SettingsRow(
        id: "quota-display",
        title: text(LocalizedStringResource("Show quotas as", bundle: .module)),
        isEnabled: usage.isTrackingEnabled,
        control: .choice(
          selection: quotas.display.rawValue,
          options: [
            SettingsOption(
              id: QuotaModel.Display.used.rawValue,
              title: text(LocalizedStringResource("Used", bundle: .module))),
            SettingsOption(
              id: QuotaModel.Display.remaining.rawValue,
              title: text(LocalizedStringResource("Left", bundle: .module))),
          ],
          set: { id in
            guard let display = QuotaModel.Display(rawValue: id) else { return }
            quotas.display = display
          })),
      SettingsRow(
        id: "currency",
        title: text(LocalizedStringResource("Currency of costs", bundle: .module)),
        detail: text(
          LocalizedStringResource(
            "Prices are in US dollars, converted at the European Central Bank's reference rate, downloaded at most once a day.",
            bundle: .module,
            comment: "Under the currency of costs: where the rate comes from (#599).")),
        isEnabled: usage.isTrackingEnabled,
        control: .choice(
          selection: usage.currencyCode,
          options: CostCurrency.codes.map {
            SettingsOption(id: $0, title: .verbatim(currencyName(of: $0, locale: .current)))
          },
          set: { usage.currencyCode = $0 })),
    ]
    if !usage.isTrackingEnabled {
      rows.append(
        SettingsRow(
          id: "quota-tracking-off",
          title: text(
            LocalizedStringResource(
              "Usage tracking is off: turn on Track agent usage in Privacy to see quotas and costs.",
              bundle: .module,
              comment: "Under the quota and currency settings while usage tracking is off (#599).")
          ),
          tone: .warning, control: .text))
    }
    return SettingsFormSection(
      id: "quotas",
      title: text(
        LocalizedStringResource(
          "Quotas and Costs", bundle: .module, comment: "A section of the Settings window.")),
      rows: rows)
  }

  /// “Euro (EUR)”, as the Mac's settings name a currency.
  package static func currencyName(of code: String, locale: Locale) -> String {
    let name = locale.localizedString(forCurrencyCode: code) ?? code
    return "\(name.prefix(1).uppercased() + name.dropFirst()) (\(code))"
  }

  // MARK: - Conversation

  private static func conversation(_ conversations: ConversationWorkspace) -> [SettingsFormSection]
  {
    let appearance = conversations.appearance
    let themes = conversations.themes.offered
    func change(_ edit: @escaping @MainActor (inout ConversationAppearance) -> Void)
      -> @MainActor () -> Void
    {
      { edit(&conversations.appearance) }
    }
    func toggle(
      _ id: String, _ title: LocalizedStringResource,
      _ keyPath: WritableKeyPath<ConversationAppearance, Bool>, isEnabled: Bool = true,
      detail: LocalizedStringResource? = nil
    ) -> SettingsRow {
      SettingsRow(
        id: id, title: text(title), detail: detail.map(text), isEnabled: isEnabled,
        control: .toggle(
          isOn: appearance[keyPath: keyPath],
          set: { conversations.appearance[keyPath: keyPath] = $0 }))
    }
    func themeChoice(
      _ id: String, _ title: LocalizedStringResource, selection: String, dark: Bool?,
      set: @escaping @MainActor (String) -> Void
    ) -> SettingsRow {
      // The themes of the mode first, as the Mac's grid shows them; the one chosen is kept even
      // when it is gone, so that the choice still reads.
      let offered = themes.filter { dark == nil || $0.isDark == dark }
      var options = offered.map {
        SettingsOption(id: $0.id, title: themeName($0), theme: $0.applying(appearance))
      }
      if !options.contains(where: { $0.id == selection }) {
        options.append(SettingsOption(id: selection, title: .verbatim(selection)))
      }
      return SettingsRow(
        id: id, title: text(title),
        control: .choice(selection: selection, options: options, set: set))
    }
    var themeRows = [
      toggle(
        "follow-mode",
        LocalizedStringResource("Follow light and dark mode", bundle: .module),
        \.followsSystemAppearance)
    ]
    if appearance.followsSystemAppearance {
      themeRows.append(
        themeChoice(
          "light-theme",
          LocalizedStringResource(
            "Theme in light mode", bundle: .module,
            comment: "Settings › Conversation: the theme used while the system is light."),
          selection: appearance.lightTheme, dark: false,
          set: { conversations.appearance.lightTheme = $0 }))
      themeRows.append(
        themeChoice(
          "dark-theme",
          LocalizedStringResource(
            "Theme in dark mode", bundle: .module,
            comment: "Settings › Conversation: the theme used while the system is dark."),
          selection: appearance.darkTheme, dark: true,
          set: { conversations.appearance.darkTheme = $0 }))
    } else {
      themeRows.append(
        themeChoice(
          "theme", LocalizedStringResource("Theme", bundle: .module),
          selection: appearance.lightTheme, dark: nil,
          set: { conversations.appearance.lightTheme = $0 }))
    }
    let accents = ConversationAppearance.Accent.allCases.filter {
      $0 != .custom || appearance.accent == .custom
    }
    let display: [SettingsRow] = [
      SettingsRow(
        id: "accent", title: text(LocalizedStringResource("Accent colour", bundle: .module)),
        control: .choice(
          selection: appearance.accent.rawValue,
          options: accents.map { SettingsOption(id: $0.rawValue, title: text(accentName($0))) },
          set: { id in
            guard let accent = ConversationAppearance.Accent(rawValue: id) else { return }
            conversations.appearance.accent = accent
          })),
      SettingsRow(
        id: "text-size", title: text(LocalizedStringResource("Text size", bundle: .module)),
        detail: text(
          LocalizedStringResource(
            "Also sizes the terminals.", bundle: .module,
            comment: "Under the text size setting: it also sizes the terminals.")),
        control: .choice(
          selection: appearance.textSize.rawValue,
          options: [
            SettingsOption(
              id: ConversationAppearance.TextSize.small.rawValue,
              title: text(LocalizedStringResource("Small", bundle: .module))),
            SettingsOption(
              id: ConversationAppearance.TextSize.medium.rawValue,
              title: text(LocalizedStringResource("Medium", bundle: .module))),
            SettingsOption(
              id: ConversationAppearance.TextSize.large.rawValue,
              title: text(LocalizedStringResource("Large", bundle: .module))),
            SettingsOption(
              id: ConversationAppearance.TextSize.extraLarge.rawValue,
              title: text(LocalizedStringResource("Extra Large", bundle: .module))),
          ],
          set: { id in
            guard let size = ConversationAppearance.TextSize(rawValue: id) else { return }
            conversations.appearance.textSize = size
          })),
      SettingsRow(
        id: "density", title: text(LocalizedStringResource("Density", bundle: .module)),
        control: .choice(
          selection: appearance.density.rawValue,
          options: [
            SettingsOption(
              id: ConversationAppearance.Density.compact.rawValue,
              title: text(LocalizedStringResource("Compact", bundle: .module))),
            SettingsOption(
              id: ConversationAppearance.Density.comfortable.rawValue,
              title: text(LocalizedStringResource("Comfortable", bundle: .module))),
          ],
          set: { id in
            guard let density = ConversationAppearance.Density(rawValue: id) else { return }
            conversations.appearance.density = density
          })),
      SettingsRow(
        id: "user-messages", title: text(LocalizedStringResource("Your messages", bundle: .module)),
        control: .choice(
          selection: appearance.userMessageStyle.rawValue,
          options: [
            SettingsOption(
              id: ConversationAppearance.UserMessageStyle.bubbles.rawValue,
              title: text(LocalizedStringResource("Bubbles", bundle: .module))),
            SettingsOption(
              id: ConversationAppearance.UserMessageStyle.lines.rawValue,
              title: text(LocalizedStringResource("Lines", bundle: .module))),
          ],
          set: { id in
            guard let style = ConversationAppearance.UserMessageStyle(rawValue: id) else { return }
            conversations.appearance.userMessageStyle = style
          })),
      toggle(
        "overview",
        LocalizedStringResource("Show the overview beside the conversation", bundle: .module),
        \.showsOverview,
        detail: LocalizedStringResource(
          "Bookmarks and key moments come with the overview. Hidden with it, they are kept, and come back with it.",
          bundle: .module)),
      toggle(
        "compress-overview",
        LocalizedStringResource(
          "Give the latest messages more room in the overview", bundle: .module),
        \.compressesOlderOverview, isEnabled: appearance.showsOverview),
    ]
    let details = [
      toggle(
        "group-calls",
        LocalizedStringResource("Group consecutive calls of the same kind", bundle: .module),
        \.groupsToolCalls),
      toggle(
        "expand-failures", LocalizedStringResource("Unfold a failed call", bundle: .module),
        \.expandsFailures),
      toggle(
        "expand-edits", LocalizedStringResource("Unfold file edits", bundle: .module),
        \.expandsEdits),
      toggle(
        "reasoning", LocalizedStringResource("Show reasoning rows", bundle: .module),
        \.showsReasoning),
      toggle(
        "wrap-code", LocalizedStringResource("Wrap lines in code blocks", bundle: .module),
        \.wrapsCode),
      toggle(
        "diff-line-numbers", LocalizedStringResource("Line numbers in diffs", bundle: .module),
        \.showsDiffLineNumbers),
    ]
    return [
      SettingsFormSection(
        id: "theme", title: text(LocalizedStringResource("Theme", bundle: .module)),
        rows: themeRows),
      SettingsFormSection(
        id: "display", title: text(LocalizedStringResource("Display", bundle: .module)),
        rows: display),
      SettingsFormSection(
        id: "technical", title: text(LocalizedStringResource("Technical details", bundle: .module)),
        rows: details),
      SettingsFormSection(
        id: "restore", title: nil,
        rows: [
          SettingsRow(
            id: "restore-defaults",
            title: text(LocalizedStringResource("Restore Defaults", bundle: .module)),
            control: .text,
            buttons: [
              SettingsButton(
                id: "restore-defaults",
                title: text(LocalizedStringResource("Restore Defaults", bundle: .module)),
                isEnabled: appearance != ConversationAppearance(),
                perform: change { $0 = ConversationAppearance() })
            ])
        ]),
    ]
  }

  /// A theme's name: the user's own for a theme of theirs, the shipped one's otherwise.
  package static func themeName(_ theme: ConversationTheme) -> SettingsText {
    if let name = theme.personalName { return .verbatim(name) }
    return switch theme.id {
    case "system-light": text(LocalizedStringResource("System Light", bundle: .module))
    case "system-dark": text(LocalizedStringResource("System Dark", bundle: .module))
    case "paper": text(LocalizedStringResource("Paper", bundle: .module))
    case "night": text(LocalizedStringResource("Night", bundle: .module))
    case "terminal":
      text(
        LocalizedStringResource(
          "theme.terminal", defaultValue: "Terminal", bundle: .module,
          comment: "The name of a theme that looks like a terminal."))
    case "high-contrast", "high-contrast-dark":
      text(LocalizedStringResource("High Contrast", bundle: .module))
    default: .verbatim(theme.id)
    }
  }

  package static func accentName(_ accent: ConversationAppearance.Accent)
    -> LocalizedStringResource
  {
    switch accent {
    case .theme: LocalizedStringResource("The theme's", bundle: .module)
    case .blue: LocalizedStringResource("Blue", bundle: .module)
    case .purple: LocalizedStringResource("Purple", bundle: .module)
    case .pink: LocalizedStringResource("Pink", bundle: .module)
    case .orange: LocalizedStringResource("Orange", bundle: .module)
    case .green: LocalizedStringResource("Green", bundle: .module)
    case .graphite: LocalizedStringResource("Graphite", bundle: .module)
    case .custom: LocalizedStringResource("Custom colour", bundle: .module)
    }
  }

  // MARK: - Badges

  private static func badges(_ model: SessionAppearancePaletteModel) -> [SettingsFormSection] {
    let palette = model.palette
    let remove = text(LocalizedStringResource("Remove", bundle: .module))
    let restore = text(LocalizedStringResource("Restore Defaults", bundle: .module))
    let lost = text(
      LocalizedStringResource("Your additions and your order are lost.", bundle: .module))
    let symbols = palette.symbols.map { symbol in
      SettingsRow(
        id: "symbol-\(symbol)",
        title: text(
          SessionSymbolName.label(for: symbol) { $0.replacingOccurrences(of: ".", with: " ") }),
        control: .text,
        buttons: [
          SettingsButton(
            id: "remove", title: remove, isEnabled: palette.canRemoveSymbol,
            perform: { model.update { $0.removeSymbol(symbol) } })
        ], symbolName: symbol)
    }
    var colours = palette.swatches.map { swatch in
      SettingsRow(
        id: "swatch-\(swatch.hex)",
        title: .verbatim(swatch.displayName.map { "\($0) · \(swatch.hex)" } ?? swatch.hex),
        control: .swatch(hex: swatch.hex),
        buttons: [
          SettingsButton(
            id: "remove", title: remove, isEnabled: palette.canRemoveSwatch,
            perform: { model.update { $0.removeSwatch(swatch.hex) } })
        ])
    }
    colours.append(
      SettingsRow(
        id: "add-swatch",
        title: text(LocalizedStringResource("Add a Colour", bundle: .module)),
        isEnabled: palette.canAddSwatch,
        control: .entry(
          placeholder: .verbatim("#5E5CE6"),
          submit: text(LocalizedStringResource("Add a Colour", bundle: .module)),
          perform: { typed in
            guard let hex = SessionAppearancePalette.normalizedHex(typed),
              SessionAppearancePalette.isLegible(hex), !model.palette.containsColor(hex)
            else { return false }
            var added = false
            model.update { added = $0.addSwatch(SessionAppearancePalette.Swatch(hex: hex)) }
            return added
          })))
    return [
      SettingsFormSection(
        id: "symbols",
        title: text(
          LocalizedStringResource(
            "Symbols", bundle: .module, comment: "A section of the Badges settings.")),
        rows: symbols
          + [
            SettingsRow(
              id: "restore-symbols", title: restore, control: .text,
              buttons: [
                SettingsButton(
                  id: "restore-symbols", title: restore,
                  isEnabled: palette.symbols != SessionAppearancePalette.default.symbols,
                  confirmation: SettingsConfirmation(
                    title: text(
                      LocalizedStringResource("Restore the shipped symbols?", bundle: .module)),
                    message: lost, confirm: restore),
                  perform: { model.update { $0.restoreDefaultSymbols() } })
              ])
          ],
        footer: text(
          LocalizedStringResource(
            "Offered when a session or a template is given its appearance.", bundle: .module,
            comment: "Under the symbols of the Badges settings."))),
      SettingsFormSection(
        id: "colours",
        title: text(
          LocalizedStringResource(
            "Colours", bundle: .module, comment: "A section of the Badges settings.")),
        rows: colours
          + [
            SettingsRow(
              id: "restore-colours", title: restore, control: .text,
              buttons: [
                SettingsButton(
                  id: "restore-colours", title: restore,
                  isEnabled: palette.swatches != SessionAppearancePalette.default.swatches,
                  confirmation: SettingsConfirmation(
                    title: text(
                      LocalizedStringResource("Restore the shipped colours?", bundle: .module)),
                    message: lost, confirm: restore),
                  perform: { model.update { $0.restoreDefaultSwatches() } })
              ])
          ],
        footer: text(
          LocalizedStringResource(
            "The symbol is drawn in white: a colour is only accepted if it can be read on it.",
            bundle: .module))),
      SettingsFormSection(
        id: "kept", title: nil,
        rows: [
          SettingsRow(
            id: "kept",
            title: text(
              LocalizedStringResource(
                "Sessions already made keep their symbol and colour, even one no longer in these lists.",
                bundle: .module)),
            control: .text)
        ]),
    ]
  }

  // MARK: - An agent

  private static func agent(_ id: AgentProviderID, model: AppModel) -> [SettingsFormSection] {
    guard let agent = model.settingsAgents.first(where: { $0.id == id }) else { return [] }
    let diagnostic = model.agentDiagnostics.first { $0.providerID == id }
    var identity = [
      SettingsRow(
        id: "status", title: .verbatim(agent.displayName),
        detail: diagnostic.map {
          $0.state == .notFound
            ? text(LocalizedStringResource("Not found", bundle: .module))
            : .verbatim($0.summary)
        },
        tone: diagnostic.map { $0.state == .available ? .success : .warning } ?? .normal,
        control: .text,
        buttons: [
          SettingsButton(
            id: "detect-again",
            title: text(LocalizedStringResource("Detect Again", bundle: .module)),
            isEnabled: !model.isRefreshingAgents,
            perform: { Task { await model.refreshAgents(forceRefresh: true) } })
        ] + executableButtons(of: id, diagnostic: diagnostic, model: model))
    ]
    identity += (diagnostic?.explanations ?? []).enumerated().map { index, explanation in
      SettingsRow(
        id: "explanation-\(index)", title: .verbatim(explanation), tone: .warning, control: .text)
    }
    if let installation = diagnostic?.installation {
      identity.append(
        SettingsRow(
          id: "location",
          title: text(
            LocalizedStringResource(
              "Location", bundle: .module, comment: "Where an agent's command-line tool is.")),
          control: .value(.verbatim(installation.executablePath))))
      if let version = installation.version {
        identity.append(
          SettingsRow(
            id: "version", title: text(LocalizedStringResource("Version", bundle: .module)),
            control: .value(.verbatim(String(describing: version)))))
      }
    }
    var sections = [SettingsFormSection(id: "identity", title: nil, rows: identity)]
    if let diagnostic, let search = diagnostic.search, !diagnostic.state.isUsable {
      sections.append(searched(search, diagnostic: diagnostic, model: model))
    }
    let isCodex =
      id.rawValue == "codex"
      || model.agentAccounts?.accounts.contains(where: {
        $0.providerID == id.rawValue && $0.harness == .codex
      }) == true
    if id.rawValue == "antigravity" || isCodex {
      var rows = [approvalMode(of: id, model: model)]
      if id.rawValue == "antigravity" {
        rows.append(
          SettingsRow(
            id: "antigravity-automatic",
            title: text(
              LocalizedStringResource(
                "Automatic mode requires a personal Antigravity account and the terminal sandbox.",
                bundle: .module)),
            control: .text))
      }
      sections.append(SettingsFormSection(id: "approval", title: nil, rows: rows))
    }
    if model.hookTrustingAgents.contains(where: { $0.id == id }) {
      sections.append(
        SettingsFormSection(
          id: "activity",
          title: text(
            LocalizedStringResource(
              "Activity", bundle: .module, comment: "A section of an agent's page of the Settings.")
          ),
          rows: [
            SettingsRow(
              id: "track-activity",
              title: text(
                LocalizedStringResource(
                  "Track \(agent.displayName) activity", bundle: .module,
                  comment: "A setting; the argument is the agent's name.")),
              detail: text(
                LocalizedStringResource(
                  "Shows in the sidebar when it works, asks a question or has finished. Needs hooks \(agent.displayName) asks you to approve once.",
                  bundle: .module,
                  comment:
                    "Under the setting that tracks an agent's activity; the argument is the agent's name."
                )),
              control: .toggle(
                isOn: model.reportsActivity[id] ?? true,
                set: { model.setReportsActivity($0, for: id) }))
          ]))
    }
    if model.asides.isOffered(by: id) {
      sections.append(
        SettingsFormSection(
          id: "aside",
          title: text(
            LocalizedStringResource(
              "Aside", bundle: .module, comment: "A section of an agent's page of the Settings.")),
          rows: [asideModel(of: id, model: model)]))
    }
    // Only an agent whose conversation is resumed: a restart that starts another one is not done
    // behind the user's back (#409).
    if agent.capabilities.supportsResume {
      sections.append(
        SettingsFormSection(
          id: "updates",
          title: text(
            LocalizedStringResource(
              "Updates", bundle: .module, comment: "A section of an agent's page of the Settings.")
          ),
          rows: [
            SettingsRow(
              id: "restart-after-update",
              title: text(
                LocalizedStringResource("Restart Sessions After an Update", bundle: .module)),
              detail: text(
                LocalizedStringResource(
                  """
                  When \(agent.displayName) is updated, its open sessions restart on the new \
                  version as soon as they are done, their conversation resumed.
                  """, bundle: .module, comment: "An agent's name.")),
              control: .toggle(
                isOn: model.restartsAutomaticallyOnUpdate(id),
                set: { model.setRestartsAutomaticallyOnUpdate($0, for: id) }))
          ]))
    }
    return sections
  }

  /// The program picked by the user, and the way back to the search (#880).
  private static func executableButtons(
    of id: AgentProviderID, diagnostic: AgentDiagnostic?, model: AppModel
  ) -> [SettingsButton] {
    guard let executables = model.agentExecutables, diagnostic?.search != nil else { return [] }
    var buttons = [
      SettingsButton(
        id: "choose-program", title: .verbatim(AgentSearchWording.chooseProgram),
        isEnabled: !model.isRefreshingAgents,
        perform: { Task { await model.chooseAgentExecutable(for: id) } })
    ]
    if executables.path(for: id) != nil {
      buttons.append(
        SettingsButton(
          id: "search-automatically", title: .verbatim(AgentSearchWording.searchAutomatically),
          isEnabled: !model.isRefreshingAgents,
          perform: { Task { await model.setAgentExecutable(nil, for: id) } }))
    }
    return buttons
  }

  /// The folders searched, whole on this screen; the report to send has them redacted.
  private static func searched(
    _ search: AgentSearchTrail, diagnostic: AgentDiagnostic, model: AppModel
  ) -> SettingsFormSection {
    SettingsFormSection(
      id: "searched", title: nil,
      rows: [
        SettingsRow(
          id: "folders", title: .verbatim(AgentSearchWording.whereItLooked),
          detail: search.folders.isEmpty
            ? nil : .verbatim(search.folders.joined(separator: "\n")),
          control: .text,
          buttons: [
            SettingsButton(
              id: "copy-report", title: .verbatim(AgentSearchWording.copyReport),
              isEnabled: model.agentExecutables?.copy != nil,
              perform: { model.agentExecutables?.copy?(diagnostic.exportText()) })
          ])
      ])
  }

  private static func approvalMode(of id: AgentProviderID, model: AppModel) -> SettingsRow {
    let cli = "cli"
    return SettingsRow(
      id: "approval-mode", title: text(LocalizedStringResource("Approval mode", bundle: .module)),
      detail: text(
        LocalizedStringResource(
          "Auto reviews permission requests for you while keeping the sandbox. Changes apply to new or restarted sessions. In Codex, a conversation opened with /new keeps the session’s mode.",
          bundle: .module)),
      control: .choice(
        selection: model.approvalMode(for: id)?.rawValue ?? cli,
        options: [
          SettingsOption(
            id: cli,
            title: text(
              LocalizedStringResource(
                "As Set in the CLI", bundle: .module,
                comment: "An approval mode: the agent's command-line tool's own setting applies."))),
          SettingsOption(
            id: AgentApprovalMode.manual.rawValue,
            title: text(LocalizedStringResource("Manual", bundle: .module))),
          SettingsOption(
            id: AgentApprovalMode.autoReview.rawValue,
            title: text(LocalizedStringResource("Automatic", bundle: .module))),
        ],
        set: { chosen in model.setApprovalMode(AgentApprovalMode(rawValue: chosen), for: id) }))
  }

  private static func asideModel(of id: AgentProviderID, model: AppModel) -> SettingsRow {
    var models = model.agentChoices?.agents.first { $0.id == id }?.models ?? []
    let choice = model.asides.modelChoice(for: id)
    if case .model(let chosen) = choice, !models.contains(where: { $0.id == chosen }) {
      models.append(AgentModel(id: chosen, displayName: chosen))
    }
    func optionID(_ choice: AsideModelChoice) -> String {
      switch choice {
      case .leastExpensive: "least-expensive"
      case .session: "session"
      case .model(let id): "model:\(id)"
      }
    }
    return SettingsRow(
      id: "aside-model", title: text(LocalizedStringResource("Model", bundle: .module)),
      detail: text(
        LocalizedStringResource(
          "Each question reads the whole conversation again, so a smaller model costs much less.",
          bundle: .module, comment: "Under the choice of the model of an agent's asides.")),
      control: .choice(
        selection: optionID(choice),
        options: [
          SettingsOption(
            id: optionID(.leastExpensive),
            title: text(
              LocalizedStringResource(
                "Least Expensive", bundle: .module,
                comment: "A choice of model for an agent's asides."))),
          SettingsOption(
            id: optionID(.session),
            title: text(
              LocalizedStringResource(
                "Same as the Session", bundle: .module,
                comment: "A choice of model for an agent's asides."))),
        ]
          + models.map {
            SettingsOption(id: optionID(.model($0.id)), title: .verbatim($0.displayName))
          },
        set: { chosen in
          let choice: AsideModelChoice =
            switch chosen {
            case optionID(.leastExpensive): .leastExpensive
            case optionID(.session): .session
            default: .model(String(chosen.dropFirst("model:".count)))
            }
          model.asides.setModelChoice(choice, for: id)
        }))
  }

  // MARK: - Coordination

  private static func coordination(_ coordination: CoordinationModel) -> [SettingsFormSection] {
    [
      SettingsFormSection(
        id: "coordinators",
        title: text(
          LocalizedStringResource(
            "Coordinator Sessions", bundle: .module,
            comment: "A section of Settings › Coordination.")
        ),
        rows: [
          SettingsRow(
            id: "running-children",
            title: text(
              LocalizedStringResource(
                "Children running at once: \(coordination.maximumRunningChildren)",
                bundle: .module,
                comment:
                  "Settings › Coordination: how many child sessions of a coordinator may run."
              )),
            detail: text(
              LocalizedStringResource(
                "A coordinator starts no more agents than this at once. Each one takes the computer’s memory and tokens.",
                bundle: .module,
                comment: "Under the number of children a coordinator may run at once.")),
            control: .stepper(
              value: coordination.maximumRunningChildren,
              range: CoordinationLimits.runningChildren,
              set: { coordination.maximumRunningChildren = $0 })),
          SettingsRow(
            id: "compact-coordinators",
            title: text(
              LocalizedStringResource(
                "Compact a coordinator at rest", bundle: .module,
                comment:
                  "Settings › Coordination: the application compacts a coordinator’s context."
              )),
            detail: text(
              LocalizedStringResource(
                "Polyvibe asks a coordinator to compact its conversation when its context has grown, before it is told about its children, so that each event costs fewer tokens. Needs usage tracking and Claude Code.",
                bundle: .module)),
            control: .toggle(
              isOn: coordination.compactsCoordinators,
              set: { coordination.compactsCoordinators = $0 })),
        ],
        footer: text(
          LocalizedStringResource(
            """
            A coordinator session creates and follows child sessions, one per task. It never \
            answers a child’s permission or question for you: they wait for you in the palette.
            """,
            bundle: .module)))
    ]
  }

  // MARK: - Worktrees

  private static func worktrees(_ model: AppModel) -> [SettingsFormSection] {
    let worktrees = model.worktrees
    let location = worktrees.settings.general
    let custom = "custom"
    let example = WorktreeLocationExample.examples(
      repositories: WorktreesModel.repositories(of: model.sessions))[0]
    var rows = [
      SettingsRow(
        id: "preset",
        title: text(
          LocalizedStringResource(
            "Preset", bundle: .module,
            comment: "Settings › Worktrees: the menu of the paths ready to use.")),
        control: .choice(
          selection: location.preset?.rawValue ?? custom,
          // Always the same, as on the Mac: given another list, GTK's menu goes back to its first
          // line and says it was chosen, which put that preset over the path being typed (#887).
          options: WorktreeLocation.Preset.allCases.map {
            SettingsOption(id: $0.rawValue, title: text(presetName($0)))
          } + [
            SettingsOption(
              id: custom,
              title: text(
                LocalizedStringResource(
                  "Custom", bundle: .module,
                  comment: "Settings › Worktrees: a path of the user's own.")))
          ],
          set: { id in
            guard let preset = WorktreeLocation.Preset(rawValue: id) else { return }
            worktrees.settings.general = preset.location
          }),
        buttons: [
          SettingsButton(
            id: "restore-default",
            title: text(
              LocalizedStringResource(
                "Restore Default", bundle: .module, comment: "Settings › Worktrees.")),
            isEnabled: location != .default,
            perform: { worktrees.settings.general = .default })
        ]),
      SettingsRow(
        id: "path",
        title: text(
          LocalizedStringResource(
            "Path", bundle: .module, comment: "Settings › Worktrees: the path, typed.")),
        detail: text(
          LocalizedStringResource(
            "Variables are written between braces: \(variableList).", bundle: .module,
            comment:
              "Settings › Worktrees, under the path typed; the argument lists the variables, such as {branch}."
          )),
        control: .field(
          text: location.template, get: { worktrees.settings.general.template },
          set: { typed in worktrees.settings.general = WorktreeLocation(template: typed) })),
      SettingsRow(
        id: "preview",
        title: text(
          LocalizedStringResource(
            "Preview", bundle: .module, comment: "Settings › Worktrees: the path resolved.")),
        control: .value(.verbatim(location.resolved(example.values())))),
    ]
    rows.append(
      SettingsRow(
        id: "status",
        title: text(
          location.warning.map(warningMessage)
            ?? LocalizedStringResource("Each task will have its own folder.", bundle: .module)),
        tone: location.warning == nil ? .success : .warning, control: .text))
    let exceptions = worktrees.settings.exceptions.keys.sorted().map { repository in
      let own = worktrees.settings.exceptions[repository] ?? .default
      return SettingsRow(
        id: "exception-\(repository)",
        title: .verbatim((repository as NSString).lastPathComponent),
        detail: .verbatim(repository),
        control: .field(
          text: own.template,
          get: { (worktrees.settings.exceptions[repository] ?? .default).template },
          set: { typed in
            worktrees.settings.exceptions[repository] = WorktreeLocation(template: typed)
          }),
        buttons: [
          SettingsButton(
            id: "remove", title: text(LocalizedStringResource("Remove", bundle: .module)),
            perform: { worktrees.settings.exceptions[repository] = nil })
        ])
    }
    var sections = [
      SettingsFormSection(
        id: "location",
        title: text(
          LocalizedStringResource(
            "Worktree Location", bundle: .module, comment: "A section of Settings › Worktrees.")),
        rows: rows,
        footer: text(
          LocalizedStringResource(
            "Polyvibe gives this path to every agent, which creates the worktree of a task there itself. It applies to new worktrees only: those of open sessions stay where they are.",
            bundle: .module)))
    ]
    let addRepository = SettingsRow(
      id: "add-repository", title: text(LocalizedStringResource("Repository", bundle: .module)),
      control: .entry(
        placeholder: .verbatim("~/Projects/example"),
        submit: text(LocalizedStringResource("Add", bundle: .module)),
        perform: { typed in
          var path = typed.trimmingCharacters(in: .whitespacesAndNewlines)
          // On Windows NSString standardizes separators before expanding ~. Expand first so
          // the home directory is standardized too, and the stored key survives another lookup.
          if LocalPath.isHomeRelative(path) { path = NSHomeDirectory() + path.dropFirst() }
          guard LocalPath.isAbsolute(path) else { return false }
          let repository = (path as NSString).standardizingPath
          guard worktrees.settings.exceptions[repository] == nil else { return false }
          worktrees.settings.exceptions[repository] = worktrees.settings.general
          return true
        }))
    do {
      sections.append(
        SettingsFormSection(
          id: "exceptions",
          title: text(
            LocalizedStringResource(
              "Projects with Their Own Location", bundle: .module,
              comment: "A section of Settings › Worktrees.")),
          rows: exceptions + [addRepository],
          footer: text(
            LocalizedStringResource("Replaces the path above for one repository.", bundle: .module)
          )))
    }
    return sections
  }

  /// `{repo}, {project}, …`: the variables a path may hold, as they are typed.
  private static var variableList: String {
    WorktreeLocation.Variable.allCases.map { "{\($0.rawValue)}" }.joined(separator: ", ")
  }

  package static func presetName(_ preset: WorktreeLocation.Preset) -> LocalizedStringResource {
    switch preset {
    case .insideRepository:
      LocalizedStringResource(
        "In the repository, .claude/worktrees", bundle: .module,
        comment: "Settings › Worktrees: a path ready to use.")
    case .besideRepository:
      LocalizedStringResource(
        "Beside the repository", bundle: .module,
        comment: "Settings › Worktrees: a path ready to use.")
    case .commonFolder:
      LocalizedStringResource(
        "Common folder ~/Worktrees", bundle: .module,
        comment: "Settings › Worktrees: a path ready to use.")
    }
  }

  package static func warningMessage(_ warning: WorktreeLocation.Warning) -> LocalizedStringResource
  {
    switch warning {
    case .empty:
      LocalizedStringResource(
        "The path is empty: the agents will choose where to create their worktrees.",
        bundle: .module)
    case .notDistinctive:
      LocalizedStringResource(
        "Add Branch, Ticket or Session: otherwise two tasks would share the same folder.",
        bundle: .module)
    case .notAbsolute:
      LocalizedStringResource(
        "The path must start with ~, / or the Repository variable.", bundle: .module)
    }
  }

  // MARK: - Privacy

  private static func privacy(_ model: AppModel, scope: SettingsWindowScope)
    -> [SettingsFormSection]
  {
    let log = model.detailedLog.map { [detailedLog($0)] } ?? []
    // Full Disk Access and the processes' access are macOS's (TCC): the Mac's own view says them.
    guard let usage = model.usage else { return log }
    let clear = text(LocalizedStringResource("Clear Usage Data", bundle: .module))
    return [
      SettingsFormSection(
        id: "data",
        title: text(
          LocalizedStringResource(
            "Data on This Computer", bundle: .module,
            comment: "A section of Settings › Privacy: the usage the application records.")),
        rows: [
          SettingsRow(
            id: "track-usage",
            title: text(LocalizedStringResource("Track agent usage", bundle: .module)),
            detail: text(
              LocalizedStringResource(
                """
                Running time, runs and the tokens your agents' transcripts report, kept on this \
                computer only, with their cost at public prices, read once a day from LiteLLM's \
                public list. Nothing about you is sent, and what the agents were asked or \
                answered is never read.
                """,
                bundle: .module, comment: "Under the setting that tracks the agents' usage.")),
            control: .toggle(
              isOn: usage.isTrackingEnabled,
              set: { enabled in Task { await usage.setTracking(enabled) } }),
            buttons: [
              SettingsButton(
                id: "clear-usage",
                title: text(LocalizedStringResource("Clear Usage Data…", bundle: .module)),
                confirmation: SettingsConfirmation(
                  title: text(LocalizedStringResource("Clear usage data?", bundle: .module)),
                  message: text(
                    LocalizedStringResource(
                      """
                      Running times, runs and token totals recorded on this computer will be \
                      deleted. Your agents' own transcripts are not touched.
                      """,
                      bundle: .module, comment: "The question asked before clearing the usage.")),
                  confirm: clear),
                perform: { Task { await usage.clear() } })
            ])
        ])
    ] + log
  }

  /// What a problem hard to reproduce leaves behind (#905), exported from the Help menu.
  private static func detailedLog(_ log: DetailedLogSetting) -> SettingsFormSection {
    let detail =
      log.crashFiles?.isRefused() ?? true
      ? LocalizedStringResource(
        """
        Records each command used and each change of state of the sessions and agents, on \
        this computer only. Never what you or the agents write, nor any name. Export it \
        from the Help menu.
        """,
        bundle: .module, comment: "Under the setting that turns the detailed log on.")
      : LocalizedStringResource(
        """
        Records each command used and each change of state of the sessions and agents, on \
        this computer only. The log never holds what you or the agents write, nor any name; \
        export it from the Help menu. If Polyvibe stops unexpectedly, a crash file may be kept \
        as well, three at most: it may contain fragments of your sessions. It is never sent, and \
        the export leaves it out. Turning this off deletes these files.
        """,
        bundle: .module,
        comment: "Under the setting that turns the detailed log on, on Windows.")
    let buttons = log.crashFiles.map { files in
      [
        SettingsButton(
          id: "show-crash-files",
          title: text(
            LocalizedStringResource(
              "Show Crash Files", bundle: .module,
              comment: "A button: opens the folder of the files kept when the application crashed."
            )),
          isEnabled: files.count() > 0, perform: files.show)
      ]
    }
    return SettingsFormSection(
      id: "log",
      title: text(
        LocalizedStringResource(
          "Troubleshooting", bundle: .module,
          comment: "A section of Settings › Privacy: the detailed log.")),
      rows: [
        SettingsRow(
          id: "detailed-log",
          title: text(
            LocalizedStringResource(
              "Detailed log", bundle: .module, comment: "A setting, off by default.")),
          detail: text(detail),
          control: .toggle(isOn: log.isOn, set: { log.isOn = $0 }), buttons: buttons ?? [])
      ])
  }

  // MARK: - Web view

  /// What agents may do in the web view (#507), where links open, and the browsing data.
  private static func webView(_ model: AppModel) -> [SettingsFormSection] {
    guard let browser = model.webBrowsing else { return [] }
    return [
      SettingsFormSection(
        id: "web-view", title: nil,
        rows: [
          SettingsRow(
            id: "gives-agents",
            title: text(LocalizedStringResource("Give agents the web view", bundle: .module)),
            detail: text(
              LocalizedStringResource("From the next start of an agent.", bundle: .module)),
            control: .toggle(
              isOn: browser.preferences.givesAgentsWebView,
              set: { browser.preferences.givesAgentsWebView = $0 })),
          SettingsRow(
            id: "shows-agent-page",
            title: text(
              LocalizedStringResource(
                "Show the web view when an agent opens a page", bundle: .module)),
            control: .toggle(
              isOn: browser.preferences.showsWebViewWhenAgentOpensPage,
              set: { browser.preferences.showsWebViewWhenAgentOpensPage = $0 })),
          SettingsRow(
            id: "links", title: text(LocalizedStringResource("Open links", bundle: .module)),
            control: .choice(
              selection: browser.preferences.links.rawValue,
              options: [
                SettingsOption(
                  id: LinkDestination.webView.rawValue,
                  title: text(LocalizedStringResource("In the web view", bundle: .module))),
                SettingsOption(
                  id: LinkDestination.defaultBrowser.rawValue,
                  title: text(LocalizedStringResource("In the default browser", bundle: .module))),
              ],
              set: { id in
                if let links = LinkDestination(rawValue: id) { browser.preferences.links = links }
              })),
          SettingsRow(
            id: "browsing-data",
            title: text(LocalizedStringResource("Browsing data", bundle: .module)),
            detail: text(
              LocalizedStringResource("Kept apart for each project.", bundle: .module)),
            control: .text,
            buttons: [
              SettingsButton(
                id: "clear-browsing-data",
                title: text(
                  LocalizedStringResource(
                    "Clear…", bundle: .module, comment: "Clears the web view's browsing data.")),
                confirmation: SettingsConfirmation(
                  title: text(
                    LocalizedStringResource(
                      "Clear the web view’s browsing data?", bundle: .module)),
                  message: text(
                    LocalizedStringResource(
                      "You will be signed out of every site in every session’s web view.",
                      bundle: .module)),
                  confirm: text(LocalizedStringResource("Clear", bundle: .module))),
                perform: { Task { await browser.clearBrowsingData() } })
            ]),
        ]),
      allowedSites(browser),
    ]
  }

  /// The sites an agent may act on without asking, to take back.
  private static func allowedSites(_ browser: any WebBrowsing) -> SettingsFormSection {
    var rows = browser.grants.sorted().map { site in
      SettingsRow(
        id: "site-\(site)", title: .verbatim(site), control: .text,
        buttons: [
          SettingsButton(
            id: "remove-\(site)",
            title: text(LocalizedStringResource("Remove", bundle: .module)),
            perform: { browser.revokeGrant(site) })
        ])
    }
    if rows.isEmpty {
      rows = [
        SettingsRow(
          id: "no-site",
          title: text(
            LocalizedStringResource(
              "None", bundle: .module, comment: "No site is always allowed.")),
          isEnabled: false, control: .text)
      ]
    }
    return SettingsFormSection(
      id: "web-view-sites",
      title: text(LocalizedStringResource("Always allowed sites", bundle: .module)), rows: rows,
      footer: text(
        LocalizedStringResource(
          "Elsewhere than this computer, an agent asks before clicking, typing or running JavaScript.",
          bundle: .module)))
  }
}
