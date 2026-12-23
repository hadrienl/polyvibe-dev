#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeDesktopComposition
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// A WinUI `Image` that shows an avatar (#510): in the floating panel and in the settings.
  @MainActor
  enum AvatarImageElement {
    static func make(points: Int) -> WinUI.Image {
      let element = WinUI.Image()
      element.width = Double(points)
      element.height = Double(points)
      element.stretch = .uniform
      return element
    }

    /// Whether there was something to show.
    @discardableResult
    static func show(_ image: DesktopAvatarImage?, in element: WinUI.Image, points: Int) -> Bool {
      let bitmap = image?.drawing(points: points) { bitmap(side: $0, rgba: $1) }
      element.source = bitmap
      return bitmap != nil
    }

    /// XAML's pixels are blue, green, red and alpha, the colours multiplied by the alpha.
    private static func bitmap(side: Int, rgba: [UInt8]) -> WinUI.WriteableBitmap? {
      let bitmap = WinUI.WriteableBitmap(Int32(side), Int32(side))
      guard let pixels = bitmap.pixelBuffer, let bytes = try? pixels.buffer,
        Int(pixels.length) >= rgba.count
      else { return nil }
      for index in stride(from: 0, to: rgba.count, by: 4) {
        let alpha = UInt32(rgba[index + 3])
        for (target, source) in [(0, 2), (1, 1), (2, 0)] {
          bytes[index + target] = UInt8((UInt32(rgba[index + source]) * alpha + 127) / 255)
        }
        bytes[index + 3] = UInt8(alpha)
      }
      return bitmap
    }
  }

  /// Whether Windows asks for less motion: “Animation effects”, off in the accessibility settings.
  @MainActor
  enum SystemMotion {
    static var isReduced: Bool {
      var isAnimated: Int32 = 1
      guard SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &isAnimated, 0) else {
        return false
      }
      return isAnimated == 0
    }
  }

  /// An expression of an avatar in a SwiftCrossUI view.
  struct AvatarPicture: WinUIElementRepresentable {
    let image: DesktopAvatarImage?
    let points: Int
    /// What a screen reader says of it, when no text beside it does.
    var label: String?

    func makeWinUIElement(context _: Context) -> WinUI.Image {
      AvatarImageElement.make(points: points)
    }

    func updateWinUIElement(_ element: WinUI.Image, context _: Context) {
      if AvatarImageElement.show(image, in: element, points: points), let image {
        AvatarsProof.drew(image, points: points)
      }
      if let label { NativeAccessibility.setLabel(label, of: element) }
    }

    func sizeThatFits(
      _: ProposedViewSize, winUIElement _: WinUI.Image, context _: Context
    ) -> ViewSize {
      ViewSize(Double(points), Double(points))
    }
  }
#endif
