import CDesktopAudio
import Foundation
import VibeApplication

/// Whether the microphone can be opened, as the system answers when it is tried.
enum MicrophoneAnswer: Sendable {
  case ready, denied, missing
}

/// What a microphone opened says, in this order, from a thread of its own.
enum MicrophoneEvent: Sendable {
  /// Whether it could be opened: once, first.
  case opened(MicrophoneAnswer)
  case heard([Float])
  /// Once, last: closed, never opened, or lost on the way.
  case ended
}

/// Where the samples come from: the system's microphone, or a recording in its place for the tests
/// and the interface's proof.
protocol MicrophoneSource: Sendable {
  /// Opens at once, and tells what happens until the closure it returns is called. `nil` when it
  /// cannot start.
  func open(_ tell: @escaping @Sendable (MicrophoneEvent) -> Void) -> (@Sendable () -> Void)?
}

/// A recorder whose microphone may go: unplugged, or its sound server stopped.
@MainActor
public protocol InterruptibleRecording: AudioRecording {
  /// Called when the recording under way will hear nothing more. What was heard is still there.
  var interrupted: (() -> Void)? { get set }
}

/// The microphone of Windows, through WASAPI, or of Linux, through the PulseAudio interface that
/// PipeWire serves too (#511). Nothing is written to disk.
///
/// Neither system has a question of its own to ask an application like Polyvibe: Windows answers
/// from its privacy settings, Linux from its sound server. So access is never known before it is
/// tried, and the settings changed meanwhile are taken into account at the next click.
/// `requestAccess` opens the microphone, and `start`, which follows it at once, keeps it: opened a
/// second time, a headset could take a second more, the first words lost.
@MainActor
public final class DesktopMicrophone: InterruptibleRecording {
  enum Failure: Error {
    case noInput
  }

  private struct Recording {
    let samples: HeardSamples
    let stop: @Sendable () -> Void
  }

  private let source: any MicrophoneSource
  /// How long the system may take to open it: past it, there is none.
  private let patience: Duration
  /// Opened, and not recording yet.
  private var opened: Recording?
  private var recording: Recording?
  public var interrupted: (() -> Void)?

  public convenience init() {
    self.init(source: SystemMicrophone())
  }

  init(source: any MicrophoneSource, patience: Duration = .seconds(8)) {
    self.source = source
    self.patience = patience
  }

  public var access: MicrophoneAccess { .undetermined }

  public func requestAccess() async -> Bool {
    close()
    let samples = HeardSamples()
    let stop = source.open { [weak self] event in
      samples.take(event)
      if case .ended = event { Task { @MainActor [weak self] in self?.ended(samples) } }
    }
    guard let stop else { return true }
    let patience = patience
    Task {
      try? await Task.sleep(for: patience)
      samples.answered(.missing)
    }
    let answer = await samples.answer()
    guard answer == .ready else {
      stop()
      return answer != .denied
    }
    close()
    opened = Recording(samples: samples, stop: stop)
    // The click may have been taken back meanwhile, and `start` never come.
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      if self?.opened?.samples === samples { self?.close() }
    }
    return true
  }

  public func start() throws {
    guard let opened else { throw Failure.noInput }
    _ = stop()
    self.opened = nil
    recording = opened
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

  private func close() {
    opened?.stop()
    opened = nil
  }

  private func ended(_ samples: HeardSamples) {
    if opened?.samples === samples { close() }
    if recording?.samples === samples { interrupted?() }
  }
}

/// What one recording heard so far, appended from its thread and taken from the main one.
private final class HeardSamples: @unchecked Sendable {
  private let lock = NSLock()
  private var samples: [Float] = []
  private var lastLevel: Float = 0
  private var given: MicrophoneAnswer?
  private var waiting: CheckedContinuation<MicrophoneAnswer, Never>?

  /// The loudness of the last samples heard.
  var level: Float { lock.withLock { lastLevel } }

  func take(_ event: MicrophoneEvent) {
    switch event {
    case .opened(let answer): answered(answer)
    case .heard(let more): append(more)
    case .ended:
      answered(.missing)
      lock.withLock { lastLevel = 0 }
    }
  }

  /// The first answer is the one kept.
  func answered(_ answer: MicrophoneAnswer) {
    let waiting = lock.withLock { () -> CheckedContinuation<MicrophoneAnswer, Never>? in
      guard given == nil else { return nil }
      given = answer
      defer { self.waiting = nil }
      return self.waiting
    }
    waiting?.resume(returning: answer)
  }

  /// Asked once.
  func answer() async -> MicrophoneAnswer {
    await withCheckedContinuation { continuation in
      let given = lock.withLock { () -> MicrophoneAnswer? in
        if self.given == nil { waiting = continuation }
        return self.given
      }
      if let given { continuation.resume(returning: given) }
    }
  }

  private func append(_ more: [Float]) {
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
    let tell: @Sendable (MicrophoneEvent) -> Void
    init(_ tell: @escaping @Sendable (MicrophoneEvent) -> Void) { self.tell = tell }
  }

  /// The C side's pointer, handed to the closure that stops it: used once.
  private struct Handle: @unchecked Sendable {
    let pointer: OpaquePointer
  }

  func open(_ tell: @escaping @Sendable (MicrophoneEvent) -> Void) -> (@Sendable () -> Void)? {
    // Let go of by the C side, once it calls no more.
    let context = Unmanaged.passRetained(Listener(tell)).toOpaque()
    guard
      let pointer = polyvibe_microphone_start(
        { context, status in
          guard let context else { return }
          let answer: MicrophoneAnswer =
            switch status {
            case POLYVIBE_AUDIO_READY: .ready
            case POLYVIBE_AUDIO_DENIED: .denied
            default: .missing
            }
          Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue().tell(.opened(answer))
        },
        { context, samples, count in
          guard let context, let samples else { return }
          Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue()
            .tell(.heard(Array(UnsafeBufferPointer(start: samples, count: count))))
        },
        { context in
          guard let context else { return }
          Unmanaged<Listener>.fromOpaque(context).takeRetainedValue().tell(.ended)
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
  /// `nil` never answers, as a sound server stuck.
  var answer: MicrophoneAnswer? = .ready
  /// Unplugged at the end of the recording, rather than silent.
  var isLostAtTheEnd = false

  func open(_ tell: @escaping @Sendable (MicrophoneEvent) -> Void) -> (@Sendable () -> Void)? {
    let (samples, answer, isLostAtTheEnd) = (samples, answer, isLostAtTheEnd)
    let task = Task.detached {
      if let answer { tell(.opened(answer)) }
      let step = DictationTranscript.sampleRate / 20
      let start = ContinuousClock.now
      var position = 0
      while !Task.isCancelled, answer == .ready, !(isLostAtTheEnd && position >= samples.count) {
        let end = min(position + step, samples.count)
        let part = position < end ? Array(samples[position..<end]) : []
        tell(.heard(part + [Float](repeating: 0, count: step - part.count)))
        position += step
        try? await Task.sleep(
          until: start + .milliseconds(position / step * 50), clock: .continuous)
      }
      if answer != nil { tell(.ended) }
    }
    return { task.cancel() }
  }
}
