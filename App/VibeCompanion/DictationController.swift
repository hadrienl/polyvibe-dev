@preconcurrency import AVFoundation
import CompanionCore
import Observation
import Speech
import UIKit

/// The dictation of a conversation's composer (#701): iOS's speech recognition, on the phone,
/// writes what is said in the draft as it is recognized — never sent. Its phases and where the
/// text goes are `CompanionDictation`'s, tested in CompanionKit; this runs the microphone and the
/// recognition they ask for.
@MainActor
@Observable
final class DictationController {
  private(set) var state = CompanionDictation()
  var phase: CompanionDictation.Phase { state.phase }
  var problem: CompanionDictation.Problem? { state.problem }
  /// How far the language's model is downloaded, while the dictation waits for it.
  var download: Double? { state.download }
  /// How loud the microphone hears, from 0 to 1, while it listens: the button shows the voice is
  /// heard before the first words are recognized.
  private(set) var level: Float = 0

  @ObservationIgnored private var recognition: SpeechRecognition?
  /// The dictation being prepared: cancelled, a download under way stops with it.
  @ObservationIgnored private var preparation: Task<Void, Never>?
  /// The composer's draft as it is now, and how an edit is written in it.
  @ObservationIgnored private var draft: (() -> String)?
  @ObservationIgnored private var write: ((DictationEdit) -> Void)?
  /// How long the last words may take to be recognized once the user stopped.
  @ObservationIgnored private let finishingLimit = Duration.seconds(5)

  /// The composer's button: starts a dictation at the cursor, or stops the one under way.
  /// - Parameters:
  ///   - read: the draft as it is when a result arrives.
  ///   - write: writes an edit in the draft.
  func toggle(
    draft: String, cursor: Int?, read: @escaping () -> String,
    write: @escaping (DictationEdit) -> Void
  ) {
    let command = state.toggle(draft: draft, cursor: cursor)
    if case .start = command {
      self.draft = read
      self.write = write
    }
    perform(command)
  }

  /// The draft changed: typed by the user, it stops the dictation.
  func draftChanged(_ draft: String) {
    perform(state.draftChanged(draft))
  }

  /// The conversation left, or the application in the background: the microphone closes, what
  /// was recognized stays in the draft.
  func release() {
    perform(state.release())
  }

  func dismissProblem() {
    state.dismissProblem()
  }

  private func perform(_ command: CompanionDictation.Command) {
    switch command {
    case .none:
      break
    case .start(let attempt):
      preparation = Task { await start(attempt) }
    case .finish:
      let attempt = state.attempt
      level = 0
      recognition?.finish()
      Task {
        try? await Task.sleep(for: finishingLimit)
        // Still not over: what was recognized stays, the rest is dropped.
        if state.attempt == attempt, state.phase == .finishing {
          perform(state.release())
        }
      }
    case .cancel:
      preparation?.cancel()
      preparation = nil
      stopRecognition()
    }
  }

  private func start(_ attempt: Int) async {
    do {
      try await SpeechRecognition.requestMicrophone()
      guard isCurrent(attempt) else { return }
      let recognition = try await SpeechRecognition.prepare { [weak self] fraction in
        self?.state.downloading(fraction, attempt: attempt)
      }
      // Given up on while it was prepared: its analyzer is let go of.
      guard isCurrent(attempt) else { return recognition.cancel() }
      self.recognition = recognition
      // VoiceOver says the dictation starts before the microphone opens: it does not dictate its
      // own voice.
      await Self.announceListening()
      guard isCurrent(attempt) else { return }
      try recognition.listen(
        hearing: { [weak self] text, isFinal in
          self?.hear(text, isFinal: isFinal, attempt: attempt)
        },
        level: { [weak self] level in
          guard let self, self.state.attempt == attempt, self.phase == .listening else { return }
          self.level = level
        },
        interrupted: { [weak self] in self?.interrupted(attempt) },
        ended: { [weak self] error in self?.ended(attempt, error: error) })
      guard state.didStartListening(attempt: attempt) else { return stopRecognition() }
    } catch {
      guard state.fail(Self.problem(error), attempt: attempt) else { return }
      stopRecognition()
    }
  }

  private func isCurrent(_ attempt: Int) -> Bool {
    state.attempt == attempt && state.phase == .preparing && !Task.isCancelled
  }

