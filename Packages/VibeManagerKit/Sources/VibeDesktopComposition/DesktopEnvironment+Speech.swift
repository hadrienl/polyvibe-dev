import Foundation
import VibeApplication
import VibeDesktopSpeech
import VibeLocalizationCompat
import VibePersistence
import VibePresentation

extension DesktopEnvironment {
  /// Dictation and reading aloud (#511), composed as the Mac composes them: Whisper on this
  /// computer, its models beside this copy's data, the choices in the user defaults.
  func compose(_ speech: DesktopSpeech, hooks: DesktopHooks) {
    if let transcriber = speech.transcriber {
      let dictation = DictationController(
        transcriber: transcriber, recorder: speech.recorder,
        store: UserDefaultsDictationSettingsStore(suiteName: defaultsSuite))
      microphone = speech.recorder as? any InterruptibleRecording
      // Whisper gives up by itself just before.
      dictation.transcriptionLimit = .seconds(WhisperCppTranscriber.longestTranscription + 5)
      dictation.modelDidBecomeReady = { [weak appModel] in
        appModel?.announceDictationReady()
        Self.notify(
          "The speech model is ready.", "Click the microphone in the composer to dictate.",
          for: appModel, hooks: hooks)
      }
      appModel.dictation = dictation
    }
    if let synthesizer = speech.synthesizer {
      let readAloud = ReadAloudController(
        synthesizer: synthesizer, store: UserDefaultsSpeechSettingsStore(suiteName: defaultsSuite))
      readAloud.modelDidBecomeReady = { [weak appModel] in
        appModel?.announceSpeechReady()
        Self.notify(
          "The voice is ready.", "Click ▶ under an answer of the agent to hear it.",
          for: appModel, hooks: hooks)
      }
      appModel.readAloud = readAloud
    }
  }

  /// The notifications of the requests come with #510, and will say it themselves; until then the
  /// system is asked here, when the user lets Polyvibe notify. The hook leaves it out when the
  /// window is in front, which says it already.
  private static func notify(
    _ title: String.LocalizationValue, _ body: String.LocalizationValue, for model: AppModel?,
    hooks: DesktopHooks
  ) {
    guard let model, model.requestNotifier == nil, model.notifiesRequests else { return }
    hooks.notify(
      String(localized: title, bundle: .target("VibeUI")),
      String(localized: body, bundle: .target("VibeUI")))
  }
}
