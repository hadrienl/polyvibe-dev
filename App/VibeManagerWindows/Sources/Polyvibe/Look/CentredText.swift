#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Windows)
    import WinUI
    import WinUIBackend
  #endif

  extension SwiftCrossUI.Text {
    /// Each of its lines in the middle: SwiftCrossUI aligns a text on Linux alone.
    @MainActor
    func centred() -> some SwiftCrossUI.View {
      #if os(Windows)
        return inspect(.onCreate) { (block: WinUI.TextBlock) in block.textAlignment = .center }
      #else
        return multilineTextAlignment(.center)
      #endif
    }
  }
#endif
