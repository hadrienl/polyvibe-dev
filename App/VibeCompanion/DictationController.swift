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

  @ObservationIgnored private var recognition: SpeechRecognition?
  /// Writes an edit in the composer's draft, for the dictation under way.
  @ObservationIgnored private var write: ((DictationEdit) -> Void)?
  /// How long the last words may take to be recognized once the user stopped.
  @ObservationIgnored private let finishingLimit = Duration.seconds(5)

  /// The composer's button: starts a dictation at the cursor, or stops the one under way.
  func toggle(draft: String, cursor: Int?, write: @escaping (DictationEdit) -> Void) {
    perform(state.toggle(draft: draft, cursor: cursor), write: write)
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

  private func perform(
    _ command: CompanionDictation.Command, write: ((DictationEdit) -> Void)? = nil
  ) {
    switch command {
    case .none:
      break
    case .start(let attempt):
      self.write = write
      Task { await start(attempt) }
    case .finish:
      let attempt = state.attempt
      recognition?.finish()
      Task {
        try? await Task.sleep(for: finishingLimit)
        // Still not over: what was recognized stays, the rest is dropped.
        if state.attempt == attempt, state.phase == .finishing {
          perform(state.release())
        }
      }
    case .cancel:
      stopRecognition()
    }
  }

  private func start(_ attempt: Int) async {
    do {
      try await SpeechRecognition.requestMicrophone()
      guard isCurrent(attempt) else { return }
      let recognition = try await SpeechRecognition.prepare()
      guard isCurrent(attempt) else { return }
      // VoiceOver says the dictation starts before the microphone opens: it does not dictate its
      // own voice.
      await Self.announceListening()
      guard isCurrent(attempt) else { return }
      try recognition.listen(
        hearing: { [weak self] text, isFinal in self?.hear(text, isFinal: isFinal, attempt: attempt)
        },
        ended: { [weak self] error in self?.ended(attempt, error: error) })
      self.recognition = recognition
      guard state.didStartListening(attempt: attempt) else { return stopRecognition() }
    } catch {
      guard state.fail(Self.problem(error), attempt: attempt) else { return }
      stopRecognition()
    }
  }

  private func isCurrent(_ attempt: Int) -> Bool {
    state.attempt == attempt && state.phase == .preparing
  }

  private func hear(_ text: String, isFinal: Bool, attempt: Int) {
    guard let edit = state.hear(text, isFinal: isFinal, attempt: attempt) else { return }
    write?(edit)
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
    recognition?.cancel()
    recognition = nil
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

/// iOS's speech recognition on the device (`SpeechAnalyzer`, `SpeechTranscriber`), fed by the
/// microphone. The audio never leaves the phone: only the text reaches the draft.
@MainActor
private final class SpeechRecognition {
  private let transcriber: SpeechTranscriber
  private let analyzer: SpeechAnalyzer
  private let format: AVAudioFormat
  private let audio = AVAudioEngine()
  private var input: AsyncStream<AnalyzerInput>.Continuation?
  private var results: Task<Void, Never>?
  private var isListening = false

  private init(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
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
  /// yet.
  static func prepare() async throws -> SpeechRecognition {
    guard SpeechTranscriber.isAvailable else {
      throw CompanionDictation.Problem.unsupportedLanguage
    }
    let preferred = Locale.preferredLanguages.map(Locale.init(identifier:))
    guard
      let locale = DictationLanguage.choose(
        preferred: preferred, supported: await SpeechTranscriber.supportedLocales)
    else { throw CompanionDictation.Problem.unsupportedLanguage }
    let transcriber = SpeechTranscriber(
      locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
      attributeOptions: [])
    do {
      if !(await AssetInventory.reservedLocales).contains(locale) {
        // Beyond the locales an application may hold, the installation below says so.
        _ = try? await AssetInventory.reserve(locale: locale)
      }
      if let installation = try await AssetInventory.assetInstallationRequest(
        supporting: [transcriber])
      {
        try await installation.downloadAndInstall()
      }
    } catch {
      throw CompanionDictation.Problem.modelUnavailable
    }
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
    else { throw CompanionDictation.Problem.failed }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    try await analyzer.prepareToAnalyze(in: format)
    return SpeechRecognition(transcriber: transcriber, analyzer: analyzer, format: format)
  }

  /// Opens the microphone and recognizes what it hears.
  /// - Parameters:
  ///   - hearing: each result, volatile or final.
  ///   - ended: once the recognition is over, with the error that ended it, if any.
  func listen(
    hearing: @escaping @MainActor (String, Bool) -> Void,
    ended: @escaping @MainActor ((any Error)?) -> Void
  ) throws {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.record, mode: .measurement)
      try session.setActive(true, options: .notifyOthersOnDeactivation)
    } catch {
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
      block: Self.tap(converting: converter, into: input))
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
    guard isListening else { return }
    isListening = false
    audio.stop()
    audio.inputNode.removeTap(onBus: 0)
    input?.finish()
    input = nil
    deactivate()
  }

  private func deactivate() {
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  /// The microphone's tap, made outside the main actor: it is called on the audio thread.
  private nonisolated static func tap(
    converting converter: BufferConverter, into input: AsyncStream<AnalyzerInput>.Continuation
  ) -> AVAudioNodeTapBlock {
    { buffer, _ in
      guard let converted = converter.convert(buffer) else { return }
      input.yield(AnalyzerInput(buffer: converted))
    }
  }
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
