import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeLocalizationTesting

@testable import VibeDesktopComposition
@testable import VibePresentation

/// Takes what a system would show, and answers as its user.
@MainActor
final class StandInNotificationCenter: DesktopNotificationCenter {
  var answered: (@MainActor (String, DesktopNotification.Action) -> Void)?
  var playsSystemSound = false
  var allowed: Bool? = true
  var quietness = DesktopQuiet.audible
  var locked = false
  /// How long the system takes to answer, for each question.
  var delays: [Duration] = []
  private(set) var shown: [DesktopNotification] = []
  private(set) var withdrawn: [String] = []
  private(set) var badge: Int?
  private(set) var isClosed = false

  /// Whether the system takes what it is given.
  var takes = true

  func show(_ notification: DesktopNotification) -> Bool {
    shown.append(notification)
    return takes
  }
  func withdraw(_ tokens: [String]) { withdrawn += tokens }
  func setBadge(_ count: Int?) { badge = count }
  func isAllowed() async -> Bool? { allowed }
  func quiet() async -> DesktopQuiet {
    if !delays.isEmpty { try? await Task.sleep(for: delays.removeFirst()) }
    return quietness
  }
  func isLocked() async -> Bool { locked }
  func close() { isClosed = true }
}

/// The sounds asked, by the names of their files; "system" for the system's own.
@MainActor
final class StandInSoundPlayer: AlertSoundPlaying {
  private(set) var played: [String] = []
  func play(_ url: URL) { played.append(url.lastPathComponent) }
  func playSystemAlert() { played.append("system") }
}

/// The notifications and the alert sounds of Windows and Linux (#508), on the application composed
/// for real over a system that only writes down what it is asked.
@MainActor
@Suite("Notifications and alert sounds outside the Mac", .timeLimit(.minutes(2)))
struct DesktopNotificationsTests {
  @MainActor
  private final class Window {
    let environment: DesktopEnvironment
    let center = StandInNotificationCenter()
    let player = StandInSoundPlayer()
    private let data: URL
    private let suite = "polyvibe-notifications-tests-\(UUID().uuidString)"

    init() throws {
      data = FileManager.default.temporaryDirectory
        .appendingPathComponent("VibeNotifications-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
      let counter = Counter()
      environment = DesktopEnvironment(
        configuration: DesktopEnvironment.Configuration(
          environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
          hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite,
          alertSoundPlayer: player),
        hooks: DesktopHooks(activate: { counter.count += 1 }), notifications: center)
      self.counter = counter
    }

    private final class Counter { var count = 0 }
    private let counter: Counter
    var timesInFront: Int { counter.count }
    var notifier: any RequestNotifying { environment.appModel.requestNotifier! }

    func close() async {
      await environment.shutdown(keepingAgentsRunning: false)
      UserDefaults.standard.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: data)
    }
  }

  private func wait(
    from location: SourceLocation = #_sourceLocation, until condition: @MainActor () -> Bool
  ) async {
    for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(condition(), sourceLocation: location)
  }

  /// The export done again, for its error: the model only keeps that it failed.
  private static func exportError(
    of sounds: AlertSoundLibraryModel, to url: URL
  ) async -> String {
    guard let id = sounds.entries.first?.id, let data = await sounds.exportData(id) else {
      return "the sound cannot be read"
    }
    do {
      try data.write(to: url, options: .atomic)
      return "written, \(data.count) bytes"
    } catch {
      return "\(error)"
    }
  }

  private static func request(
    _ id: AgentRequestID, isSilent: Bool = false
  ) -> RequestNotification {
    RequestNotification(
      id: id, title: "Release", body: "Wants to run a command", offersAllow: true,
      offersDeny: true, isSilent: isSilent)
  }

  @Test("A request is shown with its answers and the way to its session, and heard once")
  func request() async throws {
    let window = try Window()
    let id = AgentRequestID(sessionID: SessionID(), key: "1")
    window.notifier.post(Self.request(id))
    await wait { window.player.played == ["system"] }
    let shown = try #require(window.center.shown.first)
    #expect(window.center.shown.count == 1)
    #expect(shown.title == "Release")
    #expect(shown.buttons.map(\.action) == [.allow, .refuse, .openSession])
    #expect(!shown.playsSystemSound)

    // The session renamed: nothing is heard, and only one still shown changes.
    window.notifier.post(Self.request(id, isSilent: true))
    await wait { window.center.shown.count == 2 }
    #expect(window.center.shown[1].token == shown.token)
    #expect(window.center.shown[1].onlyReplaces)
    #expect(window.player.played == ["system"])

    window.center.answered?(shown.token, .openSession)
    #expect(window.timesInFront == 1)
    window.notifier.remove([id])
    #expect(window.center.withdrawn == [shown.token])
    window.notifier.setBadge(3)
    #expect(window.center.badge == 3)
    await window.close()
    #expect(window.center.isClosed)
    #expect(window.center.badge == nil)
  }