  private func hear(_ text: String, isFinal: Bool, attempt: Int) {
    guard let draft else { return }
    switch state.hear(text, isFinal: isFinal, attempt: attempt, draft: draft()) {
    case .unchanged: break
    case .edit(let edit): write?(edit)
    case .stopped: stopRecognition()
    }
  }

  private func interrupted(_ attempt: Int) {
    perform(state.interrupt(attempt: attempt))
  }

  private func ended(_ attempt: Int, error: (any Error)?) {
    if let error {
      guard state.fail(Self.problem(error), attempt: attempt) else { return }
    } else {
      state.didFinish(attempt: attempt)
    }
    if state.attempt == attempt { stopRecognition() }
  }

  private func stopRecognition() {
    level = 0
    recognition?.cancel()
    recognition = nil
    draft = nil
    write = nil
  }

  private static func problem(_ error: any Error) -> CompanionDictation.Problem {
    error as? CompanionDictation.Problem ?? .failed
  }

  /// With VoiceOver on, « Speak now » said to its end — 3 seconds at most — before the microphone
  /// opens.
  private static func announceListening() async {
    guard UIAccessibility.isVoiceOverRunning else { return }
    let announced = Task { @MainActor in
      for await _ in NotificationCenter.default.notifications(
        named: UIAccessibility.announcementDidFinishNotification)
      {
        return
      }
    }
    UIAccessibility.post(notification: .announcement, argument: String(localized: "Speak now"))
    let limit = Task {
      try? await Task.sleep(for: .seconds(3))
      announced.cancel()
    }
    await announced.value
    limit.cancel()
  }
}

/// iOS's speech recognition on the device (`SpeechAnalyzer`, `DictationTranscriber`), fed by the
/// microphone. The audio never leaves the phone: only the text reaches the draft.
@MainActor
private final class SpeechRecognition {
  private let transcriber: DictationTranscriber
  private let analyzer: SpeechAnalyzer
  private let format: AVAudioFormat
  private let audio = AVAudioEngine()
  private var input: AsyncStream<AnalyzerInput>.Continuation?
  private var results: Task<Void, Never>?
  private var isListening = false
  /// The audio session as the application had it, given back once the microphone closes: the
  /// web view's sound is not left silenced by a recording category.
  private var previousSession:
    (
      AVAudioSession.Category, AVAudioSession.Mode,
      AVAudioSession.CategoryOptions
    )?
  /// What tells that the microphone was taken away: an interruption, a lost input, the audio
  /// reconfigured.
  private var observers: [any NSObjectProtocol] = []

  private init(transcriber: DictationTranscriber, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
    self.transcriber = transcriber
    self.analyzer = analyzer
    self.format = format
  }

  /// Asks for the microphone the first time; refused, now or before, it throws.
  static func requestMicrophone() async throws {
    switch AVAudioApplication.shared.recordPermission {
    case .granted:
      return
    case .undetermined:
      guard await AVAudioApplication.requestRecordPermission() else {
        throw CompanionDictation.Problem.microphoneDenied
      }
    case .denied:
      throw CompanionDictation.Problem.microphoneDenied
    @unknown default:
      throw CompanionDictation.Problem.microphoneDenied
    }
  }

