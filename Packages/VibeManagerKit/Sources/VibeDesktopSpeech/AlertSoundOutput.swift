import CDesktopAudio
import Foundation
import VibeApplication

/// Reads an audio file with the system's decoders (#508), as `AudioFileAlertSoundDecoder` does on
/// the Mac: Media Foundation on Windows, GStreamer on Linux, which read what is installed there —
/// WAV and MP3 at least on Ubuntu's desktop.
public struct DesktopAlertSoundDecoder: AlertSoundDecoding {
  public init() {
    // Nothing to keep: each file is opened when it is read.
  }

  public func decode(_ url: URL, maximumDuration: Double) throws(AlertSoundImportProblem)
    -> DecodedAlertSound
  {
    var samples: UnsafeMutablePointer<Float>?
    var count = 0
    var rate: UInt32 = 0
    var duration = 0.0
    let status = url.withUnsafeFileSystemRepresentation { path in
      path.map {
        // The Mac's margin.
        polyvibe_audio_decode($0, maximumDuration + 0.05, &samples, &count, &rate, &duration)
      }
    }
    // No decoder here: a WAVE file of the plainest kind is read without one.
    if status == POLYVIBE_AUDIO_MISSING, let data = try? Data(contentsOf: url),
      let wave = AlertSoundWave.decode(data)
    {
      let sound = DecodedAlertSound(samples: wave.samples, sampleRate: wave.sampleRate)
      if sound.duration > maximumDuration + 0.05 { throw .tooLong(sound.duration) }
      return sound
    }
    if status == POLYVIBE_AUDIO_TOO_LONG { throw .tooLong(duration) }
    guard status == POLYVIBE_AUDIO_READY, let samples else { throw .unreadable }
    defer { polyvibe_audio_free(samples) }
    return DecodedAlertSound(
      samples: Array(UnsafeBufferPointer(start: samples, count: count)), sampleRate: Int(rate))
  }
}

/// The alert sounds on the default output (#508). Returns once they are heard, or as soon as the
/// task is cancelled.
public enum AlertSoundOutput {
  enum Failure: Error {
    case noSystemSound
  }

  /// The longest sound played: an import is shorter.
  private static let longest = 60.0

  public static func play(_ url: URL) async throws {
    let wave = try await Blocking.run {
      let sound = try DesktopAlertSoundDecoder.read(url, maximumDuration: longest)
      return WaveFile(
        rate: sound.sampleRate, channels: 1,
        samples: sound.samples.map { Int16(max(-1, min(1, $0)) * 32_767) })
    }
    try Task.checkCancellation()
    try await SystemSpeaker().play(wave)
  }

  /// The system's own alert: on Windows the notifications' sound of the user's scheme, silent when
  /// they chose none; on Linux a message's sound in the desktop's theme.
  public static func playSystemAlert() async throws {
    #if os(Windows)
      polyvibe_system_alert()
    #else
      guard let file = themeSound(environment: ProcessInfo.processInfo.environment) else {
        throw Failure.noSystemSound
      }
      try await play(file)
    #endif
  }

  /// `message-new-instant` of the freedesktop.org sound theme, or of Ubuntu's own where it is the
  /// desktop's.
  static func themeSound(environment: [String: String]) -> URL? {
    func folders(_ name: String, default usual: String) -> [String] {
      let value = environment[name] ?? ""
      return (value.isEmpty ? usual : value).split(separator: ":").map(String.init)
    }
    let home = environment["HOME"] ?? ""
    let data =
      folders("XDG_DATA_HOME", default: "\(home)/.local/share")
      + folders("XDG_DATA_DIRS", default: "/usr/local/share:/usr/share")
    let isUbuntu = (environment["XDG_CURRENT_DESKTOP"] ?? "").lowercased().contains("ubuntu")
    for theme in isUbuntu ? ["Yaru", "freedesktop"] : ["freedesktop"] {
      for folder in data {
        for type in ["oga", "ogg", "wav"] {
          let path = "\(folder)/sounds/\(theme)/stereo/message-new-instant.\(type)"
          if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        }
      }
    }
    return nil
  }
}

extension DesktopAlertSoundDecoder {
  /// A WAVE file of ours without the system's decoders, which may not be there; anything else with
  /// them.
  static func read(_ url: URL, maximumDuration: Double) throws -> DecodedAlertSound {
    if let data = try? Data(contentsOf: url), let wave = AlertSoundWave.decode(data) {
      return DecodedAlertSound(samples: wave.samples, sampleRate: wave.sampleRate)
    }
    return try DesktopAlertSoundDecoder().decode(url, maximumDuration: maximumDuration)
  }
}
