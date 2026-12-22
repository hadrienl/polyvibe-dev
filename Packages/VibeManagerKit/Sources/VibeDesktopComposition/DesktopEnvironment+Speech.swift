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
        guard let appModel else { return }
        appModel.announceDictationReady()
        // The notifications of the requests come with #510, and will say it themselves; until then
        // the system is asked here, when the user lets Polyvibe notify. The hook leaves it out
        // when the window is in front, which says it already.
        guard appModel.requestNotifier == nil, appModel.notifiesRequests else { return }
        hooks.notify(
          String(localized: "The speech model is ready.", bundle: .target("VibeUI")),
          String(
            localized: "Click the microphone in the composer to dictate.", bundle: .target("VibeUI")
          ))
      }
      appModel.dictation = dictation
    }
    if let synthesizer = speech.synthesizer {
      appModel.readAloud = ReadAloudController(
        synthesizer: synthesizer, store: UserDefaultsSpeechSettingsStore(suiteName: defaultsSuite))
    }
  }
}