  /// The recognition in the user's language, its model installed if the device does not have it
  /// yet. Cancelled, a download under way stops.
  /// - Parameter downloading: how far the model is downloaded, while it is.
  static func prepare(downloading: @escaping @MainActor (Double) -> Void) async throws
    -> SpeechRecognition
  {
    let preferred = Locale.preferredLanguages.map(Locale.init(identifier:))
    guard
      let locale = DictationLanguage.choose(
        preferred: preferred, supported: await DictationTranscriber.supportedLocales)
    else { throw CompanionDictation.Problem.unsupportedLanguage }
    try await reserve(locale)
    // The keyboard's dictation, made to show words as they are said, rather than
    // `SpeechTranscriber`'s long transcription, whose first words came seconds late (#701).
    let transcriber = DictationTranscriber(
      locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
      reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
    try await install(transcriber, downloading: downloading)
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
    else { throw CompanionDictation.Problem.failed }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    do {
      try await analyzer.prepareToAnalyze(in: format)
    } catch {
      await analyzer.cancelAndFinishNow()
      throw error
    }
    return SpeechRecognition(transcriber: transcriber, analyzer: analyzer, format: format)
  }

  /// Holds `locale` for the application, which iOS allows for a few locales only: the others the
  /// application reserved for earlier dictations are let go of.
  private static func reserve(_ locale: Locale) async throws {
    let reserved = await AssetInventory.reservedLocales
    for other in reserved where other != locale {
      await AssetInventory.release(reservedLocale: other)
    }
    guard !reserved.contains(locale) else { return }
    do {
      try await AssetInventory.reserve(locale: locale)
    } catch {
      throw CompanionDictation.Problem.languageNotReserved
    }
  }

  /// Installs the transcriber's model when the device does not have it, its progress said.
  private static func install(
    _ transcriber: DictationTranscriber, downloading: @escaping @MainActor (Double) -> Void
  ) async throws {
    let installation: AssetInstallationRequest?
    do {
      installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
    } catch {
      throw CompanionDictation.Problem.modelUnavailable
    }
    guard let installation else { return }
    let progress = installation.progress
    let watch = Task { @MainActor in
      while !Task.isCancelled {
        downloading(progress.fractionCompleted)
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    defer { watch.cancel() }
    do {
      try await withTaskCancellationHandler {
        try await installation.downloadAndInstall()
      } onCancel: {
        installation.progress.cancel()
      }
    } catch {
      try Task.checkCancellation()
      throw CompanionDictation.Problem.modelUnavailable
    }
  }

  /// Opens the microphone and recognizes what it hears.
  /// - Parameters:
  ///   - hearing: each result, volatile or final.
  ///   - level: how loud the microphone hears, from 0 to 1, about ten times a second.
  ///   - interrupted: the microphone taken away — a call, a headset gone, the audio reconfigured.
  ///   - ended: once the recognition is over, with the error that ended it, if any.
  func listen(
    hearing: @escaping @MainActor (String, Bool) -> Void,
    level: @escaping @MainActor @Sendable (Float) -> Void,
    interrupted: @escaping @MainActor () -> Void,
    ended: @escaping @MainActor ((any Error)?) -> Void
  ) throws {
    let session = AVAudioSession.sharedInstance()
    previousSession = (session.category, session.mode, session.categoryOptions)
    do {
      // A Bluetooth headset's microphone, when one is worn.
      // The default mode, its gain adjusted to the voice: `.measurement` leaves it quiet, which
      // the recognition hears late.
      try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
      try session.setActive(true, options: .notifyOthersOnDeactivation)
    } catch {
      deactivate()
      throw CompanionDictation.Problem.microphoneUnavailable
    }
    let microphone = audio.inputNode.outputFormat(forBus: 0)
    guard microphone.sampleRate > 0, microphone.channelCount > 0,
      let converter = BufferConverter(from: microphone, to: format)
    else {
      deactivate()
      throw CompanionDictation.Problem.microphoneUnavailable
    }
    let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
    self.input = input
    audio.inputNode.installTap(
      onBus: 0, bufferSize: 4_096, format: microphone,
      block: Self.tap(converting: converter, into: input, level: level))
    audio.prepare()
    do {
      try audio.start()
    } catch {
      audio.inputNode.removeTap(onBus: 0)
      input.finish()
      deactivate()
      throw CompanionDictation.Problem.microphoneUnavailable
    }
    isListening = true
    // A change of configuration stops the engine, its tap made for the microphone it had: what
    // was heard is recognized to its end, as for an interruption or a lost input.
    observers = Self.observe(session: session, engine: audio) { [weak self] _ in
      guard let self, self.isListening else { return }
      interrupted()
    }
    let analyzer = analyzer
    let transcriber = transcriber
    results = Task {
      do {
        try await analyzer.start(inputSequence: stream)
        for try await result in transcriber.results {
          hearing(String(result.text.characters), result.isFinal)
        }
        ended(nil)
      } catch is CancellationError {
        ended(nil)
      } catch {
        ended(error)
      }
    }
  }

  /// The microphone closed, what was said recognized to its end.
  func finish() {
    closeMicrophone()
    let analyzer = analyzer
    Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
  }

  /// The microphone closed, the recognition stopped where it is.
  func cancel() {
    closeMicrophone()
    results?.cancel()
    results = nil
    let analyzer = analyzer
    Task { await analyzer.cancelAndFinishNow() }
  }

  private func closeMicrophone() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    guard isListening else { return }
    isListening = false
    audio.stop()
    audio.inputNode.removeTap(onBus: 0)
    input?.finish()
    input = nil
    deactivate()
  }

  private func deactivate() {
    let session = AVAudioSession.sharedInstance()
    try? session.setActive(false, options: .notifyOthersOnDeactivation)
    if let (category, mode, options) = previousSession {
      try? session.setCategory(category, mode: mode, options: options)
    }
    previousSession = nil
  }

  /// What may have taken the microphone away.
  private enum Change: Equatable, Sendable {
    /// A call, Siri, another application's recording.
    case interruption
    /// The input recorded from is gone: a headset unplugged or out of range.
    case inputLost
    /// The engine's audio reconfigured, perhaps to another microphone.
    case configuration
  }

  /// The notifications that say the microphone was taken away, made outside the main actor: they
  /// are posted on the main queue, where they are handed to `changed`.
  private nonisolated static func observe(
    session: AVAudioSession, engine: AVAudioEngine,
    changed: @escaping @MainActor @Sendable (Change) -> Void
  ) -> [any NSObjectProtocol] {
    let center = NotificationCenter.default
    let report: @Sendable (Change) -> Void = { change in
      MainActor.assumeIsolated { changed(change) }
    }
    return [
      center.addObserver(
        forName: AVAudioSession.interruptionNotification, object: session, queue: .main
      ) { notification in
        let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
          .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        if type == .began { report(.interruption) }
      },
      center.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
      ) { notification in
        let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
          .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        let previous =
          notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
          as? AVAudioSessionRouteDescription
        // The input it recorded from is gone: a headset unplugged or out of range.
        let inputs = Set(AVAudioSession.sharedInstance().currentRoute.inputs.map(\.uid))
        let lost = previous?.inputs.contains { !inputs.contains($0.uid) } ?? false
        if reason == .oldDeviceUnavailable, lost { report(.inputLost) }
      },
      center.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
      ) { _ in report(.configuration) },
    ]
  }

