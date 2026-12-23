import Foundation
import VibeAgents
import VibeApplication
import VibeAvatar
import VibePresentation

/// An expression of an avatar on Windows and Linux (#510). Its file is read when it is first drawn:
/// an avatar has ten, and the application starts with none of them on screen.
@MainActor
public final class DesktopAvatarImage: Equatable {
  private let png: Data
  /// What the system draws — GTK's texture, WinUI's bitmap — made once for each size.
  private var drawings: [Int: AnyObject] = [:]

  init(png: Data) {
    self.png = png
  }

  /// The image for a place of `points`, twice as large for the screens that draw two pixels a
  /// point. `make` is given its side, and `side × side × 4` bytes: red, green, blue — not
  /// multiplied by the alpha — and alpha, from the top. `nil` when the file cannot be read.
  public func drawing<Drawing: AnyObject>(
    points: Int, make: (_ side: Int, _ rgba: [UInt8]) -> Drawing?
  ) -> Drawing? {
    if let made = drawings[points] as? Drawing { return made }
    guard let pixels = AvatarPixels(png: png, side: points * 2),
      let made = make(pixels.side, pixels.rgba)
    else { return nil }
    drawings[points] = made
    return made
  }

  nonisolated public static func == (lhs: DesktopAvatarImage, rhs: DesktopAvatarImage) -> Bool {
    lhs === rhs
  }
}

public typealias DesktopAvatarLibrary = AvatarLibraryModel<DesktopAvatarImage>

extension AppModel {
  /// The library of avatars of Windows and Linux: the one in use, and those being made.
  public var desktopAvatars: DesktopAvatarLibrary? {
    avatarLibrary as? DesktopAvatarLibrary
  }
}

extension DesktopEnvironment {
  /// The library of avatars (#154), in the Mac's folder and with its rules.
  static func avatars(
    in dataFolder: URL, agents: AgentProviderRegistry, diagnostics: Diagnostics
  ) -> DesktopAvatarLibrary {
    DesktopAvatarLibrary(
      workshop: AvatarWorkshop(processing: AvatarImageProcessor(), diagnostics: diagnostics),
      library: FileAvatarLibrary(
        directory: dataFolder.appendingPathComponent("Avatars", isDirectory: true),
        legacy: dataFolder.appendingPathComponent("Avatar", isDirectory: true),
        defaultAvatar: { DefaultAvatar.load() }, diagnostics: diagnostics),
      generators: AgentAvatarGenerators(agents: agents),
      decode: { DesktopAvatarImage(png: $0) },
      announce: { Announcer.announce($0) })
  }
}
