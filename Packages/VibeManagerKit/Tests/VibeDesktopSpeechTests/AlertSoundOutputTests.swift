import Foundation
import Testing
import VibeApplication

@testable import VibeDesktopSpeech

/// The audio files read with the system's decoders (#508): Media Foundation, GStreamer.
@Suite("Audio files read for an alert sound")
struct AlertSoundOutputTests {
  private static func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures").appendingPathComponent(name)
  }

  /// Half a second of the A of a tuning fork, on two channels.
  @Test(
    "A WAV, an MP3 and an M4A of two channels are read as one, at their rate",
    arguments: ["tone-stereo-24.wav", "tone.mp3", "tone.m4a"])
  func reads(_ name: String) throws {
    let sound = try DesktopAlertSoundDecoder().decode(Self.fixture(name), maximumDuration: 30)
    #expect(sound.sampleRate == 22_050)
    #expect(abs(sound.duration - 0.5) < 0.15, "\(sound.duration)")
    let middle = sound.samples[2_000..<9_000]
    let peak = middle.map(abs).max() ?? 0
    #expect(peak > 0.08 && peak < 0.2, "\(peak)")
    let crossings = zip(middle, middle.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
    let pitch = Double(crossings) / 2 / (Double(middle.count) / 22_050)
    #expect(abs(pitch - 440) < 10, "\(pitch)")
  }

  @Test("Longer than allowed: refused with its length")
  func tooLong() {
    #expect {
      try DesktopAlertSoundDecoder().decode(Self.fixture("english.wav"), maximumDuration: 3)
    } throws: { error in
      guard case .tooLong(let seconds)? = error as? AlertSoundImportProblem else { return false }
      return abs(seconds - 11) < 0.1
    }
  }

  @Test("What is not audio, or not there, is unreadable")
  func garbage() throws {
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("notes-\(UUID().uuidString).m4a")
    try Data("not a sound at all".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    for url in [file, file.appendingPathExtension("missing")] {
      #expect(throws: AlertSoundImportProblem.unreadable) {
        try DesktopAlertSoundDecoder().decode(url, maximumDuration: 30)
      }
    }
  }

  #if os(Linux)
    @Test("The desktop's sound of a message is found where its themes are")
    func theme() throws {
      let data = FileManager.default.temporaryDirectory
        .appendingPathComponent("Themes-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: data) }
      for theme in ["freedesktop", "Yaru"] {
        let folder = data.appendingPathComponent("sounds/\(theme)/stereo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("message-new-instant.oga"))
      }
      func found(_ desktop: String) -> String? {
        AlertSoundOutput.themeSound(environment: [
          "XDG_DATA_DIRS": "/nowhere:\(data.path)", "XDG_CURRENT_DESKTOP": desktop,
        ])?.path
      }
      #expect(found("KDE")?.contains("freedesktop") == true)
      #expect(found("ubuntu:GNOME")?.contains("Yaru") == true)
      #expect(AlertSoundOutput.themeSound(environment: ["XDG_DATA_DIRS": "/nowhere"]) == nil)
    }
  #endif
}
