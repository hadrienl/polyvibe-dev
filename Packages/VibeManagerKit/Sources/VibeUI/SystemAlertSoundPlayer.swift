import AppKit
import Foundation
import VibePresentation

/// The application's speaker.
@MainActor
public final class SystemAlertSoundPlayer: AlertSoundPlaying {
  /// The sound playing: kept until it ends, or it would stop at once.
  private var playing: NSSound?

  public init() {
    // Nothing to prepare: each sound is read when it plays.
  }

  public func play(_ url: URL) {
    playing?.stop()
    playing = NSSound(contentsOf: url, byReference: true)
    playing?.play()
  }

  public func playSystemAlert() {
    NSSound.beep()
  }
}
