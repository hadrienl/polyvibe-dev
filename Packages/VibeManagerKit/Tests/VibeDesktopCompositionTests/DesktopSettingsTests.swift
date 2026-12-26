import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeLocalizationTesting
import VibePresentation

@testable import VibeDesktopComposition

/// The settings window of Windows and Linux (#499), on the application composed for real: each
/// setting changed reads back at once, and again after a relaunch; nothing it says names macOS,
/// the Finder, iCloud, or the other system.
@MainActor
@Suite("The settings outside the Mac")
struct DesktopSettingsTests {
  private static func configuration(data: URL, suite: String) -> DesktopEnvironment.Configuration {
    DesktopEnvironment.Configuration(
      environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
      hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite)
  }

  private static func temporaryData() throws -> URL {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeDesktopSettings-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    return data
  }

  /// What a row shows of its value, for comparing two readings.
  private static func optionIDs(
    _ id: String, of page: SettingsPage, in model: AppModel
  ) -> [String] {
    guard case .choice(_, let options, _)? = row(id, of: page, in: model)?.control else {
      return []
    }
    return options.map(\.id)
  }

  private static func value(of control: SettingsRow.Control) -> String? {
    switch control {
    case .toggle(let isOn, _): "\(isOn)"
    case .choice(let selection, _, _): selection
    case .stepper(let value, _, _): "\(value)"
    case .field(let text, _, _), .editor(let text, _, _): text
    case .value(let text): text.string
    case .swatch(let hex): hex
    case .entry, .text: nil
    }
  }

  private static func values(_ model: AppModel) -> [String: String] {
    var values: [String: String] = [:]
    for page in model.settingsGroups(hasPermissions: true, scope: .desktop).flatMap(\.pages) {
      for section in SettingsForm.sections(of: page, model: model) {
        for row in section.rows {
          if let value = value(of: row.control) {
            values["\(page)/\(section.id)/\(row.id)"] = value
          }
        }
      }
    }
    return values
  }

  /// The row `id` of `page`, read now.
  private static func row(_ id: String, of page: SettingsPage, in model: AppModel) -> SettingsRow? {
    SettingsForm.sections(of: page, model: model).flatMap(\.rows).first { $0.id == id }
  }