  @Test("An answer given from the notification does not bring the window forward")
  func answers() async throws {
    let window = try Window()
    let id = AgentRequestID(sessionID: SessionID(), key: "1")
    window.notifier.post(Self.request(id))
    await wait { !window.center.shown.isEmpty }
    let token = try #require(window.center.shown.first).token
    window.center.answered?(token, .allow)
    #expect(window.center.withdrawn == [token])
    await wait { window.environment.appModel.requestOutcome != nil }
    #expect(window.timesInFront == 0)
    // Answered twice: the second has nothing left to answer.
    window.center.answered?(token, .refuse)
    #expect(window.timesInFront == 0)
    await window.close()
  }

  @Test("Nobody allows from the lock screen: the request waits, its session in front")
  func lockScreen() async throws {
    let window = try Window()
    window.center.locked = true
    let ids = ["1", "2"].map { AgentRequestID(sessionID: SessionID(), key: $0) }
    for id in ids { window.notifier.post(Self.request(id)) }
    await wait { window.center.shown.count == 2 }
    let tokens = window.center.shown.map(\.token)
    window.center.answered?(tokens[0], .allow)
    await wait { window.timesInFront == 1 }
    #expect(window.environment.appModel.requestOutcome == nil)

    // Refusing gives the agent nothing: the Mac takes it from there too.
    window.center.answered?(tokens[1], .refuse)
    await wait { window.environment.appModel.requestOutcome?.answer == .deny }
    #expect(window.timesInFront == 1)
    await window.close()
  }

