import CDesktopAudio
import Foundation
import VibeApplication

/// Whether the microphone can be opened, as the system answers when it is tried.
enum MicrophoneAnswer: Sendable {
  case ready, denied, missing
}

/// Where the samples come from: the system's microphone, or a recording in its place for the tests
/// and the interface's proof.
protocol MicrophoneSource: Sendable {
  /// Waits for the system: called off the main thread.
  func probe() -> MicrophoneAnswer
  /// Starts at once and gives `heard` what it hears, on a thread of its own, until the closure it
  /// returns is called. `nil` when it cannot start.
  func start(_ heard: @escaping @Sendable ([Float]) -> Void) -> (@Sendable () -> Void)?
}

/// The microphone of Windows, through WASAPI, or of Linux, through the PulseAudio interface that
/// PipeWire serves too (#511). Nothing is written to disk.
///
/// Neither system has a question of its own to ask an application like Polyvibe: Windows answers
/// from its privacy settings, Linux from its sound server. So access is never known before it is
/// tried — `requestAccess` tries — and the settings changed meanwhile are taken into account at the
/// next click.
@MainActor
public final class DesktopMicrophone: AudioRecording {
  enum Failure: Error {
    case noInput
  }

  private let source: any MicrophoneSource
  private var answer: MicrophoneAnswer?
  private var recording: (samples: HeardSamples, stop: @Sendable () -> Void)?

  public convenience init() {
    self.init(source: SystemMicrophone())
  }

  init(source: any MicrophoneSource) {
    self.source = source
  }

  public var access: MicrophoneAccess { .undetermined }

  public func requestAccess() async -> Bool {
    let source = source
    let answer = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: source.probe())
      }
    }
    self.answer = answer
    return answer != .denied
  }

  public func start() throws {
    _ = stop()
    guard answer == .ready else { throw Failure.noInput }
    let samples = HeardSamples()
    guard let stop = source.start({ samples.append($0) }) else { throw Failure.noInput }
    recording = (samples, stop)
  }

  public func takeSamples() -> [Float] { recording?.samples.take() ?? [] }

  public var level: Float { recording?.samples.level ?? 0 }

  public func stop() -> [Float] {
    guard let recording else { return [] }
    self.recording = nil
    recording.stop()
    // What arrives after this goes to samples nobody reads.
    return recording.samples.take()
  }
}

/// What one recording heard so far, appended from its thread and taken from the main one.
private final class HeardSamples: @unchecked Sendable {
  private let lock = NSLock()
  private var samples: [Float] = []
  private var lastLevel: Float = 0

  /// The loudness of the last samples heard.
  var level: Float { lock.withLock { lastLevel } }

  func append(_ more: [Float]) {
    guard !more.isEmpty else { return }
    var sum: Float = 0
    for sample in more { sum += sample * sample }
    let level = (sum / Float(more.count)).squareRoot()
    lock.withLock {
      samples.append(contentsOf: more)
      lastLevel = level
    }
  }

  func take() -> [Float] {
    lock.withLock {
      defer { samples = [] }
      return samples
    }
  }
}

/// The system's default microphone (`CDesktopAudio`).
struct SystemMicrophone: MicrophoneSource {
  private final class Listener {
    let heard: @Sendable ([Float]) -> Void
    init(_ heard: @escaping @Sendable ([Float]) -> Void) { self.heard = heard }
  }

  /// The C side's pointer, handed to the closure that stops it: used once.
  private struct Handle: @unchecked Sendable {
    let pointer: OpaquePointer
  }

  func probe() -> MicrophoneAnswer {
    switch polyvibe_microphone_probe() {
    case POLYVIBE_AUDIO_READY: .ready
    case POLYVIBE_AUDIO_DENIED: .denied
    default: .missing
    }
  }

  func start(_ heard: @escaping @Sendable ([Float]) -> Void) -> (@Sendable () -> Void)? {
    // Let go of by the C side, once it calls no more.
    let context = Unmanaged.passRetained(Listener(heard)).toOpaque()
    guard
      let pointer = polyvibe_microphone_start(
        { context, samples, count in
          guard let context, let samples else { return }
          Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue()
            .heard(Array(UnsafeBufferPointer(start: samples, count: count)))
        },
        { context in
          guard let context else { return }
          Unmanaged<Listener>.fromOpaque(context).release()
        }, context)
    else { return nil }
    let handle = Handle(pointer: pointer)
    return { polyvibe_microphone_stop(handle.pointer) }
  }
}

/// A recording played in the microphone's place, at the pace it was spoken, then silence: runners
/// have no microphone.
struct RecordedMicrophone: MicrophoneSource {
  let samples: [Float]
  var answer = MicrophoneAnswer.ready

  func probe() -> MicrophoneAnswer { answer }

  func start(_ heard: @escaping @Sendable ([Float]) -> Void) -> (@Sendable () -> Void)? {
    let samples = samples
    let task = Task.detached {
      let step = DictationTranscript.sampleRate / 20
      let start = ContinuousClock.now
      var position = 0
      while !Task.isCancelled {
        let end = min(position + step, samples.count)
        let part = position < end ? Array(samples[position..<end]) : []
        heard(part + [Float](repeating: 0, count: step - part.count))
        position += step
        try? await Task.sleep(
          until: start + .milliseconds(position / step * 50), clock: .continuous)
      }
    }
    return { task.cancel() }
  }
}
