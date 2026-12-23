import Foundation
import VibeApplication
import VibeDesktopSpeech
import VibePersistence
import VibePresentation

extension DesktopEnvironment {
  /// Dictation and reading aloud (#511), composed as the Mac composes them: Whisper on this
  /// computer, its models beside this copy's data, the choices in the user defaults.
  func compose(_ speech: DesktopSpeech) {
    if let transcriber = speech.transcriber {
      let dictation = DictationController(
        transcriber: transcriber, recorder: speech.recorder,
        store: UserDefaultsDictationSettingsStore(suiteName: defaultsSuite))
      microphone = speech.recorder as? any InterruptibleRecording
      // Whisper gives up by itself just before.
      dictation.transcriptionLimit = .seconds(WhisperCppTranscriber.longestTranscription + 5)
      dictation.modelDidBecomeReady = { [weak appModel] in appModel?.announceDictationReady() }
      appModel.dictation = dictation
    }
    if let synthesizer = speech.synthesizer {
      let readAloud = ReadAloudController(
        synthesizer: synthesizer, store: UserDefaultsSpeechSettingsStore(suiteName: defaultsSuite))
      readAloud.modelDidBecomeReady = { [weak appModel] in appModel?.announceSpeechReady() }
      appModel.readAloud = readAloud
    }
  }
}