  @Test("Do Not Disturb silences the application; the system keeps its own sound")
  func quiet() async throws {
    let window = try Window()
    window.center.quietness = .quiet
    window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "1")))
    await wait { window.center.shown.count == 1 }
    window.notifier.postAlertSound(title: "", body: "")

    // Windows plays its own, and is the only one to play where it does not say.
    window.center.playsSystemSound = true
    window.center.quietness = .unknown
    let sounds = try #require(window.environment.appModel.alertSounds)
    sounds.use(.bundled(BundledAlertSound.allCases[0].rawValue))
    window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "2")))
    await wait { window.center.shown.count == 2 }
    #expect(window.center.shown[1].playsSystemSound)
    #expect(window.player.played.isEmpty)

    // Known to be audible: the user's choice, played here, and not the system's over it.
    window.center.quietness = .audible
    window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "3")))
    await wait { window.player.played.count == 1 }
    #expect(!window.center.shown[2].playsSystemSound)
    #expect(window.player.played != ["system"])
    await window.close()
  }

  @Test("A sound left to a notification the system does not take is played by the application")
  func notTaken() async throws {
    let window = try Window()
    window.center.playsSystemSound = true
    window.center.takes = false
    // Nothing is heard where the system keeps quiet, or does not say: first, as an alert played
    // silences those that follow it at once.
    for (index, quietness) in [DesktopQuiet.quiet, .unknown].enumerated() {
      window.center.quietness = quietness
      window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "q\(index)")))
      await wait { window.center.shown.count == index + 1 }
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(window.player.played.isEmpty)

    window.center.quietness = .audible
    window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "1")))
    await wait { window.player.played == ["system"] }
    #expect(window.center.shown.count == 3)
    await window.close()
  }

  @Test("Shown in the order they came, and no more once the application quits")
  func order() async throws {
    let window = try Window()
    window.center.delays = [.milliseconds(200)]
    let session = SessionID()
    for body in ["Replied", "Stopped"] {
      window.notifier.postOutcome(
        SessionOutcomeNotification(sessionID: session, title: "Release", body: body))
    }
    await wait { window.center.shown.count == 2 }
    #expect(window.center.shown.map(\.body) == ["Replied", "Stopped"])
    let notifier = window.notifier
    await window.close()
    notifier.postOutcome(
      SessionOutcomeNotification(sessionID: session, title: "Release", body: "Late"))
    try await Task.sleep(for: .milliseconds(100))
    #expect(window.center.shown.count == 2)
  }

  @Test("A command too long to be shown whole is cut, and cannot be allowed from there")
  func long() async throws {
    let window = try Window()
    window.notifier.post(
      RequestNotification(
        id: AgentRequestID(sessionID: SessionID(), key: "1"), title: "Release",
        body: String(repeating: "<é", count: 3_000), offersAllow: true, offersDeny: true))
    await wait { window.center.shown.count == 1 }
    let shown = window.center.shown[0]
    #expect(shown.buttons.map(\.action) == [.refuse, .openSession])
    #expect(shown.body.hasSuffix("…"))
    #expect(shown.toast.utf8.count < 5_000)
    #expect(!shown.markupBody.contains("<"))
    await window.close()
  }

  @Test("The sound alone keeps quiet with the system, even when Polyvibe may not notify")
  func soundAlone() async throws {
    let window = try Window()
    window.center.allowed = false
    window.center.quietness = .quiet
    window.notifier.postAlertSound(title: "", body: "")
    try await Task.sleep(for: .milliseconds(100))
    #expect(window.player.played.isEmpty)
    window.center.quietness = .audible
    window.notifier.postAlertSound(title: "", body: "")
    await wait { window.player.played == ["system"] }
    await window.close()
  }

  @Test("Turned off in the system, nothing is posted, and the settings say it")
  func refused() async throws {
    let window = try Window()
    window.center.allowed = false
    window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "1")))
    let model = window.environment.appModel
    await model.refreshNotificationPermission()
    #expect(window.center.shown.isEmpty)
    #expect(window.player.played.isEmpty)
    func rows() -> [String] {
      SettingsForm.sections(of: .requests, model: model).flatMap(\.rows).map(\.id)
    }
    #expect(rows().contains("notifications-off"))
    window.center.allowed = true
    await model.refreshNotificationPermission()
    #expect(!rows().contains("notifications-off"))
    await window.close()
  }

  @Test("An automatic archive is told without a sound, and a later outcome replaces the first")
  func others() async throws {
    let window = try Window()
    window.notifier.postArchiveRun(ruleName: "Done", count: 2, batchID: nil)
    await wait { window.center.shown.count == 1 }
    #expect(window.center.shown[0].body.contains("Done"))
    #expect(!window.center.shown[0].playsSystemSound)
    window.center.answered?(window.center.shown[0].token, .open)
    #expect(window.timesInFront == 1)
    #expect(window.player.played.isEmpty)
    let session = SessionID()
    for body in ["Replied", "Stopped"] {
      window.notifier.postOutcome(
        SessionOutcomeNotification(sessionID: session, title: "Release", body: body))
    }
    await wait { window.center.shown.count == 3 }
    #expect(window.center.shown[1].token == window.center.shown[2].token)
    await window.close()
  }

  @Test("A toast says what the agent wrote, whatever it wrote, and gives its answers back")
  func toast() throws {
    var notification = DesktopNotification(
      token: "0123456789abcdef", title: "A <b> & \"c\"", body: "one\ntwo\u{1B}\u{0}",
      buttons: [
        .init(action: .allow, title: "Allow"), .init(action: .openSession, title: "Open & see"),
      ])
    let xml = notification.toast
    #expect(xml.contains("<text>A &lt;b&gt; &amp; &quot;c&quot;</text>"))
    #expect(xml.contains("<text>one\ntwo</text>"))
    #expect(xml.contains("content=\"Open &amp; see\""))
    #expect(xml.contains("<audio silent=\"true\"/>"))
    notification.playsSystemSound = true
    #expect(!notification.toast.contains("<audio"))
    let answer = try #require(DesktopNotification.answer(from: "openSession|0123456789abcdef"))
    #expect(answer.action == .openSession)
    #expect(answer.token == "0123456789abcdef")
    #expect(DesktopNotification.answer(from: "format|c") == nil)
    #expect(DesktopNotification.answer(from: "") == nil)
  }

  @Test("Each copy has a class of its own for the answers, always the same")
  func activator() {
    let own = DesktopNotification.activator(for: "com.hadrienl.VibeManager")
    #expect(own == DesktopNotification.activator(for: "com.hadrienl.VibeManager"))
    #expect(own != DesktopNotification.activator(for: "com.hadrienl.VibeManager.x"))
    #expect(own.count == 38)
    #expect(UUID(uuidString: String(own.dropFirst().dropLast())) != nil)
  }

  @Test("The page of the sounds imports a file, puts it in use, renames and deletes it")
  func library() async throws {
    let window = try Window()
    let model = window.environment.appModel
    let form = window.environment.alertSounds
    #expect(
      model.settingsGroups(hasPermissions: false, scope: .desktop).flatMap(\.pages)
        .contains(.requests))
    model.settingsPage = .alertSounds
    let groups = model.settingsGroups(hasPermissions: false, scope: .desktop)
    #expect(model.shownSettingsPage(in: groups, scope: .desktop) == .alertSounds)
    await form.opened()
    #expect(form.sections.map(\.id) == ["create", "shipped"])

    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("Ding-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    try AlertSoundWave.encode(
      (0..<4_410).map { Float(sin(Double($0) / 10)) * 0.5 }, sampleRate: 44_100
    ).write(to: file)
    form.chooseFile = { _ in file }
    func press(_ button: String, in row: String) {
      let found = form.sections.flatMap(\.rows).first { $0.id.hasPrefix(row) }?.buttons
        .first { $0.id == button }
      #expect(found?.isEnabled == true, "\(button) in \(row)")
      found?.perform()
    }
    press("import", in: "make")
    await wait { form.sounds.entries.count == 1 }
    // Heard as soon as it is imported.
    await wait { window.player.played.count == 1 }
    let row = "sound-\(AlertSoundChoice.custom(form.sounds.entries[0].id).rawValue)"
    press("use", in: row)
    #expect(form.sounds.inUse == .custom(form.sounds.entries[0].id))
    window.notifier.post(Self.request(AgentRequestID(sessionID: SessionID(), key: "1")))
    await wait { window.player.played.count == 2 }
    #expect(window.player.played.last?.hasSuffix(".wav") == true)

    press("rename", in: row)
    let rename = try #require(form.sections.flatMap(\.rows).first { $0.id == "rename" })
    if case .field(_, _, let set) = rename.control { set("Bell") }
    press("save", in: "rename")
    await wait { form.sounds.entries.first?.name == "Bell" }

    let exported = file.deletingLastPathComponent().appendingPathComponent(
      "Exported-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: exported) }
    var proposed = ""
    form.chooseDestination = { name, chosen in
      proposed = name
      chosen(exported)
    }
    press("export", in: row)
    // A busy Windows machine did not write it within the usual wait; a failed export ends this one.
    let clock = ContinuousClock()
    let start = clock.now
    var isWritten = false
    while !isWritten, form.sounds.problem == nil, clock.now - start < .seconds(60) {
      try await Task.sleep(for: .milliseconds(25))
      isWritten = FileManager.default.fileExists(atPath: exported.path)
    }
    if !isWritten {
      let problem = form.sounds.problem.map { "\($0)" } ?? "none"
      let waited = clock.now - start
      let replay = await Self.exportError(of: form.sounds, to: exported)
      Issue.record(
        "Not exported after \(waited); the page's problem: \(problem); done again: \(replay)")
    }
    #expect(proposed == "Bell.wav")
    let kept = await form.sounds.exportData(form.sounds.entries[0].id)
    #expect(try Data(contentsOf: exported) == kept)
    #expect(form.sounds.problem == nil)
    form.chooseDestination = { _, chosen in chosen(nil) }
    press("export", in: row)
    await wait { form.sounds.problem == .exporting }
    #expect(AlertSoundLibraryModel.exportFileName("Ding: 1/2?") == "Ding- 1-2-.wav")

    press("delete", in: row)
    await wait { form.sounds.entries.isEmpty }
    #expect(form.sounds.inUse == .systemDefault)
    await window.close()
  }

  @Test("In every language, nothing that stays on one line is wider than the settings window")
  func widths() async throws {
    let window = try Window()
    window.center.allowed = false
    let model = window.environment.appModel
    await model.refreshNotificationPermission()
    let sections =
      SettingsForm.sections(of: .requests, model: model) + window.environment.alertSounds.sections
    let languages = [
      "en", "ar", "de", "es", "fr", "hi", "it", "ja", "ko", "nl", "pl", "pt-BR", "ru", "tr", "uk",
      "zh-Hans", "zh-Hant",
    ]
    for row in sections.flatMap(\.rows) {
      var texts = row.buttons.map(\.title)
      if case .toggle = row.control { texts.append(row.title) }
      for language in languages {
        for case .localized(let resource) in texts {
          let text = Localization.string(resource, in: language)
          #expect(
            SettingsRow.estimatedWidth(of: text) <= 600, "\(language), \(row.id): “\(text)”")
        }
      }
    }
    await window.close()
  }

  @Test("Buttons too many for a line go to the next, in their order")
  func buttonLines() {
    let titles = ["Play “Two rising notes”", "Use This Sound", "Change", "Rename…", "Delete…"]
    func row(_ titles: [String]) -> SettingsRow {
      SettingsRow(
        id: "row", title: .verbatim("Row"), control: .text,
        buttons: titles.enumerated().map { index, title in
          SettingsButton(id: "\(index)", title: .verbatim(title), perform: {})
        })
    }
    let lines = row(titles).buttonLines
    #expect(lines.count == 2)
    #expect(lines.flatMap(\.buttons).map(\.title.string) == titles)
    #expect(row(["OK", "Cancel"]).buttonLines.count == 1)
    #expect(row([]).buttonLines.isEmpty)
    for name in [String(repeating: "W", count: 60), String(repeating: "音", count: 60)] {
      #expect(SettingsRow.estimatedWidth(of: "Play “\(SettingsRow.fitted(name))”") <= 400)
    }
    #expect(SettingsRow.fitted("Two rising notes") == "Two rising notes")
    #expect(row([String(repeating: "W", count: 90)]).buttonLines.count == 1)
  }
}
