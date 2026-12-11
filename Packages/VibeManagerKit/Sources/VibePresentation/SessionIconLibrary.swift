import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The project icons the badges draw, read once from the store and kept (#27).
///
/// Read away from the main thread, on the first request: a badge draws its symbol and its colour
/// until its image arrives, and keeps them if the file is gone.
@MainActor
@Observable
public final class SessionIconLibrary<Image> {
  private var images: [SessionIconID: Image] = [:]
  @ObservationIgnored private var requested: Set<SessionIconID> = []
  @ObservationIgnored private let store: (any SessionIconStore)?
  /// Makes an image of a PNG file: the platform's own (#492).
  @ObservationIgnored private let decode: @MainActor (Data) -> Image?

  public init(store: (any SessionIconStore)? = nil, decode: @escaping @MainActor (Data) -> Image?) {
    self.store = store
    self.decode = decode
  }

  /// The image, or `nil` while it is read or when it cannot be.
  public func image(for id: SessionIconID?) -> Image? {
    guard let id else { return nil }
    if let image = images[id] { return image }
    guard let store, !requested.contains(id) else { return nil }
    requested.insert(id)
    let decode = decode
    Task { [weak self] in
      guard let data = await store.pngData(for: id), let image = decode(data) else {
        return
      }
      self?.images[id] = image
    }
    return nil
  }

  /// An icon found for a draft, shown before it is stored.
  public func insert(_ icon: ProjectIcon) {
    guard images[icon.id] == nil, let image = decode(icon.pngData) else { return }
    images[icon.id] = image
  }
}

/// What the models do with the project icons (#492): show one found for a draft before it is
/// stored. The views read the images themselves, of the platform's own type (`VibeUI`'s
/// `SessionIconLibrary`).
@MainActor
public protocol SessionIconInserting: AnyObject {
  func insert(_ icon: ProjectIcon)
}

extension SessionIconLibrary: SessionIconInserting {}
