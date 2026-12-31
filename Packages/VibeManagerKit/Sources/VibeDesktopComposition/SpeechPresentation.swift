import Foundation
import Observation
import VibeApplication
import VibeDesktopSpeech
import VibeDomain
import VibeLocalizationCompat
import VibePresentation

/// What the composer shows of dictation and of reading aloud on Windows and Linux (#511): the Mac's
/// button, popover and pill (`DictationButton`, `ReadAloudViews`), as words and actions a view
/// draws without knowing anything of them.
public struct SpeechPanel: Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    case acceptDownload, declineDownload, cancelDownload
    case dictate, cancelDictation
    case dismiss
    /// The system's page about the microphone, where there is one.
    case openMicrophoneSettings
    case stopReading, dismissReading, openVoiceSettings
  }

  public struct Button: Equatable, Sendable, Identifiable {
    public let action: Action
    public let title: String
    public var id: String { title }
  }

  /// A line over the composer: what is under way, what is asked, or what went wrong.
  public struct Notice: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public var detail: String?
    /// How far a download is.
    public var progress: Double?
    public var buttons: [Button] = []
  }

  public struct Microphone: Equatable, Sendable {
    public let title: String
    public let isRecording: Bool
    public let isEnabled: Bool
  }

  /// `nil` where dictation cannot run: no button.
  public let microphone: Microphone?
  /// Whether the answers are read as they arrive; `nil` where there is no voice.
  public let audioMode: Bool?
  public let notices: [Notice]
}

/// The dictation and the voice of the conversation on screen: what its composer shows, and what a
/// click does — the same calls on the shared controllers as the Mac's views.
@MainActor
@Observable
public final class SpeechPresentation {
  @ObservationIgnored private let model: AppModel
  /// The conversation on screen.
  public private(set) var conversation: ConversationModel?
  /// Puts what was said into a conversation's draft: at the caret of its field, by the view.
  @ObservationIgnored public var insert: (String, ConversationModel) -> Void = {
    text, conversation in
    SpeechPresentation.append(text, to: conversation)
  }
  @ObservationIgnored public var openMicrophoneSettings: (() -> Void)?
  /// Shows the settings window, whose page is chosen already.
  @ObservationIgnored public var showSettings: () -> Void = {}
  @ObservationIgnored private var following = 0
  /// The microphone went during the last dictation.
  private var isMicrophoneLost = false

  public init(environment: DesktopEnvironment) {
    model = environment.appModel
    environment.microphone?.interrupted = { [weak self] in self?.microphoneLost() }
    // Asked to read without a voice: where it is downloaded.
    model.readAloud?.showSettings = { [weak self] in self?.showVoiceSettings() }
  }

  /// Unplugged while the user speaks: said, and what was heard until then is inserted.
  private func microphoneLost() {
    guard let conversation, let dictation = model.dictation, dictation.phase == .recording,
      dictation.concerns(ObjectIdentifier(conversation))
    else { return }
    toggleDictation()
    isMicrophoneLost = true
  }

  public nonisolated static let audioModeTitle = LocalizedStringResource(
    "Audio Mode", bundle: .target("VibeConversationUI"))

  /// The end of the draft, where the field did not have the keyboard: the Mac's rule.
  public static func append(_ text: String, to conversation: ConversationModel) {
    conversation.draft += DictationTranscript.spaced(
      text, after: conversation.draft.last, before: nil)
  }

  // MARK: - What the conversation on screen means for the voice

  /// Another conversation on screen, or none: the microphone is never left open behind the user,
  /// and what was read of the one that leaves stops.
  public func show(_ next: ConversationModel?) {
    guard next !== conversation else { return }
    if let left = conversation {
      model.dictation?.release(ObjectIdentifier(left))
      model.readAloud?.follow(left.agentAnswers, in: ObjectIdentifier(left), isOnScreen: false)
    }
    isMicrophoneLost = false
    conversation = next
    following += 1
    follow(following)
  }

  /// The composer left the screen, its conversation still selected: nothing would say any more that
  /// the microphone is open, nor stop it. What was already said is still written in the draft.
  public func composerHidden() {
    guard let conversation else { return }
    model.dictation?.release(ObjectIdentifier(conversation))
  }

  /// The audio mode: each answer that arrives in the conversation on screen is read (#357).
  private func follow(_ token: Int) {
    guard token == following, let conversation, let readAloud = model.readAloud else { return }
    let isWorking = Observation.withObservationTracking {
      _ = conversation.lastAgentAnswerID
      _ = conversation.snapshot.availability
      return conversation.isAgentWorking
    } onChange: { [weak self] in
      Task { @MainActor in self?.follow(token) }
    }
    // Not before the conversation is read: its history would be taken for answers just arrived.
    guard conversation.snapshot.availability != .loading else { return }
    readAloud.follow(
      conversation.agentAnswers, in: ObjectIdentifier(conversation), isOnScreen: true)
    if !isWorking { readAloud.turnEnded(in: ObjectIdentifier(conversation)) }
  }

