import Foundation
import Testing
import VibeApplication
import VibeDesktopSpeech
import VibeDomain
import VibeLocalizationTesting
import VibePresentation

@testable import VibeDesktopComposition

/// Dictation and reading aloud as the window of Windows and Linux shows them (#511), on the
/// application composed for real; the model, the microphone and the voice are simulated.
@MainActor
@Suite("Dictation and reading aloud outside the Mac", .timeLimit(.minutes(1)))
struct SpeechPresentationTests {
  private final class Transcriber: SpeechTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var installed: Bool
    private var fails: Bool
    init(installed: Bool, fails: Bool = false) {
      self.installed = installed
      self.fails = fails
    }
    func installedSize(of variant: DictationModelVariant) -> Int64? {
      lock.withLock { installed && variant == .largeTurbo ? 5 : nil }
    }
    func download(
      _ variant: DictationModelVariant, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
      progress(0.5)
      if lock.withLock({ fails }) { throw CancellationError() }
      progress(1)
      lock.withLock { installed = true }
    }
    func prepare(_ variant: DictationModelVariant) async throws {}
    func transcribe(
      _ samples: [Float], with variant: DictationModelVariant, language: String?, prompt: String
    ) async throws -> String { "Bonjour." }
    func remove(_ variant: DictationModelVariant) async throws {
      lock.withLock { installed = false }
    }
  }

  private final class Recorder: InterruptibleRecording {
    var interrupted: (() -> Void)?
    var isAllowed = true
    var hasInput = true
    var isOpen = false
    var starts = 0
    var access: MicrophoneAccess { .undetermined }
    func requestAccess() async -> Bool { isAllowed }
    func start() throws {
      guard hasInput else { throw CocoaError(.featureUnsupported) }
      starts += 1
      isOpen = true
    }
    func takeSamples() -> [Float] { [] }
    var level: Float { 0.1 }
    func stop() -> [Float] {
      isOpen = false
      return [Float](repeating: 0.2, count: 16_000)
    }
  }

  /// Reads until it is stopped.
  private final class Synthesizer: SpeechSynthesizing, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private let fails: Bool
    init(fails: Bool = false) { self.fails = fails }
    var spoken: [String] { lock.withLock { texts } }
    func installedSize() -> Int64? { 0 }
    var downloadSize: Int64 { 0 }
    func download(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func prepare() async throws {}
    func prepare(voice: SpeechVoice, language: SpeechLanguage) async throws {}
    func speak(_ text: String, voice: SpeechVoice, language: SpeechLanguage) async throws {
      lock.withLock { texts.append(text) }
      if fails { throw CocoaError(.featureUnsupported) }
      try await Task.sleep(for: .seconds(600))
    }
    func remove() async throws {}
  }

  /// A program downloaded for one language at a time, as Piper is on Linux.
  private final class Program: SpeechSynthesizing, @unchecked Sendable {
    private let lock = NSLock()
    private var language = SpeechLanguage.english
    private var installed: Set<SpeechLanguage> = []
    private let missing: String?
    init(missing: String? = nil) { self.missing = missing }
    var languages: [SpeechLanguage] { [.english, .french] }
    var program: SpeechProgram? {
      SpeechProgram(
        name: "Piper", license: "GPL-3.0", sources: "pypi.org", voice: "siwis (CC BY 4.0)",
        missing: missing)
    }
    func choose(_ language: SpeechLanguage) { lock.withLock { self.language = language } }
    func installedSize() -> Int64? { lock.withLock { installed.contains(language) ? 9 : nil } }
    func storedSize() -> Int64? { lock.withLock { installed.isEmpty ? nil : 9 } }
    var downloadSize: Int64 { 142_000_000 }
    func download(progress: @escaping @Sendable (Double) -> Void) async throws {
      progress(1)
      lock.withLock { _ = installed.insert(language) }
    }
    func prepare() async throws {}
    func prepare(voice: SpeechVoice, language: SpeechLanguage) async throws {}
    func speak(_ text: String, voice: SpeechVoice, language: SpeechLanguage) async throws {
      throw CocoaError(.featureUnsupported)
    }
    func remove() async throws { lock.withLock { installed = [] } }
  }

  @MainActor
  private struct Window {
    let environment: DesktopEnvironment
    let speech: SpeechPresentation
    let conversation = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] })
    let data: URL
    let suite: String
    let notifications: StandInNotificationCenter

    init(
      transcriber: Transcriber?, recorder: Recorder = Recorder(),
      synthesizer: (any SpeechSynthesizing)? = nil
    ) throws {
      data = FileManager.default.temporaryDirectory
        .appendingPathComponent("VibeSpeechWindow-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
      suite = "polyvibe-speech-tests-\(UUID().uuidString)"
      let notifications = StandInNotificationCenter()
      self.notifications = notifications
      environment = DesktopEnvironment(
        configuration: DesktopEnvironment.Configuration(
          environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
          hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite,
          speech: { _ in
            DesktopSpeech(transcriber: transcriber, recorder: recorder, synthesizer: synthesizer)
          }),
        notifications: notifications)
      // Another application is in front: the window says it itself when it is there.
      environment.appModel.applicationWillResignActive()
      speech = SpeechPresentation(environment: environment)
      conversation.readAloud = environment.appModel.readAloud
      speech.show(conversation)
    }

    func close() async {
      speech.show(nil)
      await environment.shutdown(keepingAgentsRunning: false)
      UserDefaults.standard.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: data)
    }

    var notice: String? { speech.panel?.notices.first?.id }
  }

  private func wait(until condition: @MainActor () -> Bool) async {
    for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
  }

  private static func answer(_ id: String, _ text: String) -> ConversationEntry {
    ConversationEntry(id: id, date: Date().addingTimeInterval(60), content: .agentText(text))
  }

  private static func apply(
    _ entries: [ConversationEntry], revision: Int, to model: ConversationModel
  ) {
    var snapshot = ConversationSnapshot(entries: entries, availability: .available)
    snapshot.revision = revision
    snapshot.unchangedPrefix = 0
    model.apply(snapshot)
  }

  @Test("The model downloaded, the user is told, and the microphone waits for a click")
  func download() async throws {
    let recorder = Recorder()
    let window = try Window(transcriber: Transcriber(installed: false), recorder: recorder)
    #expect(window.speech.panel?.notices == [])
    #expect(window.speech.panel?.audioMode == nil)
    window.speech.toggleDictation()
    #expect(window.notice == "offer")
    window.speech.perform(.declineDownload)
    #expect(window.notice == nil)
    window.speech.toggleDictation()
    window.speech.perform(.acceptDownload)
    await wait { window.notice == "ready" }
    await wait { window.notifications.shown.count == 1 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(recorder.starts == 0)

    window.conversation.draft = "Dis"
    window.speech.perform(.dictate)
    await wait { window.notice == "recording" }
    #expect(recorder.isOpen)
    #expect(window.speech.panel?.microphone?.isRecording == true)
    window.speech.toggleDictation()
    #expect(!recorder.isOpen)
    await wait { window.notice == nil }
    #expect(window.conversation.draft == "Dis Bonjour.")
    await window.close()
  }

  @Test("A download that fails is said, and nothing is notified")
  func downloadFails() async throws {
    let window = try Window(transcriber: Transcriber(installed: false, fails: true))
    window.speech.toggleDictation()
    window.speech.perform(.acceptDownload)
    await wait { window.notice == "download-failed" }
    #expect(window.notifications.shown.isEmpty)
    window.speech.perform(.dismiss)
    #expect(window.notice == nil)
    await window.close()
  }

  @Test("A microphone refused, or missing, is said with what to do")
  func refused() async throws {
    let recorder = Recorder()
    recorder.isAllowed = false
    let window = try Window(transcriber: Transcriber(installed: true), recorder: recorder)
    var opened = 0
    window.speech.openMicrophoneSettings = { opened += 1 }
    window.speech.toggleDictation()
    await wait { window.notice == "denied" }
    #expect(
      window.speech.panel?.notices.first?.buttons.map(\.action) == [
        .openMicrophoneSettings, .dismiss,
      ])
    #expect(window.speech.panel?.notices.first?.detail?.isEmpty == false)
    window.speech.perform(.openMicrophoneSettings)
    #expect(opened == 1)
    #expect(window.notice == nil)
    recorder.isAllowed = true
    recorder.hasInput = false
    window.speech.toggleDictation()
    await wait { window.notice == "no-microphone" }
    #expect(recorder.starts == 0)
    await window.close()
  }

  @Test("Escape throws a dictation away; another conversation on screen closes the microphone")
  func letGo() async throws {
    let recorder = Recorder()
    let window = try Window(transcriber: Transcriber(installed: true), recorder: recorder)
    #expect(!window.speech.escape())
    window.speech.toggleDictation()
    await wait { recorder.isOpen }
    #expect(window.speech.escape())
    #expect(!recorder.isOpen)
    window.speech.toggleDictation()
    await wait { recorder.isOpen }
    window.speech.composerHidden()
    #expect(!recorder.isOpen)
    window.speech.toggleDictation()
    await wait { recorder.isOpen }
    window.speech.show(ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] }))
    #expect(!recorder.isOpen)
    #expect(window.conversation.draft.isEmpty)
    await window.close()
  }

  @Test("A microphone unplugged is said, and what was heard is inserted")
  func unplugged() async throws {
    let recorder = Recorder()
    let window = try Window(transcriber: Transcriber(installed: true), recorder: recorder)
    window.speech.toggleDictation()
    await wait { window.notice == "recording" }
    recorder.interrupted?()
    #expect(!recorder.isOpen)
    #expect(window.notice == "no-microphone")
    await wait { window.conversation.draft == "Bonjour." }
    window.speech.perform(.dismiss)
    #expect(window.notice == nil)
    await window.close()
  }

  @Test("Without what runs Whisper there is no microphone, nor its settings")
  func unsupported() async throws {
    let window = try Window(transcriber: nil)
    #expect(window.speech.panel?.microphone == nil)
    let pages = window.environment.appModel.settingsGroups(hasPermissions: false, scope: .desktop)
      .flatMap(\.pages)
    #expect(!pages.contains(.dictation))
    await window.close()
  }

  @Test("In the audio mode the answers that arrive are read, not those before; one click stops")
  func audioMode() async throws {
    let synthesizer = Synthesizer()
    let window = try Window(transcriber: nil, synthesizer: synthesizer)
    Self.apply([Self.answer("a", "Before.")], revision: 1, to: window.conversation)
    #expect(window.speech.panel?.audioMode == false)
    window.speech.toggleAudioMode()
    #expect(window.speech.panel?.audioMode == true)
    try await Task.sleep(for: .milliseconds(50))
    #expect(synthesizer.spoken.isEmpty)
    Self.apply(
      [Self.answer("a", "Before."), Self.answer("b", "**After**.")], revision: 2,
      to: window.conversation)
    await wait { synthesizer.spoken == ["After."] }
    #expect(window.notice == "reading")
    window.speech.perform(.stopReading)
    #expect(window.notice == nil)
    await window.close()
  }

  @Test("A reading that fails says what to check, and leads to the settings")
  func readingFails() async throws {
    let window = try Window(transcriber: nil, synthesizer: Synthesizer(fails: true))
    var shown = 0
    window.speech.showSettings = { shown += 1 }
    window.environment.appModel.readAloud?.read("Hello.", id: "a")
    await wait { window.notice == "reading-failed" }
    window.speech.perform(.openVoiceSettings)
    #expect(shown == 1)
    let model = window.environment.appModel
    #expect(model.settingsPage == .dictation)
    // There without the dictation too: the language of the voice is chosen on it.
    let pages = model.settingsGroups(hasPermissions: false, scope: .desktop).flatMap(\.pages)
    #expect(pages.contains(.dictation))
    #expect(window.notice == nil)
    await window.close()
  }

  @Test("A voice to download: asked to read, the settings say what it is, and wait for a click")
  func program() async throws {
    let window = try Window(transcriber: nil, synthesizer: Program())
    let model = window.environment.appModel
    let readAloud = try #require(model.readAloud)
    readAloud.settings.language = .english
    var shown = 0
    window.speech.showSettings = { shown += 1 }
    func row() -> SettingsRow? {
      SettingsForm.sections(of: .dictation, model: model).flatMap(\.rows)
        .first { $0.id == "reading-program" }
    }
    readAloud.read("Hello.", id: "a")
    #expect(shown == 1)
    #expect(model.settingsPage == .dictation)
    window.speech.toggleAudioMode()
    #expect(shown == 2)
    window.speech.toggleAudioMode()
    #expect(shown == 2)
    #expect(row()?.title.string == "Piper · siwis (CC BY 4.0)")
    #expect(row()?.detail?.string.contains("142") == true)
    #expect(row()?.buttons.map(\.id) == ["download"])
    let footer = SettingsForm.sections(of: .dictation, model: model)
      .first { $0.id == "reading-aloud" }?.footer?.string
    #expect(footer?.contains("GPL-3.0") == true && footer?.contains("pypi.org") == true)
    #expect(!readAloud.isModelInstalled)

    row()?.buttons.first?.perform()
    await wait { row()?.buttons.map(\.id) == ["delete"] }
    await wait { window.notifications.shown.count == 1 }
    #expect(!readAloud.isReading)
    readAloud.settings.language = .french
    // What another language left can still be deleted.
    #expect(row()?.buttons.map(\.id) == ["download", "delete"])
    readAloud.settings.language = .english
    #expect(row()?.buttons.map(\.id) == ["delete"])
    readAloud.read("Hello.", id: "a")
    await wait { window.notice == "reading-failed" }
    row()?.buttons.first?.perform()
    await wait { row()?.buttons.map(\.id) == ["download"] }
    await window.close()
  }

  @Test("A voice that cannot run says what is missing, and offers no download")
  func programMissing() async throws {
    let window = try Window(
      transcriber: nil, synthesizer: Program(missing: "Python 3.12, 3.13, 3.14"))
    let row = SettingsForm.sections(of: .dictation, model: window.environment.appModel)
      .flatMap(\.rows).first { $0.id == "reading-program" }
    #expect(row?.detail?.string.contains("Python 3.12, 3.13, 3.14") == true)
    #expect(row?.buttons.isEmpty == true)
    await window.close()
  }

  @Test("The settings say what a model weighs, and download or delete it")
  func settings() async throws {
    let window = try Window(
      transcriber: Transcriber(installed: true), synthesizer: Synthesizer())
    let model = window.environment.appModel
    func row(_ id: String) -> SettingsRow? {
      SettingsForm.sections(of: .dictation, model: model).flatMap(\.rows).first { $0.id == id }
    }
    #expect(row("model-largeTurbo")?.buttons.map(\.id) == ["delete"])
    #expect(row("model-small")?.buttons.isEmpty == true)
    #expect(row("reading-language") != nil)
    row("model-largeTurbo")?.buttons.first?.perform()
    await wait { row("model-largeTurbo")?.buttons.map(\.id) == ["download"] }
    row("model-largeTurbo")?.buttons.first?.perform()
    await wait { row("model-largeTurbo")?.buttons.map(\.id) == ["delete"] }
    await window.close()
  }
}