  /// The microphone's tap, made outside the main actor: it is called on the audio thread.
  private nonisolated static func tap(
    converting converter: BufferConverter, into input: AsyncStream<AnalyzerInput>.Continuation,
    level: @escaping @MainActor @Sendable (Float) -> Void
  ) -> AVAudioNodeTapBlock {
    { buffer, _ in
      if let loudness = loudness(of: buffer) { Task { @MainActor in level(loudness) } }
      guard let converted = converter.convert(buffer) else { return }
      input.yield(AnalyzerInput(buffer: converted))
    }
  }
}

/// How loud a buffer of the microphone is, from 0 (silence, -60 dB and below) to 1 (-10 dB): its
/// first channel's root mean square, on a scale of decibels, as the ear hears.
private nonisolated func loudness(of buffer: AVAudioPCMBuffer) -> Float? {
  guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return nil }
  let count = Int(buffer.frameLength)
  var sum: Float = 0
  for index in 0..<count { sum += samples[index] * samples[index] }
  let rms = (sum / Float(count)).squareRoot()
  let decibels = 20 * log10(max(rms, 1e-7))
  return min(1, max(0, (decibels + 60) / 50))
}

/// The microphone's buffers in the format the recognition reads. Used on the audio thread alone.
private final class BufferConverter: @unchecked Sendable {
  private let converter: AVAudioConverter?
  private let format: AVAudioFormat

  init?(from microphone: AVAudioFormat, to format: AVAudioFormat) {
    self.format = format
    if microphone == format {
      converter = nil
    } else {
      guard let converter = AVAudioConverter(from: microphone, to: format) else { return nil }
      // Neither the start of a buffer nor its end is lost between two buffers.
      converter.primeMethod = .none
      self.converter = converter
    }
  }

  func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard let converter else { return buffer }
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up))
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
      return nil
    }
    let given = Given()
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, status in
      guard !given.value else {
        status.pointee = .noDataNow
        return nil
      }
      given.value = true
      status.pointee = .haveData
      return buffer
    }
    guard status != .error, output.frameLength > 0 else { return nil }
    return output
  }

  /// Whether the buffer was given to the converter, which asks until it is told there is no more.
  private final class Given: @unchecked Sendable {
    var value = false
  }
}