  // MARK: - Clicks

  /// The microphone's button: starts a dictation, or ends it and inserts what was said.
  public func toggleDictation() {
    guard let conversation, let dictation = model.dictation else { return }
    isMicrophoneLost = false
    // The microphone would hear the voice.
    model.readAloud?.stop()
    dictation.toggle(
      DictationController.Request(
        owner: ObjectIdentifier(conversation),
        vocabulary: { [weak conversation] in await conversation?.dictationVocabulary() ?? "" },
        insert: { [weak self, weak conversation] text in
          guard let conversation else { return }
          self?.insert(text, conversation)
        }))
  }

  public func toggleAudioMode() {
    guard let readAloud = model.readAloud else { return }
    readAloud.settings.readsAnswers.toggle()
    // As on the Mac: without its voice, the settings show where it is downloaded.
    if readAloud.settings.readsAnswers, !readAloud.isModelInstalled { showVoiceSettings() }
  }

  private func showVoiceSettings() {
    model.settingsPage = .dictation
    showSettings()
  }

  /// Escape in the field: a dictation is thrown away. Whether there was one.
  public func escape() -> Bool {
    guard let conversation, let dictation = model.dictation, dictation.phase == .recording,
      dictation.concerns(ObjectIdentifier(conversation))
    else { return false }
    dictation.cancel()
    return true
  }

  public func perform(_ action: SpeechPanel.Action) {
    switch action {
    case .acceptDownload: model.dictation?.acceptDownload()
    case .declineDownload, .cancelDownload, .cancelDictation: model.dictation?.cancel()
    case .dictate: toggleDictation()
    case .dismiss:
      isMicrophoneLost = false
      model.dictation?.dismissProblem()
    case .openMicrophoneSettings:
      model.dictation?.dismissProblem()
      openMicrophoneSettings?()
    case .stopReading: model.readAloud?.stop()
    case .dismissReading: model.readAloud?.dismissProblem()
    case .openVoiceSettings:
      model.readAloud?.dismissProblem()
      showVoiceSettings()
    }
  }

  // MARK: - What is shown

  /// Read under observation: it changes with the controllers.
  public var panel: SpeechPanel? {
    guard let conversation else { return nil }
    var notices: [SpeechPanel.Notice] = []
    var microphone: SpeechPanel.Microphone?
    if let dictation = model.dictation {
      let owner = ObjectIdentifier(conversation)
      let isMine = dictation.concerns(owner)
      let isRecording = isMine && dictation.phase == .recording
      microphone = SpeechPanel.Microphone(
        title: isRecording ? Self.text("Stop Dictation") : Self.text("Dictate"),
        isRecording: isRecording,
        // A recording can always be stopped: the agent may have asked something meanwhile.
        isEnabled: isRecording
          || (conversation.composerState == .ready && dictation.phase == .idle))
      if isMicrophoneLost { notices.append(notice(of: .noMicrophone)) }
      if isMine, dictation.problem == nil || !isMicrophoneLost,
        let notice = notice(of: dictation)
      {
        notices.append(notice)
      }
    }
    if let readAloud = model.readAloud {
      if readAloud.isReading {
        notices.append(
          SpeechPanel.Notice(
            id: "reading", title: Self.text("Reading aloud"),
            buttons: [.init(action: .stopReading, title: Self.text("Stop Reading"))]))
      } else if readAloud.problem == .readingFailed {
        notices.append(
          SpeechPanel.Notice(
            id: "reading-failed", title: Self.text("The answer could not be read aloud."),
            detail: Self.readingAdvice(isProgram: readAloud.program != nil),
            buttons: [
              .init(action: .openVoiceSettings, title: Self.text("Settings")),
              .init(action: .dismissReading, title: Self.text("Dismiss")),
            ]))
      }
    }
    return SpeechPanel(
      microphone: microphone, audioMode: model.readAloud?.settings.readsAnswers, notices: notices)
  }

