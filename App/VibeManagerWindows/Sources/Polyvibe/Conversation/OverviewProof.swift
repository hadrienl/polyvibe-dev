#if os(Linux) || os(Windows)
  import Foundation
  import VibeConversationDocument
  import VibePresentation

  #if os(Linux)
    import CGtk
  #else
    import WinUI
  #endif

  /// What the overview shows, for the interface proof (#903): a part of `CreationProof`'s report,
  /// which a script reads between two real clicks and keys.
  @MainActor
  enum OverviewProof {
    /// What "styles" counted, on Linux.
    private static var misstyled = -1

    static func state(of screen: ConversationScreen, in window: NativeWindow?) -> [String: Any] {
      guard let window, let band = screen.native.band else { return [:] }
      let driver = screen.overview
      func corner(_ x: Double, _ y: Double) -> [Double] {
        NativeDrawerTab.point(of: band.target, x: x, y: y)
          .map { NativeDrawerTab.pointer(at: $0, in: window) } ?? []
      }
      #if os(Windows)
        let pointer = band.pointerEvents
      #else
        let pointer: [Int] = []
      #endif
      return [
        "pointer": pointer,
        "shown": driver.isShown,
        // In the pixels a script puts the pointer at: its left, top, right and bottom.
        "area": driver.isShown ? corner(0, 0) + corner(1, 1) : [],
        "height": driver.drawingHeight,
        "frame": band.frame.map { [$0.top, $0.height] } ?? [],
        "progress": (band.progress * 1_000).rounded() / 10,
        "icons": band.iconPlaces,
        "drawings": band.drawingCount,
        "slowestDrawing": driver.slowestDrawing,
        "bookmarks": screen.reader.model?.bookmarks.count ?? 0,
        "top": driver.topBlockID ?? "",
        "atEnd": screen.reader.endShown == nil,
        "previews": band.previewCount,
        "kinds": band.kindCount,
        "lit": screen.native.showsLight,
        "blocks": screen.reader.model?.blocks.count ?? 0,
        "focused": band.isFocused,
        "misstyled": misstyled,
        "page": screen.reader.shown.count,
        "scrollBar": screen.native.hasScrollBar,
      ]
    }

    static func perform(_ command: String, on screen: ConversationScreen, model: AppModel) {
      switch command {
      case "on": model.conversations.appearance.showsOverview = true
      case "off": model.conversations.appearance.showsOverview = false
      case "focus": screen.native.band?.takeKeyboard()
      #if os(Linux)
        case "styles": misstyled = screen.native.misstyledOnceRewritten()
        case "unread": misstyled = -1
      #endif
      default: break
      }
    }
  }
#endif
