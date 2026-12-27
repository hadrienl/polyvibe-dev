#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDesktopComposition

  #if os(Windows)
    import WinUI
  #else
    import Gtk
  #endif

  /// An expression of an avatar in a SwiftCrossUI view.
  ///
  /// SwiftCrossUI's representables keep the value they were made with: the native element is never
  /// told of a later one. The images, read once the page is open and changed several times a
  /// second, go through a slot, which stays the same.
  struct AvatarPicture: SwiftCrossUI.View {
    let image: DesktopAvatarImage?
    let points: Int
    /// What a screen reader says of it, when no text beside it does.
    var label: String?
    @SwiftCrossUI.State var slot = AvatarSlot()

    var body: some SwiftCrossUI.View {
      AvatarSlotView(slot: slot, points: points, label: label)
        .onChange(of: image, initial: true) { slot.show(image, points: points) }
    }
  }

  /// Where a picture is drawn, and what is drawn there.
  @MainActor
  final class AvatarSlot: SwiftCrossUI.ObservableObject {
    nonisolated(unsafe) let didChange = SwiftCrossUI.Publisher()
    #if os(Windows)
      typealias Element = WinUI.Image
    #else
      typealias Element = Gtk.Box
    #endif

    private var image: DesktopAvatarImage?
    private weak var element: Element?

    /// The first image is given before the element is made.
    func attach(_ element: Element, points: Int) {
      self.element = element
      show(image, points: points)
    }

    func show(_ image: DesktopAvatarImage?, points: Int) {
      self.image = image
      guard let element else { return }
      if AvatarSlotView.draw(image, in: element, points: points), let image {
        AvatarsProof.drew(image, points: points)
      }
    }
  }
#endif
