import CDesktopAudio
import Foundation

/// The default output: waveOut on Windows, PulseAudio or PipeWire on Linux.
struct SystemSpeaker: SpeechPlaying {
  enum Failure: Error {
    case noOutput
  }

  private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false
    var value: Bool { lock.withLock { isCancelled } }
    func cancel() { lock.withLock { isCancelled = true } }
  }

  func play(_ wave: WaveFile) async throws {
    let cancellation = Cancellation()
    let status = try await withTaskCancellationHandler {
      try await Blocking.run {
        withExtendedLifetime(cancellation) {
          polyvibe_speaker_play(
            wave.samples, wave.samples.count, UInt32(wave.rate), UInt16(wave.channels),
            { context in
              guard let context else { return false }
              return Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue().value
            }, Unmanaged.passUnretained(cancellation).toOpaque())
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
    try Task.checkCancellation()
    guard status == POLYVIBE_AUDIO_READY else { throw Failure.noOutput }
  }
}
