import Foundation
import VibeApplication

/// What hears and speaks on Windows and Linux (#511), behind the Mac's ports.
@MainActor
public struct DesktopSpeech {
  /// `nil` where the processor cannot run Whisper: the application then offers no dictation.
  public var transcriber: (any SpeechTranscribing)?
  public var recorder: any AudioRecording
  /// The system's voices on Windows; Piper's on Linux, once downloaded. `nil` where there is no
  /// voice: no answer offers to be read, as on the Mac before macOS 15.
  public var synthesizer: (any SpeechSynthesizing)?

  public init(
    transcriber: (any SpeechTranscribing)?, recorder: any AudioRecording,
    synthesizer: (any SpeechSynthesizing)?
  ) {
    self.transcriber = transcriber
    self.recorder = recorder
    self.synthesizer = synthesizer
  }

  /// The system's. `models` is the folder the speech models are kept in.
  ///
  /// `POLYVIBE_SPEECH_RECORDING`, for the interface's proof on a runner without a sound card, names
  /// a WAVE file heard in the microphone's place; answers are then read without a sound. The value
  /// `denied` has the microphone refused.
  public static func ofThisSystem(models: URL, environment: [String: String]) -> DesktopSpeech {
    let recording = environment["POLYVIBE_SPEECH_RECORDING"].flatMap { $0.isEmpty ? nil : $0 }
    let transcriber =
      WhisperCppTranscriber.isSupported ? WhisperCppTranscriber(directory: models) : nil
    return DesktopSpeech(
      transcriber: transcriber, recorder: recording.map(recorded) ?? DesktopMicrophone(),
      synthesizer: synthesizer(
        models: models, environment: environment, isSilent: recording != nil))
  }

  private static func recorded(_ value: String) -> DesktopMicrophone {
    if value == "denied" {
      return DesktopMicrophone(source: RecordedMicrophone(samples: [], answer: .denied))
    }
    let samples = FileManager.default.contents(atPath: value).flatMap { WaveFile($0)?.heard }
    return DesktopMicrophone(
      source: RecordedMicrophone(
        samples: samples ?? [], answer: samples == nil ? .missing : .ready))
  }

  private static func synthesizer(
    models: URL, environment: [String: String], isSilent: Bool
  ) -> (any SpeechSynthesizing)? {
    #if os(Windows)
      isSilent ? WindowsSpeechSynthesizer(speaker: SilentSpeaker()) : WindowsSpeechSynthesizer()
    #elseif os(Linux) && arch(x86_64)
      PiperSpeechSynthesizer(
        directory: models.appendingPathComponent("Piper", isDirectory: true),
        python: PiperPython.find(in: PiperPython.folders(environment: environment)),
        speaker: isSilent ? SilentSpeaker() : SystemSpeaker())
    #else
      nil
    #endif
  }
}