  private func notice(of dictation: DictationController) -> SpeechPanel.Notice? {
    if let problem = dictation.problem { return notice(of: problem) }
    if dictation.isReadyToDictate {
      return SpeechPanel.Notice(
        id: "ready", title: Self.text("The speech model is ready."),
        detail: Self.text("Click the microphone to dictate."),
        buttons: [
          .init(action: .dictate, title: Self.text("Dictate")),
          .init(action: .dismiss, title: Self.text("Dismiss")),
        ])
    }
    switch dictation.phase {
    case .offeringDownload:
      let size = ByteCountFormatter.string(
        fromByteCount: dictation.settings.variant.downloadSize, countStyle: .file)
      return SpeechPanel.Notice(
        id: "offer", title: Self.text("Download the speech model?"),
        detail: String(
          localized: """
            Dictation runs on this computer, with Whisper. Its model (\(size)) is downloaded once \
            and kept: what you say never leaves your computer.
            """,
          bundle: .module,
          comment: "Before the speech model is downloaded; the argument is its size."),
        buttons: [
          .init(action: .acceptDownload, title: Self.text("Download")),
          .init(action: .declineDownload, title: Self.text("Not Now")),
        ])
    case .downloading(let fraction):
      return SpeechPanel.Notice(
        id: "downloading", title: Self.text("Downloading the speech model…"),
        detail: fraction.formatted(.percent.precision(.fractionLength(0)).locale(.interface)),
        progress: fraction,
        buttons: [.init(action: .cancelDownload, title: Self.text("Cancel"))])
    case .preparing:
      return SpeechPanel.Notice(id: "preparing", title: Self.text("Preparing the speech model…"))
    case .recording:
      return SpeechPanel.Notice(
        id: "recording",
        title: Self.text("Dictating… click ■ to insert what you said · Esc to cancel"),
        buttons: [.init(action: .cancelDictation, title: Self.text("Cancel"))])
    case .transcribing:
      return SpeechPanel.Notice(id: "transcribing", title: Self.text("Transcribing…"))
    case .idle, .discussing:
      return nil
    }
  }

  private func notice(of problem: DictationController.Problem) -> SpeechPanel.Notice {
    let dismiss = SpeechPanel.Button(action: .dismiss, title: Self.text("Dismiss"))
    switch problem {
    case .microphoneDenied:
      var buttons = [dismiss]
      if openMicrophoneSettings != nil {
        buttons.insert(.init(action: .openMicrophoneSettings, title: Self.text("Settings")), at: 0)
      }
      return SpeechPanel.Notice(
        id: "denied", title: Self.text("Polyvibe may not use the microphone."),
        detail: Self.microphoneAdvice, buttons: buttons)
    case .noMicrophone:
      return SpeechPanel.Notice(
        id: "no-microphone", title: Self.text("No microphone is available."),
        detail: String(
          localized: "Connect one, or choose one in the system's sound settings.", bundle: .module,
          comment: "Under “No microphone is available.”, on Windows and Linux."),
        buttons: [dismiss])
    case .downloadFailed:
      return SpeechPanel.Notice(
        id: "download-failed", title: Self.text("The speech model could not be downloaded."),
        detail: Self.text("Check the connection, then dictate again."), buttons: [dismiss])
    case .nothingHeard:
      return SpeechPanel.Notice(
        id: "nothing-heard", title: Self.text("Nothing was heard."),
        detail: String(
          localized:
            "Speak closer to the microphone, or check the input chosen in the system's sound settings.",
          bundle: .module, comment: "Under “Nothing was heard.”, on Windows and Linux."),
        buttons: [dismiss])
    case .transcriptionFailed:
      return SpeechPanel.Notice(
        id: "transcription-failed", title: Self.text("What you said could not be transcribed."),
        detail: Self.text(
          "Try again. If it keeps failing, delete the model in Settings › Voice and download it again."
        ), buttons: [dismiss])
    }
  }

  private static func readingAdvice(isProgram: Bool) -> String {
    isProgram
      ? String(
        localized: """
          Check the output chosen in the system's sound settings, then try again. If it keeps \
          failing, delete the voice in Settings › Voice and download it again.
          """,
        bundle: .module, comment: "Under “The answer could not be read aloud.”, on Linux.")
      : String(
        localized:
          "Check that the system has a voice for the language chosen in Settings › Voice, then try again.",
        bundle: .module, comment: "Under “The answer could not be read aloud.”, on Windows.")
  }

  private static var microphoneAdvice: String {
    #if os(Windows)
      String(
        localized: """
          Turn on microphone access, and access for desktop apps, in Settings › Privacy & security \
          › Microphone, then dictate again.
          """,
        bundle: .module,
        comment:
          "The microphone refused to Polyvibe on Windows: the names of Windows' own settings."
      )
    #else
      String(
        localized:
          "The sound server refuses it. Allow it in the system's privacy or sound settings, then dictate again.",
        bundle: .module,
        comment: "The microphone refused to Polyvibe on Linux, by PulseAudio or PipeWire.")
    #endif
  }

  /// A sentence of the Mac's composer, from its catalog.
  private static func text(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .target("VibeConversationUI"))
  }
}
