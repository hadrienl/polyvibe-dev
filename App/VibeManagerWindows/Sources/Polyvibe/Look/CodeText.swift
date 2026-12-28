#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Windows)
    import WinUI
    import WinUIBackend
    import WindowsFoundation
  #endif

  /// Words of code, in letters of one width. SwiftCrossUI has them on Linux alone: on Windows it
  /// measures and draws them as any text (#896).
  struct CodeText: SwiftCrossUI.View {
    #if os(Windows)
      @SwiftCrossUI.State private var latest: Latest<String>
    #endif
    private let text: String
    private let size: Double

    init(_ text: String, size: Double = 13) {
      self.text = text
      self.size = size
      #if os(Windows)
        _latest = SwiftCrossUI.State(wrappedValue: Latest(text))
      #endif
    }

    var body: some SwiftCrossUI.View {
      #if os(Windows)
        let _ = latest.value = text
        NativeCodeText(latest: latest, size: size)
      #else
        Text(text).font(.ui(.fixed(size: size, design: .monospaced)))
      #endif
    }
  }

  #if os(Windows)
    private struct NativeCodeText: WinUIElementRepresentable {
      let latest: Latest<String>
      let size: Double

      func makeWinUIElement(context _: Context) -> WinUI.TextBlock {
        let block = WinUI.TextBlock()
        block.fontFamily = WinUI.FontFamily("Cascadia Mono, Consolas")
        block.fontSize = size
        block.textWrapping = .wrap
        block.text = latest.value
        return block
      }

      func updateWinUIElement(_ block: WinUI.TextBlock, context _: Context) {
        if block.text != latest.value { block.text = latest.value }
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, winUIElement block: WinUI.TextBlock, context _: Context
      ) -> ViewSize {
        if block.text != latest.value { block.text = latest.value }
        let width = proposal.width.map { Float(max($0, 1)) } ?? .infinity
        try? block.measure(WindowsFoundation.Size(width: width, height: .infinity))
        let size = block.desiredSize
        return ViewSize(Double(size.width).rounded(.up), Double(size.height).rounded(.up))
      }
    }
  #endif
#endif