  /// Waits for what a setting started in a task — the usage's tracking, the side terminals'
  /// history — to read back.
  private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test("The window offers the pages whose model is composed, and not those it cannot show")
  func pages() throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite))
    let pages = environment.appModel.settingsGroups(hasPermissions: true, scope: .desktop)
      .flatMap(\.pages)
    #expect(
      pages == [
        .general, .conversation, .sessionAppearance, .requests, .templates, .coordination,
        .worktrees, .dictation, .archiveRules, .privacy,
      ])
    for page in pages {
      // The automatic archive's page has a form of its own.
      let sections =
        page == .archiveRules
        ? environment.archiveRules.sections
        : SettingsForm.sections(of: page, model: environment.appModel)
      #expect(
        !sections.isEmpty,
        "\(page) has nothing to show")
    }
  }

  @Test("A menu shows a free name whole, and cuts one no name should reach (#828)")
  func menuTitles() {
    let name = "Solarized " + String(repeating: "x", count: 100) + " Light"
    let long = SettingsOption(id: "a", title: .verbatim(name)).menuTitle
    #expect(long.count == SettingsOption.menuTitleLimit)
    #expect(long.hasPrefix("Solarized") && long.hasSuffix("Light"))
    for name in ["Nord", "us.anthropic.claude-opus-4-5-20251101-v1:0"] {
      #expect(SettingsOption(id: "b", title: .verbatim(name)).menuTitle == name)
    }
  }

  @Test("A symbol of the badges is called by its name, not by its SF Symbol's (#500)")
  func symbolNames() throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite))
    let tools = Self.row(
      "symbol-wrench.and.screwdriver", of: .sessionAppearance, in: environment.appModel)
    let title = tools?.title.string
    #expect(title == "Tools")
  }

  @Test("A settings button that cannot be undone asks, and cancels when left unanswered")
  func confirmation() throws {
    var performed = false
    let plain = SettingsButton(id: "plain", title: .verbatim("Plain"), perform: {})
    #expect(WindowQuestion.confirming(plain) == nil)
    let button = SettingsButton(
      id: "clear", title: .verbatim("Clear…"),
      confirmation: SettingsConfirmation(
        title: .verbatim("Clear?"), message: .verbatim("It is lost."), confirm: .verbatim("Clear")),
      perform: { performed = true })
    let question = try #require(WindowQuestion.confirming(button))
    #expect(question.title == "Clear?")
    #expect(question.message == "It is lost.")
    #expect(question.answers == ["Clear", SettingsForm.cancelTitle.string])
    #expect(question.cancelAnswer == 1)
    #expect(question.defaultAnswer == 1)
    #expect(!performed)
  }

  @Test(
    "Each setting changed reads back at once, and again after a relaunch",
    .timeLimit(.minutes(2)))
  func settingsSurviveRelaunch() async throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    let first = DesktopEnvironment(configuration: Self.configuration(data: data, suite: suite))
    let model = first.appModel
    await model.load()
    let before = Self.values(model)
    var changed: [String] = []
    for page in model.settingsGroups(hasPermissions: true, scope: .desktop).flatMap(\.pages) {
      // Read the page again after each change: a setting may show or hide another one, as
      // following light and dark mode shows a theme for each mode.
      let ids = SettingsForm.sections(of: page, model: model).flatMap(\.rows).map(\.id)
      for id in ids {
        guard let row = Self.row(id, of: page, in: model), row.isEnabled else { continue }
        let key = "\(page)/\(id)"
        switch row.control {
        case .toggle(let isOn, let set):
          set(!isOn)
          #expect(
            await Self.eventually {
              if case .toggle(let now, _)? = Self.row(id, of: page, in: model)?.control {
                return now == !isOn
              }
              return false
            }, "\(key) did not change")
          changed.append(key)
        case .choice(let selection, let options, let set):
          guard let other = options.first(where: { $0.id != selection }) else { continue }
          set(other.id)
          if case .choice(let now, _, _)? = Self.row(id, of: page, in: model)?.control {
            #expect(now == other.id, "\(key) did not change")
          }
          changed.append(key)
        case .stepper(let value, let range, let set):
          let next = value < range.upperBound ? value + 1 : value - 1
          set(next)
          if case .stepper(let now, _, _)? = Self.row(id, of: page, in: model)?.control {
            #expect(now == next, "\(key) did not change")
          }
          changed.append(key)
        case .field(_, let get, let set):
          let presets = Self.optionIDs("preset", of: page, in: model)
          set("~/Elsewhere/{project}/{branch}")
          // A menu given another list says its first line was chosen, over what is typed.
          #expect(Self.optionIDs("preset", of: page, in: model) == presets)
          // At once, by the row drawn before: the field is not written over (#887).
          #expect(get() == "~/Elsewhere/{project}/{branch}", "\(key) reads a text of before")
          if case .field(let now, _, _)? = Self.row(id, of: page, in: model)?.control {
            #expect(now == "~/Elsewhere/{project}/{branch}", "\(key) did not change")
          }
          changed.append(key)
        case .entry(_, _, let perform):
          // A colour dark enough for the white symbol, which the palette does not have.
          let entry =
            page == .worktrees ? data.appendingPathComponent("repository").path : "#123A5C"
          #expect(perform(entry), "\(key) refused a valid entry")
          changed.append(key)
        default:
          continue
        }
      }
    }
    // Every kind of control was tried, on every page that has one.
    #expect(changed.count >= 20, "only \(changed.count) settings were changed")
    #expect(model.appearancePalette.palette.containsColor("#123A5C"))
    let after = Self.values(model)
    #expect(after != before)
    await first.shutdown(keepingAgentsRunning: false)

    let second = DesktopEnvironment(configuration: Self.configuration(data: data, suite: suite))
    await second.appModel.load()
    let relaunched = Self.values(second.appModel)
    for (key, value) in after {
      #expect(
        relaunched[key] == value, "\(key): \(value) before, \(relaunched[key] ?? "nil") after")
    }
    await second.shutdown(keepingAgentsRunning: false)
  }

  /// Advertises controls without probing or launching a real CLI.
  private struct SettingsAgent: AgentProvider, AgentHookTrusting {
    var descriptor: AgentDescriptor {
      AgentDescriptor(
        id: AgentProviderID("codex"), displayName: "Codex",
        capabilities: AgentCapabilities(supportsResume: true))
    }
    func availability(forceRefresh: Bool) async -> AgentAvailability {
      AgentAvailability(
        state: .notFound, installation: nil,
        diagnostic: AgentDiagnostic(
          providerID: descriptor.id, providerName: descriptor.displayName,
          state: .notFound, summary: "Codex was not found on this Mac.", probedAt: Date(),
          remediations: []))
    }
    func models() async -> [AgentModel] { [] }
    func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
      throw AgentLaunchError.unavailable(.notFound)
    }
    func hookTrust(for plan: AgentLaunchPlan) async -> AgentHookTrust { .trusted }
    func trustHooks(of plan: AgentLaunchPlan) async throws {}
  }

  @Test("An agent's approval, activity and update settings survive relaunch")
  func agentSettings() async throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let configuration = DesktopEnvironment.Configuration(
      environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
      hostLaunch: .none, providers: { _ in [SettingsAgent()] }, defaultsSuite: suite)
    let first = DesktopEnvironment(configuration: configuration)
    await first.appModel.load()
    await first.appModel.loadHookTrustingAgents()
    let page = SettingsPage.agent(AgentProviderID("codex"))
    #expect(
      first.appModel.settingsGroups(hasPermissions: false, scope: .desktop).flatMap(\.pages)
        .contains(page))
    let status = try #require(Self.row("status", of: page, in: first.appModel)?.detail)
    for language in Self.languages {
      let text = Self.resolved(status, in: language)
      #expect(!text.contains("Mac"))
      #expect(!text.isEmpty)
    }
    for id in ["track-activity", "restart-after-update"] {
      if case .toggle(let value, let set)? = Self.row(id, of: page, in: first.appModel)?.control {
        set(!value)
      } else {
        Issue.record("Missing agent toggle: \(id)")
      }
    }
    if case .choice(_, _, let set)? = Self.row("approval-mode", of: page, in: first.appModel)?
      .control
    {
      set(AgentApprovalMode.autoReview.rawValue)
    } else {
      Issue.record("Missing approval setting")
    }
    let before = Self.values(first.appModel)
    await first.shutdown(keepingAgentsRunning: false)
    let second = DesktopEnvironment(configuration: configuration)
    await second.appModel.load()
    await second.appModel.loadHookTrustingAgents()
    let after = Self.values(second.appModel)
    for (key, value) in before where key.hasPrefix("\(page)/") {
      #expect(after[key] == value, "Agent preference \(key) was not restored")
    }
    await second.shutdown(keepingAgentsRunning: false)
  }

  @Test("The program chosen for an agent is kept at the next launch, until the search is asked for")
  func chosenExecutable() async throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let configuration = DesktopEnvironment.Configuration(
      environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
      hostLaunch: .none, providers: { _ in [SettingsAgent()] }, defaultsSuite: suite)
    let codex = AgentProviderID("codex")
    let file = data.appendingPathComponent("codex.exe")
    #if os(Windows)
      let written = file.path.replacingOccurrences(of: "/", with: "\\")
      let expected = written.hasPrefix("\\") ? String(written.dropFirst()) : written
    #else
      let expected = file.path
    #endif

    let first = DesktopEnvironment(configuration: configuration)
    await first.appModel.load()
    await first.appModel.chooseAgentExecutable(for: codex) { _ in nil }
    #expect(first.appModel.agentExecutables?.path(for: codex) == nil)
    await first.appModel.chooseAgentExecutable(for: codex) { _ in file }
    #expect(first.appModel.agentExecutables?.path(for: codex) == expected)
    await first.shutdown(keepingAgentsRunning: false)

    let second = DesktopEnvironment(configuration: configuration)
    #expect(second.appModel.agentExecutables?.path(for: codex) == expected)
    await second.appModel.setAgentExecutable(nil, for: codex)
    #expect(second.appModel.agentExecutables?.path(for: codex) == nil)
    await second.shutdown(keepingAgentsRunning: false)
  }

  @Test("Repository overrides use the same normalized keys as their lookup")
  func normalizedRepository() throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite))
    let model = environment.appModel
    if case .entry(_, _, let add)? = Self.row("add-repository", of: .worktrees, in: model)?.control
    {
      #expect(!add("C:relative"))
      #expect(add("~/Developer/example"))
      let repository = (NSHomeDirectory() as NSString).appendingPathComponent("Developer/example")
      let key = (repository as NSString).standardizingPath
      #expect(model.worktrees.settings.exceptions[key] != nil)
      let own = WorktreeLocation(template: "~/Tasks/{ticket}")
      model.worktrees.settings.exceptions[key] = own
      #expect(model.worktrees.settings.location(for: repository) == own)
      #expect(model.worktrees.settings.location(for: key) == own)
      #expect(!add("~/Developer/example"))
      #expect(!add(repository))
      #expect(!add(key))
      #expect(!add((repository as NSString).appendingPathComponent(".")))
      #if os(Windows)
        #expect(!add(#"~\Developer\example"#))
      #endif
    } else {
      Issue.record("No repository entry")
    }
  }

  @Test("The quit setting offers the Mac's three answers, and asks first")
  func quitChoices() throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite))
    if case .choice(let selection, let options, _)? = Self.row(
      "quit-behavior", of: .general, in: environment.appModel)?.control
    {
      #expect(selection == QuitBehavior.ask.rawValue)
      #expect(
        Set(options.map(\.id))
          == Set([QuitBehavior.ask, .keepRunning, .stopAll].map(\.rawValue)))
    } else {
      Issue.record("No quit setting")
    }
  }

  @Test("A template edited through the form is saved and read by the next launch")
  func templateSurvivesRelaunch() async throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let first = DesktopEnvironment(configuration: Self.configuration(data: data, suite: suite))
    let model = first.appModel
    await model.load()
    let create = try #require(Self.row("new-template", of: .templates, in: model)?.buttons.first)
    create.perform()
    if case .field(_, _, let set)? = Self.row("name", of: .templates, in: model)?.control {
      set("Review a change")
    } else {
      Issue.record("No name field")
    }
    if case .editor(_, let get, let set)? = Self.row("body", of: .templates, in: model)?.control {
      set("Review {{ticket}}")
      #expect(get() == "Review {{ticket}}")
    } else {
      Issue.record("No prompt editor")
    }
    let sample = SettingsForm.sections(of: .templates, model: model)
      .first { $0.id == "field-ticket" }?.rows.first { $0.id == "sample" }
    if case .field(_, _, let set)? = sample?.control { set("#499") }
    #expect(model.templates.preview?.prompt == "Review #499")
    let save = try #require(Self.row("save", of: .templates, in: model)?.buttons.first)
    #expect(save.isEnabled)
    save.perform()
    #expect(await Self.eventually { model.templates.all.contains { $0.name == "Review a change" } })
    await first.shutdown(keepingAgentsRunning: false)
    let second = DesktopEnvironment(configuration: Self.configuration(data: data, suite: suite))
    await second.appModel.load()
    let template = second.appModel.templates.all.first { $0.name == "Review a change" }
    #expect(template?.body == "Review {{ticket}}")
    await second.shutdown(keepingAgentsRunning: false)
  }

  @Test("An unchanged form resolves the latest unsaved navigation")
  func latestTemplateNavigation() async throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite))
    let model = environment.appModel
    await model.load()
    model.templates.newTemplate()
    model.templates.editing?.name = "First"
    model.templates.editing?.body = "First prompt"
    #expect(await model.templates.save())
    let first = try #require(model.templates.selectedID)
    model.templates.newTemplate()
    model.templates.editing?.name = "Second"
    model.templates.editing?.body = "Second prompt"
    #expect(await model.templates.save())
    model.templates.editing?.body = "Unsaved second prompt"
    model.templates.requestSelect(first)
    let oldForm = SettingsForm.sections(of: .templates, model: model)
    let discard = try #require(
      oldForm.first { $0.id == "unsaved" }?.rows.first?.buttons.first { $0.id == "discard" })
    model.templates.newTemplate()
    // Same visible form; ModelMirror can retain the old action closures.
    #expect(SettingsForm.sections(of: .templates, model: model) == oldForm)
    discard.perform()
    #expect(await Self.eventually { model.templates.pendingNavigation == nil })
    #expect(model.templates.isNew)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  /// The words that must not be on screen here: macOS's and its applications', and the other
  /// system's (#499).
  private static var forbidden: [String] {
    var words = ["macOS", "Mac", "Finder", "iCloud", "Dock", "System Settings"]
    #if os(Linux)
      words.append("Windows")
    #elseif os(Windows)
      words.append("Linux")
    #endif
    return words
  }

  private static let languages = [
    "en", "ar", "de", "es", "fr", "hi", "it", "ja", "ko", "nl", "pl", "pt-BR", "ru", "tr", "uk",
    "zh-Hans", "zh-Hant",
  ]

  private static func resolved(_ text: SettingsText, in language: String) -> String {
    switch text {
    case .localized(let resource): Localization.string(resource, in: language)
    case .verbatim(let string): string
    }
  }

  @Test("Nothing the window says names macOS, the Finder or iCloud, nor the other system")
  func noOtherSystem() async throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    // Turned off in the system: the page of the notifications says so.
    let notifications = StandInNotificationCenter()
    notifications.allowed = false
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite), notifications: notifications)
    let model = environment.appModel
    await model.refreshNotificationPermission()
    // Both states of what shows or hides a row: the theme of each mode, the quota's warning.
    model.conversations.appearance.followsSystemAppearance = false
    var texts: [SettingsText] = []
    for group in model.settingsGroups(hasPermissions: true, scope: .desktop) {
      if let title = group.title { texts.append(.localized(title)) }
      for page in group.pages {
        texts.append(.localized(page.title))
        texts += SettingsForm.sections(of: page, model: model).flatMap(\.texts)
      }
    }
    model.conversations.appearance.followsSystemAppearance = true
    texts += SettingsForm.sections(of: .conversation, model: model).flatMap(\.texts)
    texts.append(.localized(SettingsPage.alertSounds.title))
    // Less the title of a row that has only buttons.
    texts += environment.alertSounds.sections.flatMap(\.texts).filter { $0 != .verbatim("") }
    #expect(texts.count > 80)
    for language in Self.languages {
      for text in texts {
        let string = Self.resolved(text, in: language)
        #expect(!string.isEmpty)
        for word in Self.forbidden {
          let words = string.split { !$0.isLetter }.map(String.init)
          let found = word.contains(" ") ? string.contains(word) : words.contains(word)
          #expect(!found, "\(language): “\(string)” says \(word)")
        }
      }
    }
  }

  @Test("A French window reads in French")
  func french() throws {
    let data = try Self.temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let suite = "polyvibe-settings-tests-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let environment = DesktopEnvironment(
      configuration: Self.configuration(data: data, suite: suite))
    let privacy = SettingsForm.sections(of: .privacy, model: environment.appModel)
    #expect(privacy.first?.title.map { Self.resolved($0, in: "fr") } == "Données de cet ordinateur")
    let general = SettingsForm.sections(of: .general, model: environment.appModel)
    #expect(general.first?.title.map { Self.resolved($0, in: "fr") } == "Sessions")
    #expect(Localization.string(SettingsPage.general.title, in: "fr") == "Général")
  }
}
