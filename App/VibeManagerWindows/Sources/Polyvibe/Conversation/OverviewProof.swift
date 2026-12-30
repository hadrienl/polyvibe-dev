#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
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
      func middle(_ place: (x: Double, y: Double)?) -> [Double] {
        place.map { NativeDrawerTab.pointer(at: $0, in: window) } ?? []
      }
      let native = screen.native
      #if os(Windows)
        let run = native.runButton.flatMap { NativeDrawerTab.point(of: $0, x: 0.5, y: 0.5) }
      #else
        let run = native.runPlace.flatMap {
          NativeDrawerTab.point(of: native.textWidget, x: $0.x, y: $0.y)
        }
      #endif
      let commands = (screen.reader.model?.blocks ?? []).filter {
        if case .entry(let entry) = $0, case .notice(.shell) = entry.content { true } else { false }
      }
      #if os(Linux)
        let wrapped = native.wrappedCells
      #else
        let wrapped = -1
      #endif
      #if os(Windows)
        // What the pointer is over for WinUI: a script clicks once it is where it was sent.
        let isOverRun = (native.runButton as? WinUI.Button)?.isPointerOver ?? false
        let isOverWayToEnd = (native.wayToEndButton as? WinUI.Button)?.isPointerOver ?? false
      #else
        let (isOverRun, isOverWayToEnd) = (false, false)
      #endif
      // Apart from the others: the compiler takes its time over a long literal.
      let passages: [String: Any] = [
        "pictures": native.drawnPictures,
        "wrappedCells": wrapped,
        "runHovered": isOverRun,
        "wayToEndHovered": isOverWayToEnd,
        "passagePoint": middle(native.passagePoint),
        "marked": screen.reader.shown.last { $0.mark != nil }?.marked.sorted() ?? [],
      ]
      let state: [String: Any] = [
        // The days, the button that runs a command and the one back to the end (#913).
        "days": screen.reader.shown.filter { $0.headCount > 0 }.count,
        "runPoint": middle(run),
        "canRun": screen.reader.shown.contains { $0.canRun == true },
        "commands": commands.count,
        "unseen": native.unseen ?? -1,
        "wayToEndPoint": middle(
          native.wayToEndButton.flatMap { NativeDrawerTab.point(of: $0, x: 0.5, y: 0.5) }),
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
      return state.merging(passages) { first, _ in first }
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
